import Foundation

public struct LibraryCommitment: Equatable, Sendable {
    public let summary: UUID
    public let call: UUID
    public let project: UUID?
    public let index: Int
    public let action: LibrarySummaryPayload.Action
    public let voice: UUID?
    public let status: LibrarySummaryPayload.Action.Status
    public let stale: Bool
}

extension CallLibrary {
    public func commitments(voice: UUID? = nil, project: UUID? = nil, includeStale: Bool = false) throws -> [LibraryCommitment] {
        let selectedVoice = try voice.map { try canonicalVoice($0) }
        return try calls().flatMap { call -> [LibraryCommitment] in
            guard let summary = try summary(for: call.id), includeStale || !summary.stale else { return [] }
            let currentProject = try pipeline(for: call.id)?.context.project
            guard project == nil || currentProject == project else { return [] }
            return try commitments(in: summary).filter { selectedVoice == nil || selectedVoice == $0.voice }
        }
    }

    public func commitments(in summary: LibrarySummary) throws -> [LibraryCommitment] {
        let call = summary.input.call
        let project = try pipeline(for: call)?.context.project
        let links = Dictionary(uniqueKeysWithValues: try voiceLinks(in: call).map { ($0.speaker, $0.voice) })
        return try summary.payload.tasks.enumerated().map { index, task in
            let edit = try taskEdit(task: index, summary: summary.input.id)
            let origin = task.owner.kind == .speaker ? task.owner.speaker.flatMap { links[$0] } : edit.voice
            let owner = try origin.map { try canonicalVoice($0) }
            return LibraryCommitment(summary: summary.input.id, call: call, project: project, index: index, action: task,
                                     voice: owner, status: edit.status ?? task.status, stale: summary.stale)
        }
    }

    public func identifyMention(task index: Int, in summary: LibrarySummary, as voice: UUID) throws {
        guard summary.payload.tasks.indices.contains(index), summary.payload.tasks[index].owner.kind == .mentioned else { return }
        let id = try canonicalVoice(voice)
        try database.execute("""
            INSERT INTO summary_task_edits (summary_id, item, voice_id) VALUES (?, ?, ?)
            ON CONFLICT(summary_id, item) DO UPDATE SET voice_id = excluded.voice_id
            """, [.text(summary.input.id.uuidString), .integer(Int64(index)), .text(id.uuidString)])
    }

    public func changeTaskStatus(_ status: LibrarySummaryPayload.Action.Status, task index: Int, in summary: LibrarySummary) throws {
        guard summary.payload.tasks.indices.contains(index) else { return }
        try database.execute("""
            INSERT INTO summary_task_edits (summary_id, item, status) VALUES (?, ?, ?)
            ON CONFLICT(summary_id, item) DO UPDATE SET status = excluded.status
            """, [.text(summary.input.id.uuidString), .integer(Int64(index)), .text(status.rawValue)])
    }

    private func taskEdit(task index: Int, summary: UUID) throws -> (voice: UUID?, status: LibrarySummaryPayload.Action.Status?) {
        try database.rows("""
            SELECT voice_id, status FROM summary_task_edits WHERE summary_id = ? AND item = ?
            """, [.text(summary.uuidString), .integer(Int64(index))]) { row in
            let voice = LibraryDatabase.text(row, 0).flatMap(UUID.init(uuidString:))
            let status = LibraryDatabase.text(row, 1).flatMap(LibrarySummaryPayload.Action.Status.init(rawValue:))
            return (voice, status)
        }.first ?? (nil, nil)
    }
}
