import Foundation

public struct TranscriptSpeaker: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case me, confirmed, automatic, numbered(Int), unresolved
    }

    public let name: String
    public let kind: Kind
    public var hasSample = false
    public var hasSuggestions = false
    public var marker: String { hasSuggestions ? "\u{202F}?" : "" }
}

/// One transcript paragraph: start (seconds from the start of the call), speaker label, text.
public struct TranscriptLine: Equatable, Hashable, Sendable {
    public var start: TimeInterval
    public var speaker: TranscriptSpeaker
    public var text: String
}

public enum Transcript {
    /// Index of the line being played at `time`: the last one that started at or before it.
    /// `starts` is in transcript order (non-decreasing). Before the first line: nil.
    public static func lineIndex(at time: TimeInterval, starts: [TimeInterval]) -> Int? {
        var lo = 0, hi = starts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if starts[mid] <= time { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? nil : lo - 1
    }
}

public struct TrackOffsets: Equatable, Sendable {
    public var mic: Double
    public var system: Double

    public init(_ a: AudioTimes) {
        let starts = [a.micStart, a.systemStart].compactMap { $0 }
        let t0 = starts.min() ?? 0
        mic = (a.micStart ?? t0) - t0
        system = (a.systemStart ?? t0) - t0
    }

    /// From call.json `audio`, otherwise meta.json (old calls), like the engine's calls.audio_meta.
    public static func times(of dir: URL) -> AudioTimes {
        if let a = CallFile.read(dir)["audio"] as? [String: Any], !a.isEmpty { return AudioTimes(a) }
        if let d = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { return AudioTimes(o) }
        return AudioTimes()
    }
}
