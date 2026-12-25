import Foundation

public enum SpeechCorrection: Codable, Equatable, Sendable {
    case text(String)
    case speaker(String)
    case split
    case merge(from: String, into: String)
    case echo(EchoDisposition)
}

public struct LibraryCorrection: Codable, Equatable, Sendable {
    public struct Anchor: Codable, Equatable, Sendable {
        public let speech: SpeechWord
        public let speaker: String?
    }

    public let change: SpeechCorrection
    public let anchors: [Anchor]
    public let resultingSpeaker: String?
}

public struct PendingSpeechCorrection: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let correction: LibraryCorrection
}

extension LibraryTranscript {
    /// A changed tokenizer may produce a different text. Require strong, unique overlap on both
    /// sides of the match; never apply a narrow correction to a longer neighbouring utterance.
    mutating func carry(_ corrections: [LibraryCorrection]) -> [LibraryCorrection] {
        var applied: [LibraryCorrection] = []
        for correction in corrections {
            let groups = correction.anchors.compactMap { anchor -> [Int]? in
                let speech = anchor.speech
                let candidates = words.indices.filter { i in
                    let next = words[i].speech
                    guard speech.source == next.source else { return false }
                    let overlap = min(speech.end, next.end) - max(speech.start, next.start)
                    let width = next.end - next.start
                    return width == 0 ? speech.start - 0.02 <= next.start && next.start <= speech.end + 0.02 :
                        overlap >= width * 0.70
                }
                guard !candidates.isEmpty, candidates.allSatisfy({ i in
                    words[i].speaker == anchor.speaker ||
                    (correction.resultingSpeaker != nil && words[i].speaker == correction.resultingSpeaker)
                }) else { return nil }
                let covered = Self.coveredTime(candidates.map {
                    (max(speech.start, words[$0].speech.start), min(speech.end, words[$0].speech.end))
                })
                return covered >= (speech.end - speech.start) * 0.70 ? candidates : nil
            }
            let aligned = groups.flatMap { $0 }.sorted()
            guard !aligned.isEmpty, groups.count == correction.anchors.count, Set(aligned).count == aligned.count,
                  canCarry(correction, indices: aligned) else {
                pendingCorrections.append(PendingSpeechCorrection(id: UUID(), correction: correction))
                continue
            }
            if case .text(let expected) = correction.change {
                replaceText(expected, indices: aligned.sorted())
                applied.append(correction)
                continue
            }
            for i in aligned {
                switch correction.change {
                case .text: break
                case .speaker, .split, .merge:
                    if let speaker = correction.resultingSpeaker {
                        if speaker != "me", !speakers.contains(speaker) { speakers.append(speaker) }
                        words[i].speaker = speaker
                        words[i].candidates = []
                    }
                case .echo(let decision):
                    words[i].echo = decision
                    words[i].speaker = decision == .independent ? "me" : nil
                }
            }
            if case .merge(let from, let to) = correction.change, !words.contains(where: { $0.speaker == from }) {
                mergeSpeakers([from: to])
            }
            applied.append(correction)
        }
        return applied
    }

    private func canCarry(_ correction: LibraryCorrection, indices: [Int]) -> Bool {
        switch correction.change {
        case .text:
            func lexical(_ texts: [String]) -> [String] {
                texts.joined(separator: " ").lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            }
            return lexical(correction.anchors.map(\.speech.text)) == lexical(indices.map { words[$0].speech.text })
        case .speaker(let target), .merge(_, let target):
            return target == "me" || speakers.contains(target)
        case .split, .echo:
            return true
        }
    }

    mutating func replaceText(_ text: String, indices: [Int]) {
        guard let first = indices.first else { return }
        words[first].text = text
        if let end = indices.map({ words[$0].displayEnd ?? words[$0].speech.end }).max() {
            words[first].displayEnd = end
        }
        for i in indices.dropFirst() { words[i].text = "" }
    }
}

