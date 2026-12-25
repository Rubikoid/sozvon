import Foundation
import SQLite3

public enum AudioSource: String, CaseIterable, Codable, Sendable {
    case mic, system

    public var fileName: String { rawValue + ".m4a" }
    public var title: String { self == .mic ? L("Микрофон") : L("Системный звук") }
}

public struct LibraryTrack: Equatable, Sendable {
    public let source: AudioSource
    public let url: URL
    public let offset: Double
    public let duration: Double
    public let captureIssue: Issue?
    let identity: LibraryAudioIdentity?

    public enum Issue: String, Sendable {
        case missing, invalidTiming

        public var description: String {
            switch self {
            case .missing: return L("Дорожка не записана.")
            case .invalidTiming: return L("Временная привязка дорожки повреждена.")
            }
        }
    }

    public var available: Bool {
        captureIssue == nil && identity?.matches(url) == true && FileManager.default.isReadableFile(atPath: url.path)
    }
}

public struct LibraryCall: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let startedAt: Date
    public let duration: Double
}

/// SQLite owns the catalogue, with no readers for historical call folders.
public final class CallLibrary {
    public struct Capture: Equatable, Sendable {
        public let id: UUID
        public let directory: URL
    }

    public let root: URL
    let database: LibraryDatabase
    let clock: () -> Date

    public init(root: URL, clock: @escaping () -> Date = Date.init) throws {
        self.root = root
        self.clock = clock
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        database = try LibraryDatabase(root.appendingPathComponent("calls.sqlite3"))
        try database.transaction {
            try database.execute("""
                CREATE TABLE IF NOT EXISTS calls (
                    id TEXT PRIMARY KEY NOT NULL,
                    started_at REAL NOT NULL,
                    duration REAL NOT NULL
                ) STRICT
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS tracks (
                    call_id TEXT NOT NULL REFERENCES calls(id),
                    source TEXT NOT NULL CHECK(source IN ('mic','system')),
                    path TEXT NOT NULL,
                    offset REAL NOT NULL,
                    duration REAL NOT NULL,
                    capture_issue TEXT,
                    PRIMARY KEY(call_id, source)
                ) STRICT
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS track_identities (
                    call_id TEXT NOT NULL,
                    source TEXT NOT NULL,
                    payload BLOB NOT NULL,
                    PRIMARY KEY(call_id, source),
                    FOREIGN KEY(call_id, source) REFERENCES tracks(call_id, source)
                ) STRICT
                """)
            try createContextTables()
            try createPipelineTables()
            try createCorrectionTables()
            try createVoiceTables()
            try createNotesTable()
            try createTransferTable()
            try createSummaryTables()
            try createRetentionTables()
            try database.execute("""
                CREATE TABLE IF NOT EXISTS incomplete_captures (
                    call_id TEXT PRIMARY KEY NOT NULL REFERENCES calls(id)
                ) STRICT
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS recording_marks (
                    call_id TEXT NOT NULL REFERENCES calls(id),
                    position REAL NOT NULL,
                    PRIMARY KEY(call_id, position)
                ) STRICT
                """)
        }
    }

