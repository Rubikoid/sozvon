import Foundation

public struct SpeechWord: Codable, Equatable, Sendable {
    public let source: AudioSource
    public let start: Double
    public let end: Double
    public let text: String

    public init(source: AudioSource, start: Double, end: Double, text: String) {
        self.source = source
        self.start = start
        self.end = end
        self.text = text
    }
}

public struct SpeakerInterval: Codable, Equatable, Sendable {
    public let source: AudioSource
    public let start: Double
    public let end: Double
    public let label: String

    public init(source: AudioSource, start: Double, end: Double, label: String) {
        self.source = source
        self.start = start
        self.end = end
        self.label = label
    }
}

public struct SpeechTimeError: LocalizedError {
    public var errorDescription: String? { L("Модель вернула некорректные интервалы речи.") }
}

public struct SpeechResult: Codable, Equatable, Sendable {
    public var words: [SpeechWord] = []
    public var intervals: [SpeakerInterval] = []
    public var preparedSources: [AudioSource]?
    public var embeddings: [String: [Double]]?
    public var replyEmbeddings: [String: [[Double]]]?
    public var acousticWarning: String?
    public var echoEvidence: [EchoMeasure]?
    public var fingerprints: [String: LibraryVoicePrint]?

    public init(words: [SpeechWord] = [], intervals: [SpeakerInterval] = [], preparedSources: [AudioSource]? = nil) {
        self.words = words
        self.intervals = intervals
        self.preparedSources = preparedSources
    }

    /// Worker values are relative to the original track, not to a file padded with silence.
    public func aligned(offsets: [AudioSource: Double]) throws -> Self {
        func offset(_ source: AudioSource, _ start: Double, _ end: Double) throws -> Double {
            guard let delta = offsets[source], start.isFinite, end.isFinite, start >= 0, end >= start,
                  (end + delta).isFinite else { throw SpeechTimeError() }
            return delta
        }
        var result = self
        result.words = try words.map { word in
            let delta = try offset(word.source, word.start, word.end)
            guard !word.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SpeechTimeError() }
            return SpeechWord(source: word.source, start: word.start + delta, end: word.end + delta, text: word.text)
        }
        result.intervals = try intervals.map { interval in
            let delta = try offset(interval.source, interval.start, interval.end)
            guard interval.end > interval.start, !interval.label.isEmpty else { throw SpeechTimeError() }
            return SpeakerInterval(source: interval.source, start: interval.start + delta, end: interval.end + delta, label: interval.label)
        }
        return result
    }
}

public struct LibraryTranscript: Codable, Equatable, Sendable {
    public struct Word: Codable, Equatable, Identifiable, Sendable {
        public let id: Int
        public let speech: SpeechWord
        public var text: String
        /// "me" for the mic, the stable local group for system audio, nil if unresolved.
        public var speaker: String?
        public var candidates: [String]
        public var echo: EchoDisposition? = nil
        public var displayEnd: Double? = nil
    }

    public struct Utterance: Equatable, Identifiable, Sendable {
        public var id: Int { words[0].id }
        public var start: Double { words[0].speech.start }
        public var end: Double { words.map { $0.displayEnd ?? $0.speech.end }.max() ?? start }
        public var speaker: String? { words[0].speaker }
        public var candidates: [String] { words[0].candidates }
        public var source: AudioSource { words[0].speech.source }
        public var attribution: String {
            if words[0].echo == .possible { return "possible_echo" }
            return speaker == nil ? "disputed" : "speaker"
        }
        public var words: [Word]
    }

    public var words: [Word]
    public var speakers: [String]
    public var partial: Bool
    public var intervals: [SpeakerInterval]
    public var revision = UUID()
    public var pendingCorrections: [PendingSpeechCorrection] = []
    var rawSpeakerIDs: [String: String]?
    var sourceIntervals: [SpeakerInterval]?

