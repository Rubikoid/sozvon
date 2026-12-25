import Foundation
import SQLite3

public struct LibraryNote: Identifiable, Equatable, Sendable {
    public enum Author: String, Sendable {
        case local, mcp
        public var title: String { self == .local ? L("Я") : "MCP" }
    }
    public let id: UUID
    public let call: UUID
    public let createdAt: Date
    public let text: String
    public let author: Author
}

public struct LibrarySearchHit: Identifiable, Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        case catalogue, speech(Double), note(UUID), summary
    }
    public var id: UUID { call.id }
    public let call: LibraryCall
    public let excerpt: String
    public let staleSummary: Bool
    public let projectTitle: String?
    public let target: Target
}

public struct LibrarySearchIndex: Sendable {
    let catalogue: [LibrarySearchHit]
    let fragments: [UUID: [(text: String, target: LibrarySearchHit.Target)]]

    public func search(_ query: String) -> [LibrarySearchHit] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return catalogue }
        return catalogue.compactMap { entry in
            guard let match = fragments[entry.id]?.first(where: { $0.text.localizedStandardContains(text) }) else { return nil }
            return LibrarySearchHit(call: entry.call, excerpt: match.text, staleSummary: entry.staleSummary,
                                    projectTitle: entry.projectTitle, target: match.target)
        }
    }
}

