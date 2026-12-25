import Foundation

/// Call operations are shared by local HTTP and the UI, but only note writes are exposed here.
public enum LibraryMCP {
    public static func call(_ method: String, arguments args: [String: Any], library: CallLibrary) throws -> Any {
        let limit = max(0, min(args["limit"] as? Int ?? 20, 200))
        let input: (String) -> String = { (args[$0] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        switch method {
        case "list_profiles":
            return try library.projects().map { ["id": $0.id.uuidString, "title": $0.title] }
        case "list_calls", "search_calls":
            let queries = method == "list_calls" ? [input("query")] : [input("text")] + (args["also"] as? [String] ?? [])
            var seen = Set<UUID>()
            var hits: [[String: Any]] = []
            for query in queries {
                for match in try library.search(query) where seen.insert(match.id).inserted {
                    let context = try library.pipeline(for: match.id)?.context
                    hits.append([
                        "id": match.id.uuidString, "started_at": match.call.startedAt.ISO8601Format(),
                        "duration": match.call.duration, "topic": context?.topic ?? "",
                        "project_id": context?.project?.uuidString as Any? ?? NSNull(),
                        "project_title": match.projectTitle as Any? ?? NSNull(), "match": searchTarget(match.target),
                        "excerpt": match.excerpt, "summary_needs_review": match.staleSummary,
                    ])
                }
            }
            return Array(hits.prefix(limit))
        case "get_call":
            let id = try identifier(input("call_id"))
            guard try library.calls().contains(where: { $0.id == id }) else { throw Failure("Call not found") }
            let part = input("part").isEmpty ? "summary" : input("part")
            guard ["summary", "transcript", "both"].contains(part) else { throw Failure("Unknown part") }
            var result: [String: Any] = ["id": id.uuidString, "notes": try library.notes(in: id).map {
                ["id": $0.id.uuidString, "text": $0.text, "created_at": $0.createdAt.ISO8601Format(), "author": $0.author.rawValue]
            }]
            if part != "summary", let text = try library.transcript(for: id) {
                let labels = try library.voiceNames(in: id)
                result["transcript"] = text.utterances.map { line -> [String: Any] in
                    ["id": line.id, "start": line.start, "end": line.end, "source": line.source.rawValue,
                     "speaker_id": line.speaker as Any? ?? NSNull(), "candidates": line.candidates, "attribution": line.attribution,
                     "speaker": line.speaker.flatMap { labels[$0] } ?? text.label(for: line),
                     "text": line.words.map(\.text).filter { !$0.isEmpty }.joined(separator: " ")]
                }
                result["partial"] = text.partial
            }
            if part != "transcript", let summary = try library.summary(for: id) {
                var projected = try JSONSerialization.jsonObject(with: JSONEncoder().encode(summary.payload)) as? [String: Any] ?? [:]
                let names = Dictionary(uniqueKeysWithValues: try library.voices().compactMap { item in item.name.map { (item.id, $0) } })
                projected["tasks"] = try library.commitments(in: summary).map { task($0, names: names) }
                result["summary"] = projected
                result["summary_needs_review"] = summary.stale
                let source = try library.historicalTranscript(for: summary.input)
                result["summary_citation_times"] = Dictionary(uniqueKeysWithValues: (source?.utterances ?? []).map {
                    (String($0.id), $0.start)
                })
                result["summary_version"] = summary.input.version.uuidString
                result["summary_revision"] = summary.input.revision.uuidString
            }
            return result
        case "get_person", "get_commitments":
            let person = input(method == "get_person" ? "name" : "person")
            if method == "get_person", person.isEmpty { throw Failure("Specify a voice ID or its name") }
            let voices = try library.voices().filter { $0.mergedInto == nil }
            let requested = try resolvePerson(person, voices: voices, library: library)
            if requested.count > 1 {
                return ["ambiguous": requested.map { ["id": $0.id.uuidString, "name": $0.name ?? ""] }]
            }
            if !person.isEmpty && requested.isEmpty { throw Failure("Voice not found; use the voice ID") }
            let voice = requested.first?.id
            let project = input("project")
            let projectID = try project.isEmpty ? nil : identifier(project)
            let names = Dictionary(uniqueKeysWithValues: voices.compactMap { item in item.name.map { (item.id, $0) } })
            let commitments = try library.commitments(voice: voice, project: projectID, includeStale: true)
                .filter { args["include_done"] as? Bool == true || $0.status != .done }
            var current: [[String: Any]] = []
            var stale: [[String: Any]] = []
            for item in commitments {
                let row = task(item, names: names)
                if item.stale { stale.append(row) } else { current.append(row) }
            }
            var result: [String: Any] = ["current": Array(current.prefix(limit)), "needs_review": Array(stale.prefix(limit))]
            if method == "get_person", let pick = requested.first {
                result["id"] = pick.id.uuidString
                result["name"] = pick.name as Any? ?? NSNull()
                result["calls"] = try library.voiceLinks().filter { try library.canonicalVoice($0.voice) == pick.id }
                    .map { $0.call.uuidString }
            }
            return result
        case "add_note":
            let note = try library.addNote(input("text"), to: identifier(input("call_id")), author: .mcp)
            return ["id": note.id.uuidString, "call_id": note.call.uuidString, "author": note.author.rawValue]
        case "delete_note":
            return ["deleted": try library.deleteNote(identifier(input("note_id")), from: identifier(input("call_id")))]
        default:
            throw Failure("Unknown library tool")
        }
    }

    private static func task(_ item: LibraryCommitment, names: [UUID: String]) -> [String: Any] {
        [
            "call_id": item.call.uuidString, "text": item.action.text, "citations": item.action.citations,
            "status": item.status.rawValue, "owner_kind": item.action.owner.kind.rawValue,
            "speaker_id": item.action.owner.speaker as Any? ?? NSNull(),
            "mentioned_name": item.action.owner.name as Any? ?? NSNull(),
            "voice_id": item.voice?.uuidString as Any? ?? NSNull(),
            "owner": (item.voice.flatMap { names[$0] } ?? item.action.owner.name) as Any? ?? NSNull(),
            "due": item.action.due as Any? ?? NSNull(), "needs_review": item.stale,
        ]
    }

    private static func searchTarget(_ target: LibrarySearchHit.Target) -> [String: Any] {
        switch target {
        case .catalogue: return ["part": "call"]
        case .speech(let seconds): return ["part": "transcript", "start": seconds]
        case .summary: return ["part": "summary"]
        case .note(let id): return ["part": "note", "note_id": id.uuidString]
        }
    }

    private static func resolvePerson(_ name: String, voices: [LibraryVoice], library: CallLibrary) throws -> [LibraryVoice] {
        if name.isEmpty { return [] }
        if let id = UUID(uuidString: name) {
            let canonical = try library.canonicalVoice(id)
            return voices.filter { $0.id == canonical }
        }
        return voices.filter { $0.name?.caseInsensitiveCompare(name) == .orderedSame }
    }

    private static func identifier(_ text: String) throws -> UUID {
        guard let id = UUID(uuidString: text) else { throw Failure("Expected a library UUID") }
        return id
    }

    private struct Failure: LocalizedError {
        let detail: String
        var errorDescription: String? { detail }
        init(_ detail: String) { self.detail = detail }
    }
}