extension CallLibrary {
    func createCorrectionTables() throws {
        try database.execute("""
            CREATE TABLE IF NOT EXISTS transcript_revisions (
                id TEXT PRIMARY KEY NOT NULL,
                version_id TEXT NOT NULL REFERENCES call_versions(id),
                transcript BLOB NOT NULL
            ) STRICT
            """)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS call_corrections (
                sequence INTEGER PRIMARY KEY,
                version_id TEXT NOT NULL REFERENCES call_versions(id),
                payload BLOB NOT NULL
            ) STRICT
            """)
    }

    public func revise(_ change: SpeechCorrection, words ids: Set<Int>, at revision: UUID, of call: UUID) throws {
        try database.transaction {
            guard let version = try versions(of: call).first(where: \.active),
                  var transcript = try transcript(version: version.id, of: call), transcript.revision == revision else {
                throw CorrectionFailure.stale
            }
            let prior = transcript
            let indices: [Int]
            if case .merge(let from, _) = change {
                indices = transcript.words.indices.filter { transcript.words[$0].speaker == from }
            } else {
                indices = transcript.words.indices.filter { ids.contains(transcript.words[$0].id) }
                guard indices.count == ids.count else { throw CorrectionFailure.badSelection }
            }
            guard !indices.isEmpty else { throw CorrectionFailure.badSelection }
            let anchors = indices.map {
                LibraryCorrection.Anchor(speech: transcript.words[$0].speech, speaker: transcript.words[$0].speaker)
            }
            var resultingSpeaker: String?
            switch change {
            case .text(let text):
                let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let first = transcript.words[indices[0]]
                let sameSource = transcript.words.indices.filter { i in
                    i >= indices[0] && i <= indices[indices.count - 1] && transcript.words[i].speech.source == first.speech.source
                }
                guard !cleaned.isEmpty, sameSource == indices,
                      indices.allSatisfy({ transcript.words[$0].speaker == first.speaker }) else {
                    throw CorrectionFailure.badSelection
                }
                if indices.count == 1, cleaned == first.text { return }
                transcript.replaceText(cleaned, indices: indices)
            case .speaker(let target):
                guard target == "me" || transcript.speakers.contains(target) else { throw CorrectionFailure.badSelection }
                resultingSpeaker = target
                for i in indices {
                    transcript.words[i].speaker = target
                    transcript.words[i].candidates = []
                }
            case .merge(let from, let target):
                guard from != "me", from != target, transcript.speakers.contains(from),
                      target == "me" || transcript.speakers.contains(target) else { throw CorrectionFailure.badSelection }
                resultingSpeaker = target
                transcript.mergeSpeakers([from: target])
            case .split:
                let target = UUID().uuidString
                resultingSpeaker = target
                transcript.speakers.append(target)
                for i in indices {
                    transcript.words[i].speaker = target
                    transcript.words[i].candidates = []
                }
            case .echo(let decision):
                guard decision != .possible, indices.allSatisfy({ transcript.words[$0].speech.source == .mic }) else {
                    throw CorrectionFailure.badSelection
                }
                for i in indices {
                    transcript.words[i].echo = decision
                    transcript.words[i].speaker = decision == .independent ? "me" : nil
                }
            }
            guard transcript != prior else { return }
            try database.execute("INSERT INTO transcript_revisions (id, version_id, transcript) VALUES (?, ?, ?)",
                                 [.text(prior.revision.uuidString), .text(version.id.uuidString), try encoded(prior)])
            transcript.revision = UUID()
            try database.execute("UPDATE call_versions SET transcript = ? WHERE id = ?",
                                 [try encoded(transcript), .text(version.id.uuidString)])
            let correction = LibraryCorrection(change: change, anchors: anchors, resultingSpeaker: resultingSpeaker)
            try database.execute("INSERT INTO call_corrections (version_id, payload) VALUES (?, ?)",
                                 [.text(version.id.uuidString), try encoded(correction)])
            try invalidateActivation(of: call)
        }
    }

    public func corrections(for version: UUID) throws -> [LibraryCorrection] {
        try database.rows("SELECT payload FROM call_corrections WHERE version_id = ? ORDER BY sequence",
                          [.text(version.uuidString)]) { row in
            try decodeColumn(LibraryCorrection.self, row, 0)
        }
    }

    func copyCorrections(_ corrections: [LibraryCorrection], into version: UUID) throws {
        for correction in corrections {
            try database.execute("INSERT INTO call_corrections (version_id, payload) VALUES (?, ?)",
                                 [.text(version.uuidString), try encoded(correction)])
        }
    }

    public func discardPendingCorrection(_ pending: UUID, at revision: UUID, in call: UUID) throws {
        try database.transaction {
            guard let version = try versions(of: call).first(where: \.active),
                  var transcript = try transcript(version: version.id, of: call), transcript.revision == revision else {
                throw CorrectionFailure.stale
            }
            guard transcript.pendingCorrections.contains(where: { $0.id == pending }) else { return }
            try database.execute("INSERT INTO transcript_revisions (id, version_id, transcript) VALUES (?, ?, ?)",
                                 [.text(transcript.revision.uuidString), .text(version.id.uuidString), try encoded(transcript)])
            transcript.pendingCorrections.removeAll { $0.id == pending }
            transcript.revision = UUID()
            try database.execute("UPDATE call_versions SET transcript = ? WHERE id = ?",
                                 [try encoded(transcript), .text(version.id.uuidString)])
            try invalidateActivation(of: call)
        }
    }

    private enum CorrectionFailure: LocalizedError {
        case stale, badSelection

        var errorDescription: String? {
            switch self {
            case .stale: return L("Расшифровка изменилась. Откройте текущую редакцию.")
            case .badSelection: return L("Выбранные слова не подходят для этой правки.")
            }
        }
    }
}
