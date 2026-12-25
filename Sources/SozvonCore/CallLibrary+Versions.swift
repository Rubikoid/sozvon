import Foundation
import SQLite3

public struct LibraryVersion: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let context: LibraryCallContext
    public let projectTitle: String?
    public let words: Input
    public let diarization: Input?
    public let echoRun: UUID?
    public let active: Bool

    public struct Input: Equatable, Sendable {
        public let run: UUID
        public let model: String?
        public let revision: String?
    }
}

extension CallLibrary {
    public func versions(of id: UUID) throws -> [LibraryVersion] {
        try database.rows("""
            SELECT v.id, v.created_at, v.context, a.version_id = v.id,
                   w.id, w.model, w.model_revision, d.id, d.model, d.model_revision, e.echo_run
            FROM call_versions v LEFT JOIN active_versions a ON a.call_id = v.call_id
            JOIN stage_results w ON w.id = v.word_run
            LEFT JOIN stage_results d ON d.id = v.diar_run
            LEFT JOIN version_echo_runs e ON e.version_id = v.id
            WHERE v.call_id = ? ORDER BY v.created_at DESC, v.id
            """, [.text(id.uuidString)]) { row in
            func input(at index: Int32) -> LibraryVersion.Input? {
                LibraryDatabase.text(row, index).flatMap(UUID.init(uuidString:)).map {
                    LibraryVersion.Input(run: $0, model: LibraryDatabase.text(row, index + 1),
                                         revision: LibraryDatabase.text(row, index + 2))
                }
            }
            guard let version = LibraryDatabase.text(row, 0).flatMap(UUID.init(uuidString:)), let words = input(at: 4) else {
                throw LibraryDatabase.Failure(detail: "Invalid transcript version ID")
            }
            let context = try decodeColumn(LibraryRecognitionContext.self, row, 2)
            return LibraryVersion(id: version, createdAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 1)),
                                  context: context.call, projectTitle: context.project?.title, words: words,
                                  diarization: input(at: 7), echoRun: LibraryDatabase.text(row, 10).flatMap(UUID.init(uuidString:)),
                                  active: sqlite3_column_int(row, 3) == 1)
        }
    }

    public func transcript(version: UUID, of id: UUID) throws -> LibraryTranscript? {
        try database.rows("SELECT transcript FROM call_versions WHERE call_id = ? AND id = ?",
                          [.text(id.uuidString), .text(version.uuidString)]) { row in
            try decodeColumn(LibraryTranscript.self, row, 0)
        }.first
    }

    public func useVersion(_ version: UUID, of id: UUID) throws {
        try database.transaction {
            if try activateVersion(version, of: id) { try invalidateActivation(of: id) }
        }
    }

    @discardableResult
    func activateVersion(_ version: UUID, of id: UUID) throws -> Bool {
        try database.execute("""
            INSERT INTO active_versions (call_id, version_id)
            SELECT call_id, id FROM call_versions WHERE call_id = ? AND id = ?
            ON CONFLICT (call_id) DO UPDATE SET version_id = excluded.version_id
            WHERE active_versions.version_id != excluded.version_id
            """, [.text(id.uuidString), .text(version.uuidString)]) == 1
    }

    public func changeProject(_ project: UUID?, for id: UUID) throws {
        try database.transaction {
            guard var context = try pipeline(for: id)?.context, context.project != project else { return }
            context.project = project
            try database.execute("UPDATE call_processing SET draft = ? WHERE call_id = ?",
                                 [try encoded(context), .text(id.uuidString)])
            try invalidateActivation(of: id)
        }
    }

    @discardableResult
    public func reprocess(_ context: LibraryCallContext, for id: UUID) throws -> Bool {
        try database.transaction {
            guard try pipeline(for: id)?.decision == .confirmed,
                  try pipeline(for: id)?.steps.contains(where: { $0.status == .running }) == false,
                  try hasAudioForReprocess(id) else { return false }
            let project = try projects().first { $0.id == context.project }
            let snapshot = LibraryRecognitionContext(call: context, project: project, common: try vocabulary())
            if let run = try versions(of: id).first(where: \.active)?.diarization?.run {
                try reuseStage(.diarize, run: run, for: id)
            }
            try database.execute("""
                UPDATE call_processing SET draft = ?, confirmed = ? WHERE call_id = ?
                """, [try encoded(context), try encoded(snapshot), .text(id.uuidString)])
            try database.execute("DELETE FROM call_stages WHERE call_id = ? AND step IN ('words','echo','voices')", [.text(id.uuidString)])
            try storeActivation(for: id)
            return true
        }
    }

    @discardableResult
    public func rediarize(_ id: UUID) throws -> Bool {
        try database.transaction {
            guard try pipeline(for: id)?.decision == .confirmed,
                  try pipeline(for: id)?.steps.contains(where: { $0.status == .running }) == false,
                  let selected = try versions(of: id).first(where: \.active),
                  try hasAudioForReprocess(id),
                  try tracks(for: id).contains(where: { $0.source == .system && $0.available }) else { return false }
            let echo = selected.echoRun
            if let echo {
                try reuseStage(.echo, run: echo, for: id)
            } else if try productRun(.words, for: id) != selected.words.run || productRun(.echo, for: id) == nil {
                try database.execute("DELETE FROM call_stages WHERE call_id = ? AND step = 'echo'", [.text(id.uuidString)])
            }
            try reuseStage(.words, run: selected.words.run, for: id)
            try database.execute("""
                UPDATE call_processing SET confirmed = (SELECT context FROM call_versions WHERE id = ?) WHERE call_id = ?
                """, [.text(selected.id.uuidString), .text(id.uuidString)])
            try database.execute("DELETE FROM call_stages WHERE call_id = ? AND step IN ('diarize','voices')",
                                 [.text(id.uuidString)])
            try storeActivation(for: id)
            return true
        }
    }

    func createActivationTables() throws {
        try database.execute("""
            CREATE TABLE IF NOT EXISTS call_activation_epoch (
                call_id TEXT PRIMARY KEY NOT NULL REFERENCES calls(id),
                epoch INTEGER NOT NULL
            ) STRICT
            """)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS pending_activations (
                call_id TEXT PRIMARY KEY NOT NULL REFERENCES calls(id),
                epoch INTEGER NOT NULL,
                base TEXT REFERENCES call_versions(id),
                activated TEXT REFERENCES call_versions(id)
            ) STRICT
            """)
    }

    func storeActivation(for call: UUID, voicesOnly: Bool = false) throws {
        let active = try versions(of: call).first(where: \.active)
        let id = active.map { LibraryDatabase.Value.text($0.id.uuidString) } ?? .null
        try database.execute("""
            INSERT INTO pending_activations (call_id, epoch, base, activated)
            VALUES (?, COALESCE((SELECT epoch FROM call_activation_epoch WHERE call_id = ?), 0), ?, ?)
            ON CONFLICT (call_id) DO UPDATE SET epoch = excluded.epoch, base = excluded.base, activated = excluded.activated
            """, [.text(call.uuidString), .text(call.uuidString), id, voicesOnly ? id : .null])
        try updateAudioReadiness(for: call, now: clock())
    }

    func invalidateActivation(of call: UUID) throws {
        try database.execute("""
            INSERT INTO call_activation_epoch (call_id, epoch) VALUES (?, 1)
            ON CONFLICT (call_id) DO UPDATE SET epoch = epoch + 1
            """, [.text(call.uuidString)])
        try updateAudioReadiness(for: call, now: clock())
    }

    func activation(for call: UUID) throws -> (base: UUID?, current: Bool, activated: UUID?)? {
        try database.rows("""
            SELECT p.base, p.epoch = COALESCE(e.epoch, 0), p.activated
            FROM pending_activations p LEFT JOIN call_activation_epoch e ON e.call_id = p.call_id
            WHERE p.call_id = ?
            """, [.text(call.uuidString)]) { row in
            (LibraryDatabase.text(row, 0).flatMap(UUID.init(uuidString:)), sqlite3_column_int(row, 1) == 1,
             LibraryDatabase.text(row, 2).flatMap(UUID.init(uuidString:)))
        }.first
    }

    func canApplyVoiceStage(to call: UUID) throws -> Bool {
        guard let state = try activation(for: call), state.current, let version = state.activated else { return false }
        return try versions(of: call).first(where: \.active)?.id == version
    }

    func applyActivation(_ version: UUID, to call: UUID) throws {
        try activateVersion(version, of: call)
        try database.execute("UPDATE pending_activations SET activated = ? WHERE call_id = ?",
                             [.text(version.uuidString), .text(call.uuidString)])
    }

    public func hasAudioForReprocess(_ call: UUID) throws -> Bool {
        let original = try tracks(for: call).filter { $0.captureIssue == nil }
        return !original.isEmpty && original.allSatisfy(\.available)
    }
}