    public func makeCapture() throws -> Capture {
        let audio = root.appendingPathComponent("recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        let id = UUID()
        let directory = audio.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return Capture(id: id, directory: directory)
    }

    /// The normal stop path, also used with controlled tracks. A repeat cannot change already confirmed data.
    public func saveStopped(_ capture: Capture, startedAt: Date, audio: AudioTimes, marks: [Double] = [],
                            captureIncomplete: Bool = false) throws {
        let validStart: (Double?) -> Double? = { time in time.flatMap { $0.isFinite ? $0 : nil } }
        let micStart = validStart(audio.micStart)
        let systemStart = validStart(audio.systemStart)
        let offsets = TrackOffsets(AudioTimes(micStart: micStart, systemStart: systemStart))
        let tracks: [LibraryTrack] = [
            track(.mic, in: capture, offset: offsets.mic, duration: audio.micSeconds, validStart: micStart != nil),
            track(.system, in: capture, offset: offsets.system, duration: audio.systemSeconds, validStart: systemStart != nil)
        ]
        let duration = tracks.filter { $0.captureIssue == nil }.map { $0.offset + $0.duration }.max() ?? 0
        try database.transaction {
            let inserted = try database.execute("""
                INSERT INTO calls (id, started_at, duration) VALUES (?, ?, ?) ON CONFLICT (id) DO NOTHING
                """, [.text(capture.id.uuidString), .real(startedAt.timeIntervalSince1970), .real(duration)])
            guard inserted == 1 else { return }
            if captureIncomplete {
                try database.execute("INSERT INTO incomplete_captures (call_id) VALUES (?)", [.text(capture.id.uuidString)])
            }
            try database.execute("""
                INSERT INTO call_processing (call_id, decision, draft) VALUES (?, 'draft', ?)
                """, [.text(capture.id.uuidString), try encoded(LibraryCallContext())])
            for track in tracks {
                try database.execute("""
                    INSERT INTO tracks (call_id, source, path, offset, duration, capture_issue) VALUES (?, ?, ?, ?, ?, ?)
                    """, [.text(capture.id.uuidString), .text(track.source.rawValue), .text(track.url.path),
                          .real(track.offset), .real(track.duration), track.captureIssue.map { .text($0.rawValue) } ?? .null])
                if let identity = track.identity { try storeIdentity(identity, of: track.source, in: capture.id) }
            }
            for mark in Set(marks) where mark.isFinite && mark >= 0 && mark <= duration {
                try database.execute("INSERT INTO recording_marks (call_id, position) VALUES (?, ?)",
                                     [.text(capture.id.uuidString), .real(mark)])
            }
        }
    }

    public func marks(for call: UUID) throws -> [Double] {
        try database.rows("SELECT position FROM recording_marks WHERE call_id = ? ORDER BY position",
                          [.text(call.uuidString)]) { sqlite3_column_double($0, 0) }
    }

    private func track(_ source: AudioSource, in capture: Capture, offset: Double, duration: Double,
                       validStart: Bool) -> LibraryTrack {
        let url = capture.directory.appendingPathComponent(source.fileName)
        var issue: LibraryTrack.Issue?
        let identity = LibraryAudioIdentity(url)
        if identity == nil || !FileManager.default.isReadableFile(atPath: url.path) {
            issue = .missing
        } else if !validStart || !offset.isFinite || !duration.isFinite || duration <= 0 || !(offset + duration).isFinite {
            issue = .invalidTiming
        }
        return LibraryTrack(source: source, url: url, offset: issue == nil ? offset : 0,
                            duration: issue == nil ? duration : 0, captureIssue: issue, identity: identity)
    }

    public func calls() throws -> [LibraryCall] {
        try database.rows("SELECT id, started_at, duration FROM calls ORDER BY started_at DESC, id") { row in
            guard let id = LibraryDatabase.text(row, 0).flatMap(UUID.init(uuidString:)) else {
                throw LibraryDatabase.Failure(detail: "Invalid call ID")
            }
            return LibraryCall(id: id, startedAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 1)),
                               duration: sqlite3_column_double(row, 2))
        }
    }

    public func tracks(for id: UUID) throws -> [LibraryTrack] {
        try database.rows("""
            SELECT t.source, t.path, t.offset, t.duration, t.capture_issue, i.payload
            FROM tracks t LEFT JOIN track_identities i ON i.call_id = t.call_id AND i.source = t.source
            WHERE t.call_id = ? ORDER BY t.source
            """, [.text(id.uuidString)]) { row in
            guard let source = LibraryDatabase.text(row, 0).flatMap(AudioSource.init(rawValue:)),
                  let path = LibraryDatabase.text(row, 1) else {
                throw LibraryDatabase.Failure(detail: "Invalid audio track")
            }
            return LibraryTrack(source: source, url: URL(fileURLWithPath: path),
                                offset: sqlite3_column_double(row, 2), duration: sqlite3_column_double(row, 3),
                                captureIssue: LibraryDatabase.text(row, 4).flatMap(LibraryTrack.Issue.init(rawValue:)),
                                identity: try LibraryDatabase.blob(row, 5).map { try JSONDecoder().decode(LibraryAudioIdentity.self, from: $0) })
        }
    }

    func storeIdentity(_ identity: LibraryAudioIdentity, of source: AudioSource, in call: UUID) throws {
        try database.execute("""
            INSERT INTO track_identities (call_id, source, payload) VALUES (?, ?, ?)
            ON CONFLICT (call_id, source) DO UPDATE SET payload = excluded.payload
            """, [.text(call.uuidString), .text(source.rawValue), try encoded(identity)])
    }

    public func dataVersion() throws -> Int64 {
        try database.rows("PRAGMA data_version") { sqlite3_column_int64($0, 0) }.first ?? 0
    }
}