extension CallLibrary {
    func createNotesTable() throws {
        try database.execute("""
            CREATE TABLE IF NOT EXISTS call_notes (
                id TEXT PRIMARY KEY NOT NULL,
                call_id TEXT NOT NULL REFERENCES calls(id),
                created_at REAL NOT NULL,
                body TEXT NOT NULL CHECK(length(body) > 0)
            ) STRICT
            """)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS note_origins (
                note_id TEXT PRIMARY KEY NOT NULL REFERENCES call_notes(id) ON DELETE CASCADE,
                author TEXT NOT NULL
            ) STRICT
            """)
    }

    @discardableResult
    public func addNote(_ text: String, to call: UUID, author: LibraryNote.Author = .local, now: Date = Date()) throws -> LibraryNote {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryDatabase.Failure(detail: L("Заметка пуста.")) }
        guard trimmed.count <= 4000 else { throw LibraryDatabase.Failure(detail: L("Заметка длиннее 4000 символов.")) }
        let note = LibraryNote(id: UUID(), call: call, createdAt: now, text: trimmed, author: author)
        try database.transaction {
            let count = try database.rows("SELECT count(*) FROM call_notes WHERE call_id = ?", [.text(call.uuidString)]) {
                sqlite3_column_int64($0, 0)
            }.first ?? 0
            guard count < 200 else { throw LibraryDatabase.Failure(detail: L("В звонке уже 200 заметок.")) }
            try database.execute("INSERT INTO call_notes (id, call_id, created_at, body) VALUES (?, ?, ?, ?)",
                                 [.text(note.id.uuidString), .text(call.uuidString), .real(now.timeIntervalSince1970), .text(trimmed)])
            try database.execute("INSERT INTO note_origins (note_id, author) VALUES (?, ?)",
                                 [.text(note.id.uuidString), .text(author.rawValue)])
        }
        return note
    }

    public func notes(in call: UUID) throws -> [LibraryNote] {
        try database.rows("""
                          SELECT n.id, n.created_at, n.body, o.author FROM call_notes n
                          LEFT JOIN note_origins o ON o.note_id = n.id
                          WHERE n.call_id = ? ORDER BY n.created_at, n.id
                          """,
                          [.text(call.uuidString)]) { row in
            guard let id = LibraryDatabase.text(row, 0).flatMap(UUID.init(uuidString:)),
                  let text = LibraryDatabase.text(row, 2) else {
                throw LibraryDatabase.Failure(detail: "Invalid call note")
            }
            let author = LibraryDatabase.text(row, 3).flatMap(LibraryNote.Author.init(rawValue:)) ?? .local
            return LibraryNote(id: id, call: call, createdAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 1)),
                               text: text, author: author)
        }
    }

    @discardableResult
    public func deleteNote(_ id: UUID, from call: UUID) throws -> Bool {
        try database.execute("DELETE FROM call_notes WHERE id = ? AND call_id = ?", [.text(id.uuidString), .text(call.uuidString)]) == 1
    }

    public func search(_ query: String) throws -> [LibrarySearchHit] {
        try searchIndex(includeText: !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).search(query)
    }

    public func searchIndex(includeText: Bool = true) throws -> LibrarySearchIndex {
        let projects = Dictionary(uniqueKeysWithValues: try projects().map { ($0.id, $0.title) })
        var fragments: [UUID: [(String, LibrarySearchHit.Target)]] = [:]
        let catalogue = try calls().map { call in
            let context = try pipeline(for: call.id)?.context
            let summary = try selectedSummaryRow(for: call.id, includeContent: includeText)
            let title = context?.project.flatMap { projects[$0] }
            let entry = LibrarySearchHit(call: call, excerpt: context?.topic ?? "", staleSummary: summary?.stale == true,
                                         projectTitle: title, target: .catalogue)
            if includeText {
                let participants = try voiceNames(in: call.id)
                var items: [(String, LibrarySearchHit.Target)] = [(entry.excerpt, .catalogue), (title ?? "", .catalogue)]
                for line in try transcript(for: call.id)?.utterances ?? [] {
                    let text = line.words.map(\.text).joined(separator: " ")
                    let person = line.speaker.flatMap { participants[$0] }.map { $0 + ": " } ?? ""
                    items.append((person + text, .speech(line.start)))
                }
                items += participants.values.sorted().map { ($0, .catalogue) }
                items += try notes(in: call.id).map { ($0.text, .note($0.id)) }
                if let summary {
                    let payload = try JSONDecoder().decode(LibrarySummaryPayload.self, from: summary.payload)
                    items += ( [payload.overview] + payload.decisions.map(\.text)
                       + payload.tasks.map(\.text) + payload.questions ).map { ($0, .summary) }
                }
                fragments[call.id] = items
            }
            return entry
        }
        return LibrarySearchIndex(catalogue: catalogue, fragments: fragments)
    }

    public func markdown(for summary: LibrarySummary) throws -> String {
        let heading = summary.stale ? L("Саммари требует проверки") : L("Саммари")
        let payload = summary.payload
        var lines = ["## " + heading, "", payload.overview]
        if !payload.decisions.isEmpty {
            lines += ["", "### " + L("Решения"), ""]
            lines += payload.decisions.map { "- " + $0.text }
        }
        if !payload.tasks.isEmpty {
            lines += ["", "### " + L("Задачи"), ""]
            for item in try commitments(in: summary) {
                lines.append((item.status == .done ? "- [x] " : "- [ ] ") + item.action.text)
            }
        }
        if !payload.questions.isEmpty {
            lines += ["", "### " + L("Открытые вопросы"), ""]
            lines += payload.questions.map { "- " + $0 }
        }
        return lines.joined(separator: "\n")
    }

    public func markdown(for call: UUID) throws -> String {
        guard let item = try calls().first(where: { $0.id == call }) else {
            throw LibraryDatabase.Failure(detail: L("Звонок не найден."))
        }
        let title = try pipeline(for: call)?.context.topic
        var lines = ["# " + (title.flatMap { $0.isEmpty ? nil : $0 } ?? item.startedAt.formatted())]
        if let summary = try summary(for: call) {
            lines += ["", try markdown(for: summary)]
        }
        if let transcript = try transcript(for: call) {
            lines += ["", "## " + L("Расшифровка"), ""]
            let labels = try voiceNames(in: call)
            for utterance in transcript.utterances {
                let who = utterance.speaker.flatMap { labels[$0] } ?? transcript.label(for: utterance)
                let timestamp = Call.clock(Int(utterance.start), empty: "0:00")
                lines.append("**[\(timestamp)] \(who):** " + utterance.words.map(\.text).filter { !$0.isEmpty }.joined(separator: " "))
            }
        }
        let notes = try notes(in: call)
        if !notes.isEmpty {
            lines += ["", "## " + L("Заметки"), ""]
            lines += notes.map { "- " + $0.author.title + ": " + $0.text.replacingOccurrences(of: "\n", with: "\n  ") }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
