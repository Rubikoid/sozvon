import Foundation

/// Transcript layout with correspondence derived from structured words, not from their displayed spelling.
public struct LibraryTranscriptDocument: Sendable {
    public struct Word: Equatable, Sendable {
        public let id: Int
        public let range: NSRange
        public let source: AudioSource
        public let start: Double
        public let end: Double
        /// Underlying IDs also include blank tokens covered by a previous joined text repair.
        public let coveredIDs: Set<Int>
    }

    public let id = UUID()
    public let revision: UUID
    public let text: TextDoc
    public let lines: [TranscriptLine]
    public let utterances: [LibraryTranscript.Utterance]
    public let words: [[Word]]
    public let participants: [String: TranscriptSpeaker]
    public let speakers: [(id: String, name: String)]

    public init(_ transcript: LibraryTranscript, voices: TranscriptVoices, marks: [Double]) {
        revision = transcript.revision
        let utterances = transcript.utterances
        self.utterances = utterances
        let options = (["me"] + transcript.speakers).map { (id: $0, name: voices.names[$0] ?? transcript.label(forSpeaker: $0)) }
        var people: [String: TranscriptSpeaker] = [:]
        for (number, option) in options.enumerated() {
            let id = option.id
            let kind: TranscriptSpeaker.Kind
            if id == "me" { kind = .me }
            else if voices.names[id] == nil { kind = .numbered(number) }
            else { kind = voices.confirmed.contains(id) ? .confirmed : .automatic }
            people[id] = TranscriptSpeaker(name: option.name, kind: kind, hasSample: voices.saved.contains(id),
                                           hasSuggestions: voices.suggested.contains(id))
        }
        participants = people
        let byName = Dictionary(grouping: options) { $0.name.lowercased() }
        speakers = options.map { option in
            guard option.id != "me", byName[option.name.lowercased(), default: []].count > 1 else { return option }
            let label = transcript.label(forSpeaker: option.id)
            return (option.id, option.name == label ? option.name : option.name + " · " + label)
        }
        let lines = utterances.map { utterance in
            let person = utterance.speaker.flatMap { people[$0] }
                ?? TranscriptSpeaker(name: transcript.label(for: utterance), kind: .unresolved)
            return TranscriptLine(start: utterance.start, speaker: person,
                                  text: utterance.words.map(\.text).filter { !$0.isEmpty }.joined(separator: " "))
        }
        self.lines = lines
        let starts = lines.map(\.start)
        let stars = Set(marks.compactMap { Transcript.lineIndex(at: $0, starts: starts) })
        let text = TranscriptText.build(lines, starredLines: stars)
        self.text = text
        let hidden = transcript.words.filter { $0.text.isEmpty }
        words = utterances.enumerated().map { index, utterance in
            guard let paragraph = text.paragraph(forLine: index), let start = text.paragraphs[paragraph].textStart else { return [] }
            var offset = start
            return utterance.words.filter { !$0.text.isEmpty }.map { word in
                let length = word.text.utf16.count
                let range = NSRange(location: offset, length: length)
                offset += length + 1
                let end = word.displayEnd ?? word.speech.end
                var ids: Set<Int> = [word.id]
                if end > word.speech.end {
                    ids.formUnion(hidden.lazy.filter {
                        $0.speech.source == word.speech.source && $0.speaker == word.speaker &&
                        $0.speech.start >= word.speech.start && $0.speech.end <= end
                    }.map(\.id))
                }
                return Word(id: word.id, range: range, source: word.speech.source, start: word.speech.start,
                            end: end, coveredIDs: ids)
            }
        }
    }

    public func word(at character: Int) -> Word? {
        guard let line = text.paragraph(at: character) else { return nil }
        return words[line].first { NSLocationInRange(character, $0.range) }
    }

    public func ids(in selection: [NSRange]) -> Set<Int> {
        var ids: Set<Int> = []
        for row in words {
            for word in row where selection.contains(where: { NSIntersectionRange($0, word.range).length > 0 }) {
                ids.formUnion(word.coveredIDs)
            }
        }
        return ids
    }

    public func active(at position: Double, source: AudioSource? = nil) -> (line: Int?, words: [NSRange]) {
        var previous: Int?
        var speaking: Int?
        var ranges: [NSRange] = []
        for index in utterances.indices {
            let utterance = utterances[index]
            if utterance.start > position { break }
            guard source == nil || utterance.source == source else { continue }
            previous = index
            for word in words[index] where word.start <= position &&
                (position < word.end || (position == word.start && word.end == word.start)) {
                speaking = index
                ranges.append(word.range)
            }
        }
        return (speaking ?? previous, ranges)
    }

    public func target(at position: Double, source: AudioSource? = nil) -> Int? {
        let rows = utterances.indices.filter { source == nil || utterances[$0].source == source }
        return rows.first { utterances[$0].start == position }
            ?? rows.last { utterances[$0].start < position && utterances[$0].end >= position }
            ?? rows.first { utterances[$0].start > position }
    }
}
