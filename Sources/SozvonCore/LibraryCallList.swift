import Foundation

/// Read-only presentation snapshot for the calls sidebar. Loading it is separate from filtering keystrokes.
public struct LibraryCallList: Sendable {
    public struct Row: Identifiable, Equatable, Sendable {
        public enum Status: Equatable, Sendable {
            case draft, waiting, running, failed, skipped, transcript
        }

        public var id: UUID { call.id }
        public let call: LibraryCall
        public let title: String
        public let project: UUID?
        public let projectTitle: String?
        public let status: Status
        public let staleSummary: Bool
        public let target: LibrarySearchHit.Target
    }

    private struct Entry: Sendable {
        let context: LibraryCallContext
        let row: Row
    }

    private let entries: [Entry]
    private let index: LibrarySearchIndex

    public static func title(for context: LibraryCallContext, project: String?) -> String {
        let topic = context.topic.trimmingCharacters(in: .whitespacesAndNewlines)
        return !topic.isEmpty ? topic : project ?? L("Звонок")
    }

    public init(library: CallLibrary, includeText: Bool) throws {
        index = try library.searchIndex(includeText: includeText)
        entries = try index.search("").map { hit in
            let state = try library.pipeline(for: hit.id)
            let context = state?.context ?? LibraryCallContext()
            let status: Row.Status
            if state?.decision != .confirmed {
                status = state?.decision == .draft ? .draft : .skipped
            } else if state?.steps.contains(where: { $0.status == .running }) == true {
                status = .running
            } else if try library.versions(of: hit.id).contains(where: \.active) {
                status = .transcript
            } else if state?.steps.contains(where: { $0.status == .failed }) == true {
                status = .failed
            } else {
                status = .waiting
            }
            let row = Row(call: hit.call, title: Self.title(for: context, project: hit.projectTitle),
                          project: context.project, projectTitle: hit.projectTitle, status: status,
                          staleSummary: hit.staleSummary, target: .catalogue)
            return Entry(context: context, row: row)
        }
    }

    public func rows(query: String, project: UUID?) -> [Row] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = Dictionary(uniqueKeysWithValues: index.search(query).map { ($0.id, $0.target) })
        return entries.compactMap { entry in
            let row = entry.row
            guard project == nil || row.project == project else { return nil }
            if let target = matches[row.id] {
                return Row(call: row.call, title: row.title, project: row.project,
                           projectTitle: row.projectTitle, status: row.status,
                           staleSummary: row.staleSummary, target: target)
            }
            let metadata = [entry.context.terms, row.call.startedAt.formatted(date: .long, time: .shortened)]
            return metadata.contains { $0.localizedStandardContains(query) } ? row : nil
        }
    }
}