    public init(raw: [SpeechWord], intervals: [SpeakerInterval], replacements: [LibraryReplacement], partial: Bool,
                embeddings: [String: [Double]] = [:], replies: [String: [[Double]]] = [:]) {
        self.partial = partial
        var order: [String] = []
        let turns = Self.mergedTurns(intervals, embeddings: embeddings, replies: replies)
        self.intervals = turns
        for turn in turns where !order.contains(turn.label) { order.append(turn.label) }
        speakers = order
        let sorted = raw.enumerated().sorted {
            if $0.element.start == $1.element.start { return $0.offset < $1.offset }
            return $0.element.start < $1.element.start
        }
        words = sorted.map { idx, word in
            var speaker: String?
            var candidates: [String] = []
            if word.source == .mic {
                speaker = "me"
            } else if !partial {
                let ranked = Self.candidates(word, turns: turns)
                speaker = ranked.count == 1 ? ranked[0] : nil
                candidates = ranked.count > 1 ? ranked : []
            }
            return Word(id: idx, speech: word, text: word.text, speaker: speaker, candidates: candidates)
        }
        applyVocabulary(replacements)
    }

    private static func mergedTurns(_ raw: [SpeakerInterval], embeddings: [String: [Double]],
                                    replies: [String: [[Double]]]) -> [SpeakerInterval] {
        let sorted = raw.sorted { $0.start < $1.start }
        let byLabel = Dictionary(grouping: sorted, by: \.label)
        var groups: [[String]] = []
        for turn in sorted where !groups.contains(where: { $0.contains(turn.label) }) {
            let label = turn.label
            let indistinguishable = groups.indices.filter { index in
                groups[index].allSatisfy { other in
                    guard let score = VoiceSimilarity.cosine(embeddings[label], embeddings[other]), score >= 0.85 else {
                        return false
                    }
                    return !(byLabel[label] ?? []).contains { a in
                        (byLabel[other] ?? []).contains { b in a.start < b.end && b.start < a.end }
                    }
                }
            }
            if indistinguishable.count == 1, let index = indistinguishable.first {
                groups[index].append(label)
            } else {
                groups.append([label])
            }
        }
        var merged = Dictionary(uniqueKeysWithValues: groups.flatMap { group in group.map { ($0, group[0]) } })
        let anchors = groups.compactMap { $0.first }.filter { embeddings[$0] != nil }
        var proposals: [String: String] = [:]
        for (label, vectors) in replies where vectors.count >= 2 && anchors.count >= 2 {
            let matches = vectors.compactMap { vector -> String? in
                let ranked = anchors.compactMap { anchor -> (String, Double)? in
                    VoiceSimilarity.cosine(vector, embeddings[anchor]).map { (anchor, $0) }
                }.sorted { $0.1 > $1.1 }
                guard ranked.count >= 2, ranked[0].1 >= 0.5, ranked[0].1 - ranked[1].1 >= 0.15 else { return nil }
                return ranked[0].0
            }
            if let anchor = matches.first, matches.count == vectors.count, matches.allSatisfy({ $0 == anchor }) {
                proposals[label] = anchor
            }
        }
        for (label, anchor) in proposals {
            let peers = groups.first { $0.first == anchor } ?? []
            let related = peers + proposals.keys.filter { $0 != label && proposals[$0] == anchor }
            // One pyannote frame at an adjacent cluster boundary is not evidence
            // of simultaneous voices. More than one frame anywhere in the call is.
            if !related.contains(where: { Self.coactivity(byLabel[label] ?? [], byLabel[$0] ?? []) > 0.02 }) {
                merged[label] = anchor
            }
        }
        return sorted.map { turn in
            SpeakerInterval(source: turn.source, start: turn.start, end: turn.end, label: merged[turn.label] ?? turn.label)
        }
    }

    static func coactivity(_ lhs: [SpeakerInterval], _ rhs: [SpeakerInterval]) -> Double {
        let intersections = lhs.flatMap { left in
            rhs.filter { $0.source == left.source && $0.start < left.end && left.start < $0.end }.map {
                (max(left.start, $0.start), min(left.end, $0.end))
            }
        }
        return coveredTime(intersections)
    }

