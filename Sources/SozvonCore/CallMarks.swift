// "Important" marks made during a recording (panel button, menu, global shortcut).

import Foundation

public enum CallMarks {
    /// Two presses closer than this are one mark (a double click, a held shortcut).
    public static let minGap = 5.0

    /// Capture clock times of the presses → seconds from the call start. The call starts at the earlier
    /// track (the engine's t0, `tracks.delays`); a press before any audio counts as second 0.
    public static func offsets(_ hostTimes: [Double], audio: AudioTimes) -> [Double] {
        let starts = [audio.micStart, audio.systemStart].compactMap { $0 }
        guard let t0 = starts.min() else { return [] }
        var out: [Double] = []
        for t in hostTimes.sorted() {
            let s = (max(0, t - t0) * 10).rounded() / 10
            if let last = out.last, s - last < minGap { continue }
            out.append(s)
        }
        return out
    }
}

public enum AudioRetention {
    public static let choices = [0, 7, 15, 30, 60]
    public static let minTrackBytes = 1024
}
