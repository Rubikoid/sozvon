import Foundation

public struct EchoWindow: Codable, Equatable, Sendable {
    public let start: Double
    public let end: Double
}

public struct EchoMeasure: Codable, Equatable, Sendable {
    public let start: Double
    public let end: Double
    public let coherence: Double
    public let delay: Double
}

public enum EchoDisposition: String, Codable, Sendable {
    case possible, confirmed, independent
}

public struct SpeechReview: Equatable, Identifiable, Sendable {
    public enum Reason: Equatable, Sendable {
        case speaker, overlap, unintelligible, echo
    }

    public let id: String
    public let reason: Reason
    public let source: AudioSource
    public let start: Double
    public let end: Double
    public let word: Int?
    public let candidates: [String]
}

extension LibraryTranscript {
    /// Group adjacent microphone words so partial recognition of one syllable is not treated as a full echo decision.
    public static func echoWindows(for words: [SpeechWord]) -> [EchoWindow] {
        var windows: [EchoWindow] = []
        for word in words.filter({ $0.source == .mic }).sorted(by: { $0.start < $1.start }) {
            if let last = windows.last, word.start - last.end <= 0.35, word.end - last.start <= 3 {
                windows[windows.count - 1] = EchoWindow(start: last.start, end: max(last.end, word.end))
            } else {
                windows.append(EchoWindow(start: word.start, end: word.end))
            }
        }
        return windows
    }

    public mutating func applyEcho(_ evidence: [EchoMeasure]) {
        for index in words.indices where words[index].speech.source == .mic {
            let word = words[index].speech
            if let match = evidence.first(where: { $0.start <= word.start && word.end <= $0.end }) {
                if match.coherence >= 0.85 && match.delay > 0 {
                    words[index].echo = .confirmed
                    words[index].speaker = nil
                } else if match.coherence >= 0.45 {
                    words[index].echo = .possible
                    words[index].speaker = nil
                }
            } else if intervals.contains(where: { $0.end + 0.6 > word.start && $0.start < word.end }) {
                words[index].echo = .possible
                words[index].speaker = nil
            }
        }
    }

    public var review: [SpeechReview] {
        var items = words.compactMap { word -> SpeechReview? in
            let reason: SpeechReview.Reason
            if word.echo == .possible {
                reason = .echo
            } else if word.echo == nil && word.speaker == nil && !partial {
                reason = .speaker
            } else {
                return nil
            }
            return SpeechReview(id: "word-\(word.id)", reason: reason, source: word.speech.source,
                                start: word.speech.start, end: word.speech.end, word: word.id, candidates: word.candidates)
        }
        for interval in intervals where interval.end - interval.start >= 0.25 {
            let competing = intervals.filter {
                $0.label != interval.label && $0.start < interval.end && $0.end > interval.start
            }
            if !words.contains(where: { $0.speech.source == interval.source && $0.speech.start < interval.end
                                        && $0.speech.end > interval.start && $0.speaker == interval.label }) {
                let reason: SpeechReview.Reason = competing.isEmpty ? .unintelligible : .overlap
                items.append(SpeechReview(id: "\(interval.label)-\(interval.start)", reason: reason, source: interval.source,
                                          start: interval.start, end: interval.end, word: nil,
                                          candidates: Array(Set(competing.map(\.label) + [interval.label])).sorted()))
            }
        }
        return items.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
    }

    public func excerpt(for speaker: String, outside review: SpeechReview) -> ClosedRange<Double>? {
        let clean = intervals.filter { interval in
            interval.label == speaker && (interval.end <= review.start || review.end <= interval.start) &&
                interval.end - interval.start >= 0.4 && !intervals.contains {
                    $0.label != speaker && $0.start < interval.end && interval.start < $0.end
                }
        }
        guard let best = clean.max(by: { $0.end - $0.start < $1.end - $1.start }) else { return nil }
        return best.start...min(best.end, best.start + 5)
    }
}
