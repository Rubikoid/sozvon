import Foundation

extension LibraryTranscript {
    /// Called when committing a version, before applying edits. The model labels
    /// only identify rows of one diarization result, not people across results.
    mutating func stabilizeSpeakers(previous: LibraryTranscript?, sameDiarization: Bool) {
        let established: [String: String]
        if sameDiarization, let known = previous?.rawSpeakerIDs {
            established = known
        } else {
            established = Self.matchSpeakers(intervals, to: previous?.sourceIntervals ?? previous?.intervals ?? [])
        }
        let local = Dictionary(uniqueKeysWithValues: speakers.map { ($0, established[$0] ?? UUID().uuidString) })
        speakers = speakers.map { local[$0] ?? $0 }
        remapSpeech(local)
        rawSpeakerIDs = local
        sourceIntervals = intervals
    }

    private static func matchSpeakers(_ candidate: [SpeakerInterval], to previous: [SpeakerInterval]) -> [String: String] {
        let fresh = exclusiveSpeech(candidate)
        let prior = exclusiveSpeech(previous)
        var scores: [Pair: Double] = [:]
        for (new, next) in fresh {
            for (old, earlier) in prior {
                let intersection = coactivity(next, earlier)
                guard intersection >= 0.4 else { continue }
                let a = coveredTime(next.map { ($0.start, $0.end) })
                let b = coveredTime(earlier.map { ($0.start, $0.end) })
                scores[Pair(new: new, old: old)] = intersection / max(a, b)
            }
        }

        func unique(_ values: [Pair: Double]) -> Pair? {
            let sorted = values.sorted { $0.value > $1.value }
            guard let best = sorted.first, best.value >= 0.7,
                  best.value - (sorted.dropFirst().first?.value ?? 0) >= 0.2 else { return nil }
            return best.key
        }

        var matched: [String: String] = [:]
        for new in fresh.keys {
            guard let top = unique(scores.filter { $0.key.new == new }),
                  unique(scores.filter { $0.key.old == top.old }) == top else { continue }
            matched[new] = top.old
        }
        return matched
    }

    private struct Pair: Hashable {
        let new: String
        let old: String
    }

    private static func exclusiveSpeech(_ turns: [SpeakerInterval]) -> [String: [SpeakerInterval]] {
        var results: [String: [SpeakerInterval]] = [:]
        for turn in turns {
            let simultaneous = turns.filter {
                $0.source == turn.source && $0.label != turn.label && $0.start < turn.end && turn.start < $0.end
            }
            var pieces = [(turn.start, turn.end)]
            for other in simultaneous {
                pieces = pieces.flatMap { start, end in
                    guard start < other.end, other.start < end else { return [(start, end)] }
                    return [(start, min(end, other.start)), (max(start, other.end), end)].filter { $0.1 > $0.0 }
                }
            }
            results[turn.label, default: []] += pieces.map {
                SpeakerInterval(source: turn.source, start: $0.0, end: $0.1, label: turn.label)
            }
        }
        return results
    }
}
