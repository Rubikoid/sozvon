import Foundation
import SQLite3

/// The confirmation describes one identity, not a display name or an entire merge group.
public struct LibraryVoiceDeletion: Identifiable, Equatable, Sendable {
    public let voice: LibraryVoice
    public var id: UUID { voice.id }
    fileprivate let links: [LibraryVoiceLink]
    fileprivate let samples: [LibraryVoiceSample]

    fileprivate var calls: Set<UUID> { Set(links.map(\.call)) }
    public var callCount: Int { calls.count }
    public var sampleCount: Int { samples.count }
}

extension CallLibrary {
    public func voiceDeletion(for voice: LibraryVoice) throws -> LibraryVoiceDeletion {
        let people = try voices()
        guard people.contains(voice) else { throw Self.staleDeletion }
        guard voice.mergedInto == nil, !people.contains(where: { $0.mergedInto == voice.id }) else {
            throw LibraryDatabase.Failure(detail: L("Сначала отмените слияние голосов."))
        }
        return LibraryVoiceDeletion(voice: voice, links: try voiceLinks().filter { $0.voice == voice.id },
                                    samples: try voiceSamples().filter { $0.voice == voice.id })
    }

    private static var staleDeletion: LibraryDatabase.Failure {
        .init(detail: L("Карточка голоса изменилась. Проверьте её перед удалением."))
    }

    public func deleteVoice(_ deletion: LibraryVoiceDeletion) throws {
        let files: Set<URL> = try database.transaction {
            guard try voiceDeletion(for: deletion.voice) == deletion else { throw Self.staleDeletion }
            let id = deletion.voice.id
            let key: [LibraryDatabase.Value] = [.text(id.uuidString)]
            // Like an explicit unlink: historical matching must not enroll these speakers again.
            try database.execute("""
                INSERT INTO voice_link_exclusions (call_id, speaker)
                SELECT call_id, speaker FROM voice_links WHERE voice_id = ? ON CONFLICT DO NOTHING
                """, key)
            try database.execute("DELETE FROM voice_links WHERE voice_id = ?", key)
            for call in deletion.calls { try invalidateActivation(of: call) }
            try database.execute("UPDATE summary_task_edits SET voice_id = NULL WHERE voice_id = ?", key)
            try removeVoiceProposals(for: id)
            try database.execute("DELETE FROM voice_samples WHERE voice_id = ?", key)
            guard try database.execute("DELETE FROM voice_ids WHERE id = ?", key) == 1 else { throw Self.staleDeletion }

            guard !deletion.samples.isEmpty else { return [] }
            let removed = Set(deletion.samples.flatMap(\.clips).map(\.file))
            let shared = Set(try voiceSamples().flatMap(\.clips).map { $0.file.resolvingSymlinksInPath().path })
            return removed.filter { !shared.contains($0.resolvingSymlinksInPath().path) }
        }
        // Files are not transactional. A rollback must leave every sample playable.
        var failures: [String] = []
        for file in files {
            do { try removeExportedClip(file) }
            catch {
                failures.append(L("Голос удалён, но не удалось удалить файл эталона %@: %@", file.path, error.localizedDescription))
            }
        }
        if !failures.isEmpty { throw LibraryDatabase.Failure(detail: failures.joined(separator: "\n")) }
    }

    private func removeVoiceProposals(for id: UUID) throws {
        // These references live inside JSON arrays, not foreign keys.
        let rows = try database.rows("SELECT rowid, payload FROM voice_proposals") { row in
            (sqlite3_column_int64(row, 0), try decodeColumn([UUID].self, row, 1))
        }
        for (row, ids) in rows where ids.contains(id) {
            let remaining = ids.filter { $0 != id }
            if remaining.isEmpty {
                try database.execute("DELETE FROM voice_proposals WHERE rowid = ?", [.integer(row)])
            } else {
                try database.execute("UPDATE voice_proposals SET payload = ? WHERE rowid = ?",
                                     [try encoded(remaining), .integer(row)])
            }
        }
    }

    /// Only the exporter's voice-samples/<UUID>/<index>.m4a belongs to us, never a recording or a whole folder.
    private func removeExportedClip(_ file: URL) throws {
        let folder = file.deletingLastPathComponent()
        let exports = root.resolvingSymlinksInPath().appendingPathComponent("voice-samples")
        guard file.isFileURL, folder.deletingLastPathComponent().resolvingSymlinksInPath().path == exports.path,
              UUID(uuidString: folder.lastPathComponent) != nil,
              let index = UInt(file.deletingPathExtension().lastPathComponent),
              file.lastPathComponent == "\(index).m4a", FileManager.default.fileExists(atPath: file.path) else { return }
        guard let identity = LibraryAudioIdentity(file) else { throw CocoaError(.fileReadCorruptFile) }
        try identity.unlinkRecording(file)
        if rmdir(folder.path) != 0, errno != ENOTEMPTY, errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
