import AVFoundation
import SozvonCore
import XCTest
@testable import Sozvon

final class CaptureClockTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sozvon-clock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        UserDefaults.standard.setVolatileDomain(["logsDir": root.path], forName: UserDefaults.argumentDomain)
    }

    override func tearDownWithError() throws {
        UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        try FileManager.default.removeItem(at: root)
    }

    func testOffsetsUseSampleTimesNotDeliveryOrder() throws {
        for micFirst in [true, false] {
            for micEarlier in [true, false] {
                let dir = root.appendingPathComponent("\(micFirst)-\(micEarlier)")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                let sink = AudioSink(dir: dir)
                let mic = try packet(at: micEarlier ? 99.85 : 100.15, rate: 44_100)
                let system = try packet(at: 100, rate: 48_000)
                for (writer, packet) in micFirst ? [(sink.mic, mic), (sink.system, system)]
                                                  : [(sink.system, system), (sink.mic, mic)] {
                    sink.queue.sync { writer.append(packet.pcm, pts: packet.pts) }
                }
                let audio = sink.finish().audio
                let offset = TrackOffsets(audio)
                XCTAssertEqual(offset.mic, micEarlier ? 0 : 0.15, accuracy: 1 / 48_000)
                XCTAssertEqual(offset.system, micEarlier ? 0.15 : 0, accuracy: 1 / 48_000)
                XCTAssertEqual(CallMarks.offsets([100.96], audio: audio), [micEarlier ? 1.1 : 1])
            }
        }
    }

    func testSkippedPacketAndDuplicateKeepDurationOnHostTimeline() throws {
        let sink = AudioSink(dir: root)
        let first = try packet(at: 100, rate: 48_000)
        let afterGap = try packet(at: 100.02, rate: 48_000)
        let afterOverlap = try packet(at: 100.025, rate: 48_000)
        sink.queue.sync {
            for packet in [first, afterGap, afterGap, afterOverlap] {
                sink.mic.append(packet.pcm, pts: packet.pts)
            }
        }
        let audio = sink.finish().audio
        XCTAssertEqual(audio.micSeconds, 0.035, accuracy: 1 / 48_000)
        let file = try AVAudioFile(forReading: sink.mic.url)
        XCTAssertGreaterThan(file.length, 0)
    }

    func testEarlierPacketFromReplacementKeepsItsUnwrittenTail() throws {
        let sink = AudioSink(dir: root)
        let previous = AudioSink.Input(sink: sink, source: .mic)
        sink.use(previous)
        previous.append(try packet(at: 100, rate: 48_000))
        let replacement = AudioSink.Input(sink: sink, source: .mic)
        sink.use(replacement)
        previous.append(try packet(at: 101, rate: 48_000))
        replacement.append(try packet(at: 99.995, rate: 48_000, seconds: 0.03))
        let audio = sink.finish().audio
        XCTAssertEqual(audio.micStart, 100)
        XCTAssertEqual(audio.micSeconds, 0.025, accuracy: 1 / 48_000)
    }

    func testInvalidTimestampAndCopyOfMultichannelInput() throws {
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 3))
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: layout)
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        pcm.frameLength = 480
        let samples = try XCTUnwrap(pcm.floatChannelData)
        samples[0].update(repeating: 0.25, count: 480)
        samples[1].update(repeating: 0.00, count: 480)
        samples[2].update(repeating: 0.75, count: 480)
        XCTAssertNil(MicrophonePacket(buffer: pcm, at: AVAudioTime(sampleTime: 1, atRate: 48_000)))
        XCTAssertNil(MicrophonePacket(buffer: pcm, at: AVAudioTime(hostTime: 0)))
        let copy = try XCTUnwrap(MicrophonePacket(buffer: pcm, at: AVAudioTime(hostTime: 1_000_000)))
        samples[0].update(repeating: 0, count: 480)

        let sink = AudioSink(dir: root)
        sink.queue.sync {
            sink.mic.append(copy.pcm, pts: .nan)
            XCTAssertTrue(sink.mic.meter.rejected)
            sink.mic.append(copy.pcm, pts: copy.pts)
        }
        let audio = sink.finish().audio
        XCTAssertEqual(audio.micStart, copy.pts)
        XCTAssertEqual(sink.mic.meter.level, Levels.meter(0.25), accuracy: 0.001)
        XCTAssertEqual(try AVAudioFile(forReading: sink.mic.url).fileFormat.channelCount, 1)
    }

    func testTapCopiesOnlyItsBuffersFromFullDuplexDevice() throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                                channels: 2, interleaved: true))
        let asbd = format.streamDescription.pointee
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        let headset = UnsafeMutablePointer<Float>.allocate(capacity: 2)
        let tap = UnsafeMutablePointer<Float>.allocate(capacity: 4)
        defer { headset.deallocate(); tap.deallocate() }
        headset.initialize(repeating: 0.75, count: 2)
        tap.initialize(repeating: 0.25, count: 4)
        tap[1] = -0.3
        list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 8, mData: headset)
        list[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 16, mData: tap)
        var timestamp = AudioTimeStamp()
        timestamp.mHostTime = AVAudioTime.hostTime(forSeconds: 100)
        timestamp.mFlags = .hostTimeValid
        let packet = try XCTUnwrap(SystemTap.sampleBuffer(list.unsafePointer, tapBuffers: 1, time: timestamp,
                                                         asbd: asbd, format: format.formatDescription))
        XCTAssertNil(packet.sampleTime)
        let buffer = packet.buffer
        tap.update(repeating: 0, count: 4)
        headset.update(repeating: 0, count: 2)
        XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(buffer).seconds, 100, accuracy: 1 / 48_000)
        XCTAssertEqual(CMSampleBufferGetNumSamples(buffer), 2)
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2))
        pcm.frameLength = 2
        XCTAssertEqual(CMSampleBufferCopyPCMDataIntoAudioBufferList(buffer, at: 0, frameCount: 2,
                                                                  into: pcm.mutableAudioBufferList), noErr)
        let samples = try XCTUnwrap(pcm.floatChannelData?[0])
        XCTAssertEqual(samples[0], 0.25)
        XCTAssertEqual(samples[1], -0.3)
        timestamp.mFlags = []
        XCTAssertNil(SystemTap.sampleBuffer(list.unsafePointer, tapBuffers: 1, time: timestamp,
                                             asbd: asbd, format: format.formatDescription))
    }

    func testTapKeepsPitchAndDurationWhenClockDisagreesWithStream() throws {
        let sink = AudioSink(dir: root)
        let input = AudioSink.Input(sink: sink, source: .system)
        sink.use(input)
        // Same device and advertised format throughout, including the 480 frames / 20 ms case.
        let rates: [Double] = [24_000, 48_000, 16_000, 44_100, 96_000, 8_000, 32_000, 192_000]
        for (index, rate) in rates.enumerated() {
            try sendTone(input, at: 100 + Double(index) * 0.4, rate: rate, packets: 20)
        }
        let result = sink.finish()
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertEqual(result.audio.systemStart, 100)
        XCTAssertEqual(result.audio.systemSeconds, Double(rates.count) * 0.4, accuracy: 1 / 48_000)
        let file = try AVAudioFile(forReading: sink.system.url)
        for (index, rate) in rates.enumerated() {
            let samples = try read(file, at: Double(index) * 0.4 + 0.08, seconds: 0.24)
            XCTAssertGreaterThan(toneFraction(samples, rate: file.processingFormat.sampleRate), 0.95,
                                 "Wrong pitch or holes for \(rate) Hz input")
        }
    }

    func testTapPreservesDroppedPacketsAndFlushesBeforeReplacement() throws {
        let sink = AudioSink(dir: root)
        let input = AudioSink.Input(sink: sink, source: .system)
        sink.use(input)
        try sendTone(input, at: 100, rate: 48_000, packets: 10)
        try sendTone(input, at: 100.22, rate: 48_000, packets: 10)
        let replacement = AudioSink.Input(sink: sink, source: .system)
        sink.use(replacement)
        try sendTone(replacement, at: 100.42, rate: 24_000, packets: 10)
        let result = sink.finish()
        XCTAssertEqual(result.audio.systemSeconds, 0.62, accuracy: 1 / 48_000)
        let file = try AVAudioFile(forReading: sink.system.url)
        let gap = try read(file, at: 0.205, seconds: 0.01)
        XCTAssertLessThan(try XCTUnwrap(gap.map { abs($0) }.max()), 0.01)
        let transition = try read(file, at: 0.38, seconds: 0.12)
        XCTAssertGreaterThan(toneFraction(transition, rate: file.processingFormat.sampleRate), 0.95)
    }

    func testFrameCounterDistinguishesRepeatedDropsFromSlowerClock() throws {
        let sink = AudioSink(dir: root)
        let input = AudioSink.Input(sink: sink, source: .system)
        sink.use(input)
        // Every second packet is missing: delivery cadence alone looks exactly like a 24 kHz switch.
        for i in 0..<8 {
            try sendTone(input, at: 100 + Double(i) * 0.04, rate: 48_000, packets: 1, counter: Double(i * 1920))
        }
        let result = sink.finish()
        XCTAssertEqual(result.audio.systemSeconds, 0.30, accuracy: 1 / 48_000)
        let file = try AVAudioFile(forReading: sink.system.url)
        let gap = try read(file, at: 0.105, seconds: 0.01)
        XCTAssertLessThan(try XCTUnwrap(gap.map { abs($0) }.max()), 0.01)
        let signal = try read(file, at: 0.125, seconds: 0.01)
        XCTAssertGreaterThan(toneFraction(signal, rate: file.processingFormat.sampleRate), 0.95)
    }

    // 1 kHz, 20 ms per packet. Reuse the interleaved tap buffer as the HAL would.
    private func sendTone(_ input: AudioSink.Input, at start: Double, rate: Double, packets: Int,
                          counter: Double? = nil) throws {
        let fmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                             channels: 2, interleaved: true))
        let frames = AVAudioFrameCount(rate / 50)
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames))
        pcm.frameLength = frames
        let data = try XCTUnwrap(pcm.floatChannelData?[0])
        for i in 0..<Int(frames) {
            data[2 * i] = Float(0.25 * sin(2 * .pi * 1000 * Double(i) / rate))
            data[2 * i + 1] = data[2 * i]
        }
        for i in 0..<packets {
            var time = AudioTimeStamp()
            time.mFlags = .hostTimeValid
            time.mHostTime = AVAudioTime.hostTime(forSeconds: start + Double(i) / 50)
            if let counter {
                time.mFlags.insert(.sampleTimeValid)
                time.mSampleTime = counter + Double(i) * Double(frames)
            }
            let packet = try XCTUnwrap(SystemTap.sampleBuffer(pcm.audioBufferList, tapBuffers: 1, time: time,
                                                             asbd: fmt.streamDescription.pointee, format: fmt.formatDescription))
            input.append(packet)
        }
    }

    private func read(_ file: AVAudioFile, at start: Double, seconds: Double) throws -> [Float] {
        let rate = file.processingFormat.sampleRate
        file.framePosition = AVAudioFramePosition((start * rate).rounded())
        let frames = AVAudioFrameCount((seconds * rate).rounded())
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        try file.read(into: pcm)
        XCTAssertEqual(pcm.frameLength, frames)
        return Array(UnsafeBufferPointer(start: try XCTUnwrap(pcm.floatChannelData?[0]), count: Int(pcm.frameLength)))
    }

    private func toneFraction(_ samples: [Float], rate: Double) -> Double {
        var x = 0.0, y = 0.0, power = 0.0
        for (i, sample) in samples.enumerated() {
            let phase = 2 * .pi * 1000 * Double(i) / rate
            x += Double(sample) * cos(phase)
            y += Double(sample) * sin(phase)
            power += Double(sample * sample)
        }
        return 2 * (x * x + y * y) / (Double(samples.count) * power)
    }

    func testSetupProbeSurvivesAACAndDoesNotAcceptAnUnrelatedTone() throws {
        let probe = root.appendingPathComponent("probe.caf")
        try SetupAudioProbe.write(to: probe)
        let reader = try AVAudioFile(forReading: probe)
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: reader.processingFormat,
                                                 frameCapacity: AVAudioFrameCount(reader.length)))
        try reader.read(into: pcm)
        let sink = AudioSink(dir: root)
        sink.queue.sync {
            sink.system.append(pcm, pts: 100)
            if let samples = pcm.floatChannelData?[0] {
                for i in 0..<Int(pcm.frameLength) {
                    samples[i] = Float(0.3 * sin(2 * .pi * 900 * Double(i) / 48_000))
                }
            }
            sink.mic.append(pcm, pts: 100)
        }
        _ = sink.finish()
        XCTAssertTrue(try SetupAudioProbe.heard(in: sink.system.url))
        XCTAssertFalse(try SetupAudioProbe.heard(in: sink.mic.url))
    }

    private func packet(at pts: Double, rate: Double, seconds: Double = 0.01) throws -> MicrophonePacket {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let frames = AVAudioFrameCount(rate * seconds)
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        pcm.frameLength = frames
        pcm.floatChannelData?[0].update(repeating: 0.125, count: Int(frames))
        return try XCTUnwrap(MicrophonePacket(buffer: pcm, at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: pts))))
    }
}