    static func coveredTime(_ spans: [(Double, Double)]) -> Double {
        var end = -Double.infinity
        var total = 0.0
        for (start, stop) in spans.sorted(by: { $0.0 < $1.0 }) {
            total += max(0, stop - max(start, end))
            end = max(end, stop)
        }
        return total
    }

    private static func candidates(_ word: SpeechWord, turns: [SpeakerInterval]) -> [String] {
        let shares = turns.filter { $0.source == word.source && $0.start <= word.end && $0.end >= word.start }
        let length = word.end - word.start
        let overlap = Dictionary(grouping: shares, by: \.label).mapValues { intervals in
            length == 0 ? 1 : coveredTime(intervals.map { (max(word.start, $0.start), min(word.end, $0.end)) })
        }
        let best = overlap.values.max() ?? 0
        guard best > 0 else { return [] }
        let ranked = overlap.filter { $0.value > 0 && $0.value >= best * 0.6 }
        return ranked.keys.sorted()
    }

    public func label(for utterance: Utterance) -> String {
        if utterance.words.first?.echo == .possible { return L("Возможное эхо") }
        if let speaker = utterance.speaker {
            return label(forSpeaker: speaker)
        }
        if partial { return L("Собеседники") }
        if !utterance.candidates.isEmpty {
            return utterance.candidates.compactMap { label in
                speakers.firstIndex(of: label).map { L("Собеседник %@", $0 + 1) }
            }.joined(separator: L(" или "))
        }
        return L("Говорящий не определён")
    }

    public func label(forSpeaker speaker: String) -> String {
        if speaker == "me" { return L("Я") }
        if let index = speakers.firstIndex(of: speaker) { return L("Собеседник %@", index + 1) }
        return L("Говорящий не определён")
    }

    public var utterances: [Utterance] {
        var grouped: [Utterance] = []
        var previousBySource: [AudioSource: Int] = [:]
        for word in words where word.echo != .confirmed {
            let source = word.speech.source
            if let idx = previousBySource[source], let previous = grouped[idx].words.last,
               previous.speaker == word.speaker, previous.candidates == word.candidates, previous.echo == word.echo,
               word.speech.start - previous.speech.end <= 1.25, grouped[idx].words.count < 35 {
                grouped[idx].words.append(word)
            } else {
                previousBySource[source] = grouped.count
                grouped.append(Utterance(words: [word]))
            }
        }
        return grouped.filter { $0.words.contains { !$0.text.isEmpty } }
    }

    public func activeWords(at seconds: Double) -> Set<Int> {
        Set(words.filter { !$0.text.isEmpty && $0.speech.start <= seconds && seconds < ($0.displayEnd ?? $0.speech.end) }.map(\.id))
    }

    mutating func mergeSpeakers(_ aliases: [String: String]) {
        speakers.removeAll { aliases[$0] != nil }
        remapSpeech(aliases)
    }

    mutating func remapSpeech(_ aliases: [String: String]) {
        for i in words.indices {
            if let speaker = words[i].speaker, let replacement = aliases[speaker] {
                words[i].speaker = replacement
            }
            let candidates = Set(words[i].candidates.map { aliases[$0] ?? $0 }).sorted()
            words[i].candidates = candidates.count == 1 ? [] : candidates
            if let one = candidates.first, candidates.count == 1 {
                words[i].speaker = one
            }
        }
        intervals = intervals.map {
            SpeakerInterval(source: $0.source, start: $0.start, end: $0.end, label: aliases[$0.label] ?? $0.label)
        }
    }
}

enum VoiceSimilarity {
    static func cosine(_ lhs: [Double]?, _ rhs: [Double]?) -> Double? {
        guard let lhs, let rhs, !lhs.isEmpty, lhs.count == rhs.count else { return nil }
        let l = lhs.reduce(0) { $0 + $1 * $1 }
        let r = rhs.reduce(0) { $0 + $1 * $1 }
        guard l.isFinite, r.isFinite, l > 0, r > 0 else { return nil }
        let dot = zip(lhs, rhs).reduce(0) { $0 + $1.0 * $1.1 }
        let result = dot / (l * r).squareRoot()
        return result.isFinite ? result : nil
    }
}
