import AVFoundation

/// A recognisable test signal played by afplay, which is not excluded by our system-audio tap.
/// Two simultaneous tones, analysed together, distinguish the probe from arbitrary ongoing sound.
enum SetupAudioProbe {
    private static let frequencies = [900.0, 1450.0]
    private static let duration = 0.16

    static func write(to url: URL) throws {
        let rate = 48_000.0
        let frames = AVAudioFrameCount(rate * duration)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let samples = pcm.floatChannelData?[0] else { throw CocoaError(.fileWriteUnknown) }
        pcm.frameLength = frames
        for i in 0..<Int(frames) {
            let time = Double(i) / rate
            let envelope = min(1, time / 0.01, (duration - time) / 0.01)
            samples[i] = Float(0.16 * envelope * frequencies.reduce(0) { $0 + sin(2 * .pi * $1 * time) })
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: pcm)
        file.close()
    }

    static func heard(in url: URL) throws -> Bool {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        let window = Int(rate / 50)
        guard window > 0, let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                     frameCapacity: AVAudioFrameCount(window)),
              let samples = pcm.floatChannelData?[0] else { return false }
        let bases = frequencies.map { frequency in
            (0..<window).map { i in
                let phase = 2 * Double.pi * frequency * Double(i) / rate
                return (cos(phase), sin(phase))
            }
        }
        var consecutive = 0
        while file.framePosition < file.length {
            try file.read(into: pcm)
            guard pcm.frameLength == window else { break }
            let total = (0..<window).reduce(0.0) { $0 + Double(samples[$1] * samples[$1]) }
            let power = bases.map { basis in
                var x = 0.0, y = 0.0
                for i in 0..<window {
                    x += Double(samples[i]) * basis[i].0
                    y += Double(samples[i]) * basis[i].1
                }
                return 2 * (x * x + y * y) / Double(window)
            }
            // Both bands must be present and account for most of the energy for at least 60 ms.
            if total / Double(window) > 1e-8, power.allSatisfy({ $0 > 0.15 * total }),
               power.reduce(0, +) > 0.6 * total {
                consecutive += 1
                if consecutive == 3 { return true }
            } else {
                consecutive = 0
            }
        }
        return false
    }
}
