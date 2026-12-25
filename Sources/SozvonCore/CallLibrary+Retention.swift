import Foundation
import SQLite3

public struct LibraryRetentionState: Equatable, Sendable {
    public let readySince: Date?
    public let removedAt: Date?
    public let failure: String?
}

extension CallLibrary {
    func createRetentionTables() throws {
        try database.execute("""
            CREATE TABLE IF NOT EXISTS audio_retention (
                call_id TEXT PRIMARY KEY NOT NULL REFERENCES calls(id),
                ready_since REAL,
                removed_at REAL,
                failure TEXT
            ) STRICT
            """)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS audio_removal_plan (
                call_id TEXT NOT NULL REFERENCES calls(id),
                path TEXT NOT NULL,
                done INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY(call_id, path)
            ) STRICT
            """)
    }

    public func retentionDays() throws -> Int {
        try database.rows("SELECT payload FROM library_settings WHERE key = 'retention-days'") { row in
            try decodeColumn(Int.self, row, 0)
        }.first ?? 0
    }

    public func setRetentionDays(_ days: Int) throws {
        guard AudioRetention.choices.contains(days) else { throw LibraryDatabase.Failure(detail: "Invalid retention interval") }
        try database.execute("""
            INSERT INTO library_settings (key, payload) VALUES ('retention-days', ?)
            ON CONFLICT(key) DO UPDATE SET payload = excluded.payload
            """, [try encoded(days)])
    }

    public func retention(for id: UUID) throws -> LibraryRetentionState? {
        try database.rows("SELECT ready_since, removed_at, failure FROM audio_retention WHERE call_id = ?",
                          [.text(id.uuidString)]) { row in
            func date(_ i: Int32) -> Date? {
                sqlite3_column_type(row, i) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(row, i))
            }
            return LibraryRetentionState(readySince: date(0), removedAt: date(1), failure: LibraryDatabase.text(row, 2))
        }.first
    }

    public func updateAudioReadiness(now: Date = Date()) throws {
        for call in try calls() {
            try database.transaction { try updateAudioReadiness(for: call.id, now: now) }
        }
    }

    func updateAudioReadiness(for id: UUID, now: Date) throws {
        if try retention(for: id)?.removedAt != nil { return }
        let ready = try audioReady(for: id)
        if ready {
            try database.execute("""
                INSERT INTO audio_retention (call_id, ready_since) VALUES (?, ?)
                ON CONFLICT(call_id) DO UPDATE SET ready_since = COALESCE(ready_since, excluded.ready_since)
                """, [.text(id.uuidString), .real(now.timeIntervalSince1970)])
        } else {
            try database.execute("UPDATE audio_retention SET ready_since = NULL WHERE call_id = ?", [.text(id.uuidString)])
        }
    }

    private func audioReady(for id: UUID) throws -> Bool {
        guard try database.rows("SELECT 1 FROM incomplete_captures WHERE call_id = ?", [.text(id.uuidString)], read: { _ in true }).isEmpty,
              let processing = try pipeline(for: id), processing.decision == .confirmed,
              LibraryStep.allCases.allSatisfy({ step in processing.steps.contains { $0.step == step && $0.status == .succeeded } }),
              let version = try versions(of: id).first(where: \.active),
              try productRun(.words, for: id) == version.words.run,
              try productRun(.diarize, for: id) == version.diarization?.run,
              try (version.echoRun == nil || productRun(.echo, for: id) == version.echoRun),
              try tracks(for: id).allSatisfy({ $0.captureIssue == nil && $0.identity != nil }),
              let transcript = try transcript(for: id), !transcript.partial, transcript.pendingCorrections.isEmpty,
              !transcript.review.contains(where: { $0.reason == .speaker || $0.reason == .echo || $0.reason == .overlap }),
              try pendingOriginals(for: id).isEmpty else { return false }
        let linked = Set(try voiceLinks(in: id).map(\.speaker))
        guard transcript.speakers.allSatisfy({ linked.contains($0) }) else { return false }
        let state = try summaryState(for: id)
        if processing.context.summarize || state != nil {
            guard state?.running == false, state?.failure == nil, try summary(for: id)?.stale == false else { return false }
        }
        if try audioStorage() != nil {
            let source = root.appendingPathComponent("recordings").path + "/"
            if try tracks(for: id).contains(where: { $0.captureIssue == nil && $0.url.path.hasPrefix(source) }) { return false }
        }
        return true
    }

    /// Preserve each successful removal in the plan so an interrupted pass is safe to repeat.
    @discardableResult
    public func removeExpiredAudio(for id: UUID, now: Date = Date(), busy: Bool = false) throws -> Bool {
        guard !busy else { return false }
        let days = try retentionDays()
        guard days > 0 else { return false }
        let eligible = try database.transaction {
            try updateAudioReadiness(for: id, now: now)
            guard let state = try retention(for: id), state.removedAt == nil, let since = state.readySince,
                  since.addingTimeInterval(Double(days) * 86_400) <= now else { return false }
            let recordings = try tracks(for: id).filter { $0.captureIssue == nil }
            guard !recordings.isEmpty else { return false }
            for track in recordings {
                try database.execute("""
                    INSERT INTO audio_removal_plan (call_id, path) VALUES (?, ?) ON CONFLICT(call_id, path) DO NOTHING
                    """, [.text(id.uuidString), .text(track.url.path)])
            }
            return true
        }
        guard eligible else { return false }

        do {
            let pending = try database.rows("SELECT path FROM audio_removal_plan WHERE call_id = ? AND done = 0 ORDER BY path",
                                            [.text(id.uuidString)]) { LibraryDatabase.text($0, 0) }.compactMap { $0 }
            let tracks = Dictionary(uniqueKeysWithValues: try tracks(for: id).map { ($0.url.path, $0) })
            for path in pending {
                guard let track = tracks[path], track.identity?.onOriginalVolume(track.url.deletingLastPathComponent()) == true else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
            }
            for path in pending {
                let removed = try database.transaction {
                    guard try audioReady(for: id) else { return false }
                    guard let track = tracks[path], let identity = track.identity else { throw CocoaError(.fileReadNoSuchFile) }
                    try identity.unlinkRecording(track.url)
                    try database.execute("UPDATE audio_removal_plan SET done = 1 WHERE call_id = ? AND path = ?",
                                         [.text(id.uuidString), .text(path)])
                    return true
                }
                guard removed else { return false }
            }
            try database.execute("UPDATE audio_retention SET removed_at = ?, failure = NULL WHERE call_id = ?",
                                 [.real(now.timeIntervalSince1970), .text(id.uuidString)])
            return true
        } catch {
            try database.execute("UPDATE audio_retention SET failure = ? WHERE call_id = ?",
                                 [.text(error.localizedDescription), .text(id.uuidString)])
            return false
        }
    }
}
