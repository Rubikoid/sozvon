import CryptoKit
import Foundation

public struct AudioStorageLocation: Codable, Equatable, Sendable {
    public let directory: URL
    public let volume: String?
    private let directoryNumber: UInt64?
    private let deviceNumber: UInt64?

    public init(directory: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw CocoaError(.fileReadNoSuchFile) }
        self.directory = directory
        volume = try directory.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        directoryNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        deviceNumber = (attributes[.systemNumber] as? NSNumber)?.uint64Value
    }

    public var available: Bool {
        guard let current = try? Self(directory: directory), current.volume == volume else { return false }
        if let directoryNumber, current.directoryNumber != directoryNumber { return false }
        if volume == nil { return deviceNumber != nil && current.deviceNumber == deviceNumber }
        return true
    }
}

public struct AudioTransfer: Sendable {
    public let call: UUID
    public let destination: AudioStorageLocation
    public let tracks: [LibraryTrack]

    /// All targets are verified before a single catalogue path is changed.
    public func copyTracks() throws -> [AudioTransferCopy] {
        guard destination.available else { throw CocoaError(.fileReadNoSuchFile) }
        let manager = FileManager.default
        let dir = destination.directory.appendingPathComponent(call.uuidString, isDirectory: true)
        var isDirectory: ObjCBool = false
        if manager.fileExists(atPath: dir.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue,
                  try manager.attributesOfItem(atPath: dir.path)[.type] as? FileAttributeType == .typeDirectory else {
                throw CocoaError(.fileWriteFileExists)
            }
        } else {
            try manager.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        return try tracks.map { track in
            let target = dir.appendingPathComponent(track.source.fileName)
            guard let original = track.identity, original.matches(track.url), destination.available else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let digest = try Self.digest(track.url)
            if !manager.fileExists(atPath: target.path) {
                let temp = dir.appendingPathComponent(".\(UUID().uuidString).partial")
                do {
                    try manager.copyItem(at: track.url, to: temp)
                    let file = try FileHandle(forWritingTo: temp)
                    try file.synchronize()
                    try file.close()
                    guard try Self.digest(temp) == digest else { throw CocoaError(.fileWriteUnknown) }
                    try manager.moveItem(at: temp, to: target)
                } catch {
                    if manager.fileExists(atPath: temp.path) { try manager.removeItem(at: temp) }
                    throw error
                }
            }
            guard let copied = LibraryAudioIdentity(target),
                  try Self.digest(target) == digest, copied.matches(target), original.matches(track.url),
                  destination.available else { throw CocoaError(.fileWriteFileExists) }
            return AudioTransferCopy(source: track.source, original: track.url, destination: target, digest: digest,
                                     sourceIdentity: original, copyIdentity: copied)
        }
    }

    static func digest(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let bytes = try file.read(upToCount: 1024 * 1024), !bytes.isEmpty { hash.update(data: bytes) }
        return hash.finalize().description
    }
}

public struct AudioTransferCopy: Codable, Equatable, Sendable {
    public let source: AudioSource
    public let original: URL
    public let destination: URL
    public let digest: String
    let sourceIdentity: LibraryAudioIdentity
    let copyIdentity: LibraryAudioIdentity
}

extension CallLibrary {
    func createTransferTable() throws {
        try database.execute("""
            CREATE TABLE IF NOT EXISTS committed_audio_copies (
                call_id TEXT NOT NULL REFERENCES calls(id),
                original TEXT NOT NULL,
                payload BLOB NOT NULL,
                PRIMARY KEY(call_id, original)
            ) STRICT
            """)
    }

    public func audioStorage() throws -> AudioStorageLocation? {
        try database.rows("SELECT payload FROM library_settings WHERE key = 'audio-destination'") { row in
            try decodeColumn(AudioStorageLocation.self, row, 0)
        }.first
    }

    public func setAudioStorage(_ storage: AudioStorageLocation?) throws {
        try database.transaction {
            if let storage {
                try database.execute("""
                    INSERT INTO library_settings (key, payload) VALUES ('audio-destination', ?)
                    ON CONFLICT(key) DO UPDATE SET payload = excluded.payload
                    """, [try encoded(storage)])
            } else {
                try database.execute("DELETE FROM library_settings WHERE key = 'audio-destination'")
            }
            for call in try calls() { try updateAudioReadiness(for: call.id, now: clock()) }
        }
    }

    public func makeTransfer(for id: UUID) throws -> AudioTransfer? {
        guard let destination = try audioStorage(), destination.available else { return nil }
        let internalPath = root.appendingPathComponent("recordings").path + "/"
        let eligible = try tracks(for: id).filter { $0.available && $0.url.path.hasPrefix(internalPath) }
        return eligible.isEmpty ? nil : AudioTransfer(call: id, destination: destination, tracks: eligible)
    }

    public func commitTransfer(_ request: AudioTransfer, copies: [AudioTransferCopy]) throws {
        guard request.destination.available, try audioStorage() == request.destination,
              copies.count == request.tracks.count,
              copies.allSatisfy({ $0.sourceIdentity.matches($0.original) && $0.copyIdentity.matches($0.destination) }) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try database.transaction {
            for copy in copies {
                let changed = try database.execute("""
                    UPDATE tracks SET path = ? WHERE call_id = ? AND source = ? AND path = ?
                    """, [.text(copy.destination.path), .text(request.call.uuidString), .text(copy.source.rawValue), .text(copy.original.path)])
                guard changed == 1 else { throw CocoaError(.fileWriteUnknown) }
                try storeIdentity(copy.copyIdentity, of: copy.source, in: request.call)
                try database.execute("""
                    INSERT INTO committed_audio_copies (call_id, original, payload) VALUES (?, ?, ?)
                    """, [.text(request.call.uuidString), .text(copy.original.path), try encoded(copy)])
            }
        }
    }

    /// Recover from a crash after committing the new paths and before removing the originals.
    public func pendingOriginals(for call: UUID) throws -> [AudioTransferCopy] {
        try database.rows("SELECT payload FROM committed_audio_copies WHERE call_id = ?", [.text(call.uuidString)]) { row in
            try decodeColumn(AudioTransferCopy.self, row, 0)
        }
    }

    public static func removeTransferredOriginal(_ copy: AudioTransferCopy) throws -> Bool {
        guard copy.copyIdentity.matches(copy.destination), try AudioTransfer.digest(copy.destination) == copy.digest,
              copy.copyIdentity.matches(copy.destination) else { return false }
        try copy.sourceIdentity.unlinkRecording(copy.original)
        return true
    }

    public func markOriginalRemoved(_ copy: AudioTransferCopy, for call: UUID) throws {
        try database.transaction {
            try database.execute("DELETE FROM committed_audio_copies WHERE call_id = ? AND original = ?",
                                 [.text(call.uuidString), .text(copy.original.path)])
            try updateAudioReadiness(for: call, now: clock())
        }
    }
}
