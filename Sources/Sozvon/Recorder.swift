// Call audio writing and the Core Audio process tap for the other side of the call.

import AVFoundation
import os
import SozvonCore

/// The tap owns the copied PCM. Both clocks refer to its first frame, not callback delivery.
struct TapPacket: @unchecked Sendable {
    let buffer: CMSampleBuffer
    let format: AudioStreamBasicDescription
    let sampleTime: Double?
    var pts: Double { buffer.presentationTimeStamp.seconds }
    var frames: Double { Double(buffer.numSamples) }

    func rate(until next: TapPacket) -> Double? {
        // A jump in the device's frame counter is lost audio, not a slower clock.
        if let sampleTime, let end = next.sampleTime, abs(end - sampleTime - frames) > 0.5 { return nil }
        let rate = frames / (next.pts - pts)
        return (1_000...768_000).contains(rate) ? rate : nil
    }
}

// MARK: - Single-track writer that fills gaps with silence

/// The track is written on the capture queue (AudioSink.queue): all its state is touched only there.
/// Only a level snapshot under a lock goes out to the main thread.
final class TrackWriter: @unchecked Sendable {
    struct Meter: Sendable {
        /// Latest signal level on the meter scale (Levels.meter).
        var level: Float = 0
        var lastBufferAt: Date?
        /// The latest packet was digital silence (Levels.isDigitalSilence): a dead device, not a quiet room.
        var zero = false
        /// The tap has had real signal in this session, even if its current packets are quiet.
        var hasSignal = false
        /// For the panel's waveform only (Levels.display).
        var display: Float = 0
        /// No usable packet reached the writer (for example missing host time).
        var rejected = false
        var writeFailure: String?
    }

    let url: URL
    private let source: AudioSource
    private var tapRate: Double?
    private var pendingTap: [TapPacket] = []
    private var file: AVAudioFile?
    private var format: AVAudioFormat?
    private struct Conversion {
        let converter: AVAudioConverter
        let start: Double
        var inputFrames: AVAudioFramePosition = 0
        var outputFrames: AVAudioFramePosition = 0
    }
    private var conversion: Conversion?
    private(set) var firstPTS: Double?
    private var lastPTS: Double?
    private var framesWritten: AVAudioFramePosition = 0
    private var loggedFormat: (Double, UInt32, UInt32, UInt32)?
    /// Don't write: the track file already existed on disk, it couldn't be opened (logged once), or the
    /// writer discards its audio (`discard`).
    private var refused = false
    /// This writer created the track file (so `AudioSink.discard()` may remove it).
    private var created = false
    private let meterLock = OSAllocatedUnfairLock(initialState: Meter())

    /// `discard`: keep the meter, write nothing (the permission check's short tap).
    init(dir: URL, source: AudioSource, discard: Bool = false) {
        self.source = source
        url = dir.appendingPathComponent(source.fileName)
        refused = discard
    }

    /// Level and time of the last packet: readable from any thread.
    var meter: Meter { meterLock.withLock { $0 } }

    var seconds: Double {
        guard let format else { return 0 }
        return Double(framesWritten) / format.sampleRate
    }

    func rejectPacket() {
        let first = meterLock.withLock { meter -> Bool in
            guard !meter.rejected else { return false }
            meter.rejected = true
            return true
        }
        if first { RecorderLog.write("\(url.lastPathComponent): invalid audio packet or host time") }
    }

    func append(_ packet: TapPacket) {
        guard packet.buffer.isValid, packet.pts.isFinite, packet.pts > 0 else { rejectPacket(); return }
        if let last = pendingTap.last, packet.pts <= last.pts { return }
        if tapRate == nil { tapRate = packet.format.mSampleRate }
        pendingTap.append(packet)

        // A device can switch profiles without changing its UID or updating the tap's ASBD.
        // Use one packet of lookahead normally. Only reinterpret PCM after three consecutive
        // intervals agree; a single late/missing packet must still go through GapFiller.
        while pendingTap.count > 1, let rate = tapRate {
            if let measured = pendingTap[0].rate(until: pendingTap[1]), abs(measured - rate) > rate * 0.01 {
                guard pendingTap.count >= 4 else { return }
                if let corrected = confirmedTapRate(measured) {
                    RecorderLog.write("system audio: clock \(corrected) Hz instead of \(rate) Hz")
                    tapRate = corrected
                }
            }
            writeTap(pendingTap.removeFirst())
        }
    }

    private func confirmedTapRate(_ measured: Double) -> Double? {
        guard let second = pendingTap[1].rate(until: pendingTap[2]),
              let third = pendingTap[2].rate(until: pendingTap[3]),
              abs(second - measured) < measured * 0.005, abs(third - measured) < measured * 0.005 else { return nil }
        let frames = pendingTap[0].frames + pendingTap[1].frames + pendingTap[2].frames
        return (frames / (pendingTap[3].pts - pendingTap[0].pts)).rounded()
    }

    private func flushTap() {
        for packet in pendingTap { writeTap(packet) }
        pendingTap.removeAll()
        tapRate = nil
    }

    private func writeTap(_ packet: TapPacket) {
        let sb = packet.buffer
        var asbd = packet.format
        asbd.mSampleRate = tapRate ?? asbd.mSampleRate
        // Linear PCM only, otherwise AVAudioPCMBuffer crashes (SIGSEGV).
        guard asbd.mFormatID == kAudioFormatLinearPCM, asbd.mSampleRate > 0, asbd.mChannelsPerFrame > 0,
              let rawFmt = TrackWriter.format(for: asbd) else { rejectPacket(); return }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sb))
        guard frames > 0, let rawBuf = AVAudioPCMBuffer(pcmFormat: rawFmt, frameCapacity: frames) else { rejectPacket(); return }
        rawBuf.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sb, at: 0, frameCount: Int32(frames), into: rawBuf.mutableAudioBufferList) == noErr else { rejectPacket(); return }
        append(rawBuf, pts: packet.pts)
    }

    func append(_ rawBuf: AVAudioPCMBuffer, pts: Double) {
        guard pts.isFinite, pts > 0 else { rejectPacket(); return }
        if let lastPTS, pts <= lastPTS { return }
        lastPTS = pts
        let rawFmt = rawBuf.format
        logFormatOnce(rawFmt.streamDescription.pointee)
        // A microphone array (the MacBook Pro mic gives 3 channels on macOS 26): AAC can't take a discrete
        // 3-channel layout, so the track would stay empty. Keep the first capsule, mono.
        let inBuf: AVAudioPCMBuffer
        if rawFmt.channelCount > 2 {
            guard let mono = Self.firstChannel(rawBuf) else { rejectPacket(); return }
            inBuf = mono
        } else {
            inBuf = rawBuf
        }
        let inFmt = inBuf.format
        let raw = Self.rawRMS(inBuf)
        meterLock.withLock {
            let zero = Levels.isDigitalSilence(raw)
            $0 = Meter(level: Levels.meter(raw), lastBufferAt: Date(), zero: zero, hasSignal: $0.hasSignal || !zero,
                       display: Levels.display(raw), writeFailure: $0.writeFailure)
        }
        logLevel(raw)

        guard !refused else { return }
        if file == nil {
            // A new recording always gets its own empty folder: never overwrite someone else's track.
            if FileManager.default.fileExists(atPath: url.path) {
                failWriting(L("Файл уже существует."))
                return
            }
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                // Keep system AAC independent of the initial route (including high-rate USB devices).
                AVSampleRateKey: source == .system ? 48_000 : inFmt.sampleRate,
                AVNumberOfChannelsKey: inFmt.channelCount,
                AVEncoderBitRateKey: 64000 * Int(inFmt.channelCount),
            ]
            do {
                let f = try AVAudioFile(forWriting: url, settings: settings,
                                        commonFormat: inFmt.commonFormat, interleaved: inFmt.isInterleaved)
                file = f
                created = true
                format = f.processingFormat
            } catch {
                // Not again on every packet: the track stays empty for this recording.
                failWriting(error.localizedDescription)
                return
            }
        }
        guard let format else { return }

        // A streaming converter can hold part of its input. Drain that tail before a host-time gap
        // or a format change; it still belongs to its old time, not the next buffer's timestamp.
        if let conversion {
            let expected = conversion.start + Double(conversion.inputFrames) / inFmt.sampleRate
            if !conversion.converter.inputFormat.isEqual(inFmt) || abs(pts - expected) > 1 / inFmt.sampleRate {
                flushConversion()
            }
        }
        guard !refused else { return }
        if inFmt.isEqual(format) {
            write(inBuf, pts: pts)
        } else {
            if conversion == nil {
                guard let converter = AVAudioConverter(from: inFmt, to: format) else {
                    failWriting(L("Не удалось преобразовать формат аудио."))
                    return
                }
                // Normal priming compensates the filter delay at a rate change or restart.
                converter.primeMethod = .normal
                conversion = Conversion(converter: converter, start: pts)
            }
            convert(inBuf)
        }
    }

    @discardableResult
    private func convert(_ buffer: AVAudioPCMBuffer?) -> Bool {
        guard !refused, var conversion, let format else { return false }
        let count = buffer?.frameLength ?? 0
        let expected = Double(count) * format.sampleRate / conversion.converter.inputFormat.sampleRate
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(expected) + 4096) else {
            failWriting(L("Не удалось выделить буфер аудио."))
            return false
        }
        let input = buffer.map(OneShotInput.init)
        var error: NSError?
        let status = conversion.converter.convert(to: out, error: &error) { _, status in
            guard let pcm = input?.take() else {
                status.pointee = input == nil ? .endOfStream : .noDataNow
                return nil
            }
            status.pointee = .haveData
            return pcm
        }
        if error != nil || status == .error {
            failWriting(error?.localizedDescription ?? L("Не удалось преобразовать формат аудио."))
            return false
        }
        conversion.inputFrames += Int64(count)
        // Some converters return a padded filter tail on EOF. Do not extend the track beyond the
        // actual duration of this run on the file's sample grid.
        let total = Int64((Double(conversion.inputFrames) * format.sampleRate /
                           conversion.converter.inputFormat.sampleRate).rounded())
        out.frameLength = AVAudioFrameCount(min(Int64(out.frameLength), max(0, total - conversion.outputFrames)))
        if out.frameLength > 0 {
            let pts = conversion.start + Double(conversion.outputFrames) / format.sampleRate
            write(out, pts: pts)
        }
        conversion.outputFrames += Int64(out.frameLength)
        self.conversion = conversion
        return status == .haveData && out.frameLength > 0
    }

    private func flushConversion() {
        while convert(nil) {}
        conversion = nil
    }

    private func write(_ buffer: AVAudioPCMBuffer, pts: Double) {
        guard let file, let format else { return }
        guard let gap = GapFiller.framesToPacket(firstPTS: firstPTS ?? pts, framesWritten: framesWritten,
                                                sampleRate: format.sampleRate, pts: pts) else { rejectPacket(); return }
        // A restart may overlap a packet or leave a gap. Keep only the unwritten frames and preserve
        // missing time (even a single dropped packet) on the shared timeline.
        var buf = buffer
        if gap < 0 {
            guard gap > -Int64(buf.frameLength), let tail = copyPCM(buf, dropping: AVAudioFrameCount(-gap)) else { return }
            buf = tail
        }
        do {
            for n in GapFiller.chunks(gap, maxChunk: Int64(format.sampleRate)) {
                guard let sil = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else {
                    failWriting(L("Не удалось выделить буфер аудио."))
                    return
                }
                sil.frameLength = AVAudioFrameCount(n)
                for ab in UnsafeMutableAudioBufferListPointer(sil.mutableAudioBufferList) {
                    if let p = ab.mData { memset(p, 0, Int(ab.mDataByteSize)) }
                }
                try file.write(from: sil)
                framesWritten += AVAudioFramePosition(n)
            }
            try file.write(from: buf)
            framesWritten += AVAudioFramePosition(buf.frameLength)
            if firstPTS == nil { firstPTS = pts }
        } catch {
            failWriting(error.localizedDescription)
        }
    }

    private func failWriting(_ reason: String) {
        refused = true
        meterLock.withLock { $0.writeFailure = reason }
        RecorderLog.write("\(url.lastPathComponent): \(reason), not writing this track")
    }

    func changedInput() {
        flushTap()
        flushConversion()
        lastPTS = nil
        meterLock.withLock { $0.lastBufferAt = nil }
    }

    /// Input format. AVAudioFormat(cmAudioFormatDescription:) returns nil on some microphones (headsets in
    /// call mode, multichannel devices without a layout) and crashes the app, so we build the format
    /// from the ASBD ourselves, with an explicit layout for more than 2 channels.
    static func format(for asbd: AudioStreamBasicDescription) -> AVAudioFormat? {
        var d = asbd
        if d.mChannelsPerFrame <= 2, let f = AVAudioFormat(streamDescription: &d) { return f }
        let tag = kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(d.mChannelsPerFrame)
        guard let layout = AVAudioChannelLayout(layoutTag: tag) else { return nil }
        return AVAudioFormat(streamDescription: &d, channelLayout: layout)
    }

    private var levelSum: Double = 0
    private var levelCount = 0
    private var levelSince = Date()

    /// Every 30 s, the track's average level in dB, to check later what the meter saw.
    private func logLevel(_ raw: Float) {
        levelSum += Double(raw * raw)
        levelCount += 1
        guard Date().timeIntervalSince(levelSince) >= 30 else { return }
        let db = 10 * log10(max(levelSum / Double(max(levelCount, 1)), 1e-12))
        RecorderLog.write("\(url.lastPathComponent): level \(Int(db.rounded())) dB over \(levelCount) packets")
        levelSum = 0
        levelCount = 0
        levelSince = Date()
    }

    /// Log the track format (on the first packet and on change) to help debug microphone issues.
    private func logFormatOnce(_ a: AudioStreamBasicDescription) {
        let key = (a.mSampleRate, a.mFormatID, a.mChannelsPerFrame, a.mFormatFlags)
        if let l = loggedFormat, l == key { return }
        loggedFormat = key
        let id = String(bytes: withUnsafeBytes(of: a.mFormatID.bigEndian) { Array($0) }, encoding: .ascii) ?? "\(a.mFormatID)"
        RecorderLog.write("\(url.lastPathComponent): \(id) \(a.mSampleRate) Hz, \(a.mChannelsPerFrame) ch, "
            + "\(a.mBitsPerChannel) bit, flags \(a.mFormatFlags), bytes/frame \(a.mBytesPerFrame)")
    }

    /// The first channel of a multichannel buffer as Float32 mono (interleaved or not, Float32, Int16 or Int32).
    static func firstChannel(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let n = Int(b.frameLength), ch = Int(b.format.channelCount), step = b.format.isInterleaved ? ch : 1
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: b.format.sampleRate, channels: 1,
                                      interleaved: false),
              let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: b.frameLength),
              let o = out.floatChannelData?[0] else { return nil }
        out.frameLength = b.frameLength
        if let f = b.floatChannelData?[0] {
            for i in 0..<n { o[i] = f[i * step] }
        } else if let q = b.int16ChannelData?[0] {
            for i in 0..<n { o[i] = Float(q[i * step]) / 32768 }
        } else if let q = b.int32ChannelData?[0] {
            for i in 0..<n { o[i] = Float(q[i * step]) / 2147483648 }
        } else {
            return nil
        }
        return out
    }

    /// Plain RMS of the first channel, 0...1 (an Int32 track would otherwise read as digital silence).
    static func rawRMS(_ buf: AVAudioPCMBuffer) -> Float {
        let n = Int(buf.frameLength)
        let stride = buf.format.isInterleaved ? Int(buf.format.channelCount) : 1
        guard n > 0 else { return 0 }
        var sum: Float = 0
        if let f = buf.floatChannelData?[0] {
            for i in 0..<n { let v = f[i * stride]; sum += v * v }
        } else if let s16 = buf.int16ChannelData?[0] {
            for i in 0..<n { let v = Float(s16[i * stride]) / 32768; sum += v * v }
        } else if let s32 = buf.int32ChannelData?[0] {
            for i in 0..<n { let v = Float(s32[i * stride]) / 2147483648; sum += v * v }
        } else {
            return 0
        }
        return sqrt(sum / Float(n))
    }

    func close() {
        flushTap()
        flushConversion()
        refused = true
        file?.close()
        file = nil
    }

    /// Close and remove the file this writer created, and write nothing more (a start that failed).
    func remove() {
        refused = true
        close()
        if created {
            do { try FileManager.default.removeItem(at: url) }
            catch { RecorderLog.write("remove \(url.lastPathComponent): \(error.localizedDescription)") }
        }
        created = false
    }
}

/// A single input buffer for AVAudioConverter, handed out once. The converter calls the block
/// synchronously inside convert, on the same queue, so no lock is needed.
final class OneShotInput: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    init(_ b: AVAudioPCMBuffer) { buffer = b }
    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}

// MARK: - Capture packet sink

/// Receives packets on its own queue. Only the active input for each source can write.
final class AudioSink: @unchecked Sendable {
    let queue = DispatchQueue(label: "sozvon.audio")
    let system: TrackWriter
    let mic: TrackWriter

    /// `discard`: levels only, no files (the system audio permission check).
    init(dir: URL, discard: Bool = false) {
        system = TrackWriter(dir: dir, source: .system, discard: discard)
        mic = TrackWriter(dir: dir, source: .mic, discard: discard)
    }

    /// A sink that writes nothing anywhere.
    static func discarding() -> AudioSink {
        AudioSink(dir: FileManager.default.temporaryDirectory, discard: true)
    }

    struct Input: Sendable {
        let sink: AudioSink
        let source: AudioSource
        let id = UUID()

        private func enqueue(_ write: @escaping @Sendable (TrackWriter) -> Void) {
            sink.queue.async {
                guard sink.inputs[source] == id else { return }
                write(source == .mic ? sink.mic : sink.system)
            }
        }

        func append(_ packet: MicrophonePacket) { enqueue { $0.append(packet.pcm, pts: packet.pts) } }
        func append(_ packet: TapPacket) { enqueue { $0.append(packet) } }
        func rejectPacket() { enqueue { $0.rejectPacket() } }
    }

    private var inputs: [AudioSource: UUID] = [:]

    func use(_ input: Input) {
        queue.sync {
            inputs[input.source] = input.id
            (input.source == .mic ? mic : system).changedInput()
        }
    }

    func suspend(_ source: AudioSource) {
        queue.sync { _ = inputs.removeValue(forKey: source) }
    }

    struct Result {
        var audio = AudioTimes()
        var failures: [String] = []
        var unwritten: Set<AudioSource> = []
        var incomplete = false

        func failureDetails(excluding alreadyReported: Set<AudioSource>) -> [String] {
            failures + AudioSource.allCases.filter { unwritten.contains($0) && !alreadyReported.contains($0) }.map {
                "\($0.title): \(L("Дорожка не записана."))"
            }
        }
    }

    /// Close files and reject packets that arrive after stop.
    func finish() -> Result {
        queue.sync {
            inputs.removeAll()
            system.close()
            mic.close()
            let audio = AudioTimes(micStart: mic.firstPTS, systemStart: system.firstPTS,
                                   micSeconds: mic.seconds, systemSeconds: system.seconds)
            let failures = [mic, system].compactMap { writer in
                writer.meter.writeFailure.map { "\(writer.url.lastPathComponent): \($0)" }
            }
            let unwritten = Set(AudioSource.allCases.filter { source in
                let writer = source == .mic ? mic : system
                return writer.firstPTS == nil && writer.meter.writeFailure == nil
            })
            return Result(audio: audio, failures: failures, unwritten: unwritten,
                          incomplete: !failures.isEmpty || !unwritten.isEmpty)
        }
    }

    /// Close and remove the track files written so far (after capture stops): a start that failed leaves
    /// a folder that can be removed. Packets already queued run first (a serial queue).
    func discard() {
        queue.sync {
            inputs.removeAll()
            system.remove()
            mic.remove()
        }
    }
}

// MARK: - recorder.log

/// Capture events and levels in Logs/recorder.log, to check later what a recording went through.
/// Called from the capture queue and the main actor: AppLog keeps the lines whole and in order.
enum RecorderLog {
    static func write(_ message: String) {
        AppLog.append("\(Date()) \(message)\n", to: Paths.logs.appendingPathComponent("recorder.log"))
    }
}

// MARK: - System audio through a Core Audio process tap

/// Everything the Mac plays, through a Core Audio process tap (macOS 14.2+), minus Sozvon's own sounds.
/// Unlike ScreenCaptureKit it also hears audio played by system daemons: a FaceTime call is played by
/// avconferenced, which ScreenCaptureKit leaves out. Its host-time stamps use the same clock as the mic.
final class SystemTap: CaptureDevice, @unchecked Sendable {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var started = false

    struct Failure: LocalizedError {
        let step: String
        let status: OSStatus
        var errorDescription: String? { "\(step) (OSStatus \(status))" }
    }

    init(input receiver: AudioSink.Input) throws {
        let me = try Self.processObject(pid: getpid())
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [me])
        desc.uuid = UUID()
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        try Self.check(AudioHardwareCreateProcessTap(desc, &tapID), "tap")
        do {
            // The aggregate device runs on the clock of the current output device.
            let (outputDevice, output) = try Self.defaultOutput()
            let aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Sozvon system audio",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: output,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output]],
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                                   kAudioSubTapUIDKey: desc.uuid.uuidString]],
            ]
            try Self.check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "aggregate")
            // The tap's stream comes last in the aggregate's input, after the output device's own inputs
            // (a USB headset or AirPods in a call have a microphone on the same device), and in the
            // aggregate's clock domain. Its virtual format describes the layout, not necessarily
            // the rate at which the aggregate delivers those frames.
            let actual = try Self.inputStreams(aggregateID)
            let physical = try Self.inputStreams(outputDevice)
            guard actual.count > physical.count, let last = actual.last else {
                throw Failure(step: "find the tap's input stream", status: -1)
            }
            var asbd = AudioStreamBasicDescription()
            var streamSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            var addr = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyVirtualFormat,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
            try Self.check(AudioObjectGetPropertyData(last, &addr, 0, nil, &streamSize, &asbd), "tap stream format")
            let streamRate = asbd.mSampleRate
            addr.mSelector = kAudioDevicePropertyNominalSampleRate
            var rate: Float64 = 0
            var size = UInt32(MemoryLayout<Float64>.size)
            let status = AudioObjectGetPropertyData(aggregateID, &addr, 0, nil, &size, &rate)
            if status == noErr, rate.isFinite, rate > 0 {
                asbd.mSampleRate = rate
            } else {
                RecorderLog.write("system audio: no aggregate rate (OSStatus \(status)), using stream clock")
            }
            guard asbd.mFormatID == kAudioFormatLinearPCM, asbd.mBytesPerFrame > 0,
                  asbd.mSampleRate.isFinite, asbd.mSampleRate > 0 else {
                throw Failure(step: "tap stream format", status: -1)
            }
            let inputs = Self.inputBufferChannels(aggregateID)
            let tapBuffers = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 ? Int(asbd.mChannelsPerFrame) : 1
            RecorderLog.write("system audio: process tap on \(output), \(asbd.mSampleRate) Hz \(asbd.mChannelsPerFrame) ch, "
                              + "stream \(streamRate) Hz, input buffers \(inputs) (the tap is the last \(tapBuffers))")
            var format: CMAudioFormatDescription?
            try Self.check(CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
                                                          magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                                          formatDescriptionOut: &format), "description")
            guard let format else { throw Failure(step: "description", status: -1) }
            let streamFormat = asbd
            try Self.check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { _, input, inputTime, _, _ in
                guard let packet = Self.sampleBuffer(input, tapBuffers: tapBuffers, time: inputTime.pointee,
                                                     asbd: streamFormat, format: format) else {
                    receiver.rejectPacket()
                    return
                }
                receiver.append(packet)
            }, "io")
            guard let procID else { throw Failure(step: "io", status: -1) }
            try Self.check(AudioDeviceStart(aggregateID, procID), "start")
            started = true
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                if started { Self.logStop(AudioDeviceStop(aggregateID, procID), "stop") }
                Self.logStop(AudioDeviceDestroyIOProcID(aggregateID, procID), "destroy IO proc")
            }
            Self.logStop(AudioHardwareDestroyAggregateDevice(aggregateID), "destroy aggregate")
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        started = false
        procID = nil
        if tapID != kAudioObjectUnknown {
            Self.logStop(AudioHardwareDestroyProcessTap(tapID), "destroy tap")
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    deinit { stop() }

    private static func logStop(_ status: OSStatus, _ step: String) {
        if status != noErr { RecorderLog.write("system audio: \(step) (OSStatus \(status))") }
    }

    private static func check(_ status: OSStatus, _ step: String) throws {
        if status != noErr { throw Failure(step: step, status: status) }
    }

    /// The Core Audio object of a process, to keep Sozvon's own chimes and player out of the tap.
    private static func processObject(pid: pid_t) throws -> AudioObjectID {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var pid = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        try check(status, "exclude Sozvon's audio")
        guard object != kAudioObjectUnknown else { throw Failure(step: "exclude Sozvon's audio", status: -1) }
        return object
    }

    /// The default output (where call audio plays), the device whose change Recorder watches.
    /// Not the "system output" of alerts, which may be another device.
    private static func defaultOutput() throws -> (AudioObjectID, String) {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device), "output")
        addr.mSelector = kAudioDevicePropertyDeviceUID
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        try check(AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &uid), "output uid")
        guard let uid else { throw Failure(step: "output uid", status: -1) }
        return (device, uid.takeRetainedValue() as String)
    }

    /// Channels of each buffer the aggregate's IO block gets as input (for recorder.log).
    private static func inputBufferChannels(_ device: AudioObjectID) -> [Int] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                              mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return [] }
        return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self)).map { Int($0.mNumberChannels) }
    }

    private static func inputStreams(_ device: AudioObjectID) throws -> [AudioStreamID] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                              mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectHasProperty(device, &addr) else { return [] }
        try check(AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size), "find input streams")
        guard size > 0 else { return [] }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
        try check(AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &streams), "read input streams")
        return Array(streams.prefix(Int(size) / MemoryLayout<AudioStreamID>.size))
    }

    /// A copy of the tap's part of the input (its last `tapBuffers` buffers) as a CMSampleBuffer stamped with
    /// the host time of its first frame.
    static func sampleBuffer(_ input: UnsafePointer<AudioBufferList>, tapBuffers: Int, time: AudioTimeStamp,
                             asbd: AudioStreamBasicDescription, format: CMAudioFormatDescription) -> TapPacket? {
        let all = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard all.count >= tapBuffers, tapBuffers > 0 else { return nil }
        let skip = all.count - tapBuffers
        let first = all[skip]
        let channels = tapBuffers == 1 ? asbd.mChannelsPerFrame : 1
        guard asbd.mBytesPerFrame > 0, first.mDataByteSize > 0, first.mDataByteSize % asbd.mBytesPerFrame == 0,
              all[skip...].allSatisfy({ $0.mNumberChannels == channels && $0.mData != nil &&
                                         $0.mDataByteSize == first.mDataByteSize }) else { return nil }
        let frames = Int(first.mDataByteSize / asbd.mBytesPerFrame)
        guard frames > 0, time.mFlags.contains(.hostTimeValid), time.mHostTime > 0 else { return nil }
        let pts = CMClockMakeHostTimeFromSystemUnits(time.mHostTime)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(asbd.mSampleRate)),
                                        presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
                                   refcon: nil, formatDescription: format, sampleCount: frames, sampleTimingEntryCount: 1,
                                   sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
                                   sampleBufferOut: &sb) == noErr, let sb
        else { return nil }
        let packet = TapPacket(buffer: sb, format: asbd,
                               sampleTime: time.mFlags.contains(.sampleTimeValid) ? time.mSampleTime : nil)
        // The whole input is the tap (the usual case): hand it over as is; otherwise a list of its buffers only.
        if skip == 0 {
            return CMSampleBufferSetDataBufferFromAudioBufferList(sb, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                                  flags: 0, bufferList: input) == noErr ? packet : nil
        }
        let tap = AudioBufferList.allocate(maximumBuffers: tapBuffers)
        defer { free(tap.unsafeMutablePointer) }
        for i in 0..<tapBuffers { tap[i] = all[skip + i] }
        return CMSampleBufferSetDataBufferFromAudioBufferList(sb, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                              flags: 0, bufferList: tap.unsafePointer) == noErr ? packet : nil
    }
}

@MainActor
final class Recorder {
    typealias Source = AudioSource
    typealias OpenDevice = @Sendable (Source, AudioSink.Input) throws -> any CaptureDevice
    typealias WatchRoute = @MainActor (Source, @escaping @MainActor @Sendable () -> Void) -> (() -> Void)?

    enum RecoveryReason { case silence, routeChange, missingPackets }

    enum Failure: LocalizedError {
        case permission(Source)
        case open(Source, Error)
        case busy

        var errorDescription: String? {
            switch self {
            case .permission(.mic):
                return L("Разреши приложению доступ к микрофону в Системных настройках → Конфиденциальность и безопасность → Микрофон.")
            case .permission(.system):
                return L("Разреши приложению «Только запись системного аудио» в Системных настройках → Конфиденциальность и безопасность.")
            case .open(let source, let error):
                let reason = error is CaptureDeviceLane.OpenTimeout ? L("macOS не ответила за 10 секунд.") : error.localizedDescription
                return source == .mic ? L("Не удалось открыть микрофон: %@", reason)
                                      : L("Не удалось открыть системный звук: %@", reason)
            case .busy:
                return L("Запись уже запускается или идёт.")
            }
        }
    }

    @MainActor private final class Run {
        let sink: AudioSink
        var devices: [Source: CaptureDeviceLane.Connection] = [:]
        var startup: Task<Void, Error>?
        var recoveries: [Source: Task<Bool, Never>] = [:]
        var routeListeners: [Source: () -> Void] = [:]
        var changedDuringRecovery: Set<Source> = []
        var routeFailures: Set<Source> = []
        var lastPermissionCheck = Date.distantPast
        var systemDenied = false
        var incomplete = false

        init(_ sink: AudioSink) { self.sink = sink }
    }

    private static let micLane = CaptureDeviceLane("sozvon.device.mic")
    private static let tapLane = CaptureDeviceLane("sozvon.device.system")
    private let openDevice: OpenDevice
    private let microphoneAccess: @MainActor () async -> Bool
    private let systemStatus: @MainActor () -> SystemAudioPermission.Status
    private let watchRoute: WatchRoute
    private var run: Run?
    private var releasing: Task<Void, Never>?
    var onSourceIssue: (Source, Error) -> Void = { _, _ in }

    init(openDevice: @escaping OpenDevice = { try Recorder.openDefault($0, $1) },
         microphoneAccess: @escaping @MainActor () async -> Bool = { await Permissions.authorizeMicrophone() },
         systemStatus: @escaping @MainActor () -> SystemAudioPermission.Status = { SystemAudioPermission.status },
         watchRoute: @escaping WatchRoute = { Recorder.observeDefaultDevice($0, changed: $1) }) {
        self.openDevice = openDevice
        self.microphoneAccess = microphoneAccess
        self.systemStatus = systemStatus
        self.watchRoute = watchRoute
    }

    nonisolated private static func openDefault(_ source: Source, _ input: AudioSink.Input) throws -> any CaptureDevice {
        switch source {
        case .mic: return try MicrophoneInput(receiver: input)
        case .system: return try SystemTap(input: input)
        }
    }

    /// The setting's permission button needs a tap, but must not open the microphone or write any audio.
    static func requestSystemAudio() async throws {
        let sink = AudioSink.discarding()
        let input = AudioSink.Input(sink: sink, source: .system)
        let device = try await tapLane.open { try SystemTap(input: input) }
        defer { device.close() }
        try await Task.sleep(for: .milliseconds(500))
    }

    private func open(_ source: Source, input: AudioSink.Input) async throws -> CaptureDeviceLane.Connection {
        let checkSystemAccess = source == .system
        let initialStatus = checkSystemAccess ? systemStatus() : .granted
        if initialStatus == .denied { throw Failure.permission(source) }
        let factory = openDevice
        let lane = source == .mic ? Self.micLane : Self.tapLane
        do {
            let device = try await lane.open { try factory(source, input) }
            // A first tap may have displayed the system-audio prompt. Check TCC again before
            // publishing a recording; it is not a denial if this system still reports unknown.
            if initialStatus == .unknown { try await Task.sleep(for: .milliseconds(500)) }
            if checkSystemAccess && systemStatus() == .denied { throw Failure.permission(.system) }
            return device
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if checkSystemAccess && systemStatus() == .denied { throw Failure.permission(.system) }
            throw Failure.open(source, error)
        }
    }

    func start(into dir: URL) async throws {
        try Task.checkCancellation()
        guard run == nil, releasing == nil else { throw Failure.busy }
        let new = Run(AudioSink(dir: dir))
        run = new
        let task = Task {
            guard systemStatus() != .denied else { throw Failure.permission(.system) }
            guard await microphoneAccess() else { throw Failure.permission(.mic) }
            for source in Source.allCases {
                try Task.checkCancellation()
                let input = AudioSink.Input(sink: new.sink, source: source)
                let device = try await open(source, input: input)
                guard run === new, !Task.isCancelled else { device.close(); throw CancellationError() }
                new.devices[source] = device
                new.sink.use(input)
            }
            guard systemStatus() != .denied else { throw Failure.permission(.system) }
        }
        new.startup = task
        do {
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard run === new, !Task.isCancelled else { throw CancellationError() }
            new.startup = nil
            for source in Source.allCases {
                new.routeListeners[source] = watchRoute(source) { [weak self, weak new] in
                    Task { @MainActor in
                        guard let self, let new, self.run === new else { return }
                        await self.recapture(source, reason: .routeChange)
                    }
                }
            }
        } catch {
            if run === new { _ = await stop() }
            RecorderLog.write("starting audio: \(error.localizedDescription)")
            throw error
        }
    }

    /// Open only the affected side; packets from the old input are rejected after the handover.
    @discardableResult
    func recapture(_ source: Source, reason: RecoveryReason = .silence) async -> Bool {
        guard let run, run.startup == nil, source != .system || !run.systemDenied else { return false }
        // Silence alone should not re-trigger a permission prompt on an as-yet unverified tap.
        if source == .system, reason == .silence, !run.sink.system.meter.hasSignal, systemStatus() == .unknown { return false }
        if run.recoveries[source] != nil {
            if reason == .routeChange { run.changedDuringRecovery.insert(source) }
            return false
        }
        let task = Task {
            defer { run.recoveries[source] = nil }
            var routeChange = reason == .routeChange
            var recovered: Bool
            repeat {
                recovered = await replaceDevice(source, in: run, routeChanged: routeChange)
                routeChange = run.changedDuringRecovery.remove(source) != nil
            } while routeChange && !Task.isCancelled && self.run === run
            return recovered
        }
        run.recoveries[source] = task
        return await task.value
    }

    func scheduleRecovery(_ source: Source, reason: RecoveryReason = .silence) {
        guard let run else { return }
        Task { @MainActor in
            guard self.run === run else { return }
            // A missing-packet episode schedules one retry. Do not lose it to a route reopen
            // already in flight, or interrupt that reopen if it succeeds.
            if reason == .missingPackets, let current = run.recoveries[source], await current.value { return }
            guard self.run === run else { return }
            await recapture(source, reason: reason)
        }
    }

    private func replaceDevice(_ source: Source, in run: Run, routeChanged: Bool) async -> Bool {
        let input = AudioSink.Input(sink: run.sink, source: source)
        do {
            let device = try await open(source, input: input)
            guard self.run === run, !Task.isCancelled else { device.close(); return false }
            run.sink.use(input)
            run.devices.updateValue(device, forKey: source)?.close()
            run.routeFailures.remove(source)
            RecorderLog.write("\(source): captured again")
            return true
        } catch {
            guard self.run === run, !Task.isCancelled else { return false }
            RecorderLog.write("capturing \(source) again: \(error.localizedDescription)")
            if case .permission(.system) = error as? Failure {
                refreshSystemPermission(force: true)
            } else if routeChanged {
                run.incomplete = true
                if run.routeFailures.insert(source).inserted { onSourceIssue(source, error) }
            }
            return false
        }
    }

    private static func observeDefaultDevice(_ source: Source, changed: @escaping @MainActor @Sendable () -> Void) -> (() -> Void)? {
        let object = AudioObjectID(kAudioObjectSystemObject)
        let property = AudioObjectPropertyAddress(
            mSelector: source == .mic ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            Task { @MainActor in changed() }
        }
        var address = property
        let status = AudioObjectAddPropertyListenerBlock(object, &address, .main, block)
        guard status == noErr else { RecorderLog.write("watching \(source) device failed: \(status)"); return nil }
        return {
            var address = property
            let removed = AudioObjectRemovePropertyListenerBlock(object, &address, .main, block)
            if removed != noErr { RecorderLog.write("removing \(source) listener failed: \(removed)") }
        }
    }

    /// TCC may decide after the first tap is running. A later explicit denial affects only this side;
    /// keep the other track and distinguish that failure from silence or an unreadable permission status.
    func refreshSystemPermission(now: Date = Date(), force: Bool = false) {
        guard let run, run.startup == nil, force || now.timeIntervalSince(run.lastPermissionCheck) >= 1 else { return }
        run.lastPermissionCheck = now
        switch systemStatus() {
        case .denied where !run.systemDenied:
            run.systemDenied = true
            run.incomplete = true
            run.sink.suspend(.system)
            run.devices.removeValue(forKey: .system)?.close()
            run.recoveries[.system]?.cancel()
            run.changedDuringRecovery.remove(.system)
            RecorderLog.write("system audio: permission denied during recording")
            onSourceIssue(.system, Failure.permission(.system))
        case .granted where run.systemDenied:
            run.systemDenied = false
            Task { @MainActor in
                _ = await run.recoveries[.system]?.value
                guard self.run === run else { return }
                await recapture(.system, reason: .routeChange)
            }
        default: break
        }
    }

    var unavailable: Set<Source> {
        guard let run else { return [] }
        return run.systemDenied ? run.routeFailures.union([.system]) : run.routeFailures
    }

    func markIncomplete() {
        run?.incomplete = true
    }

    /// Stop admitting callbacks before closing files. The native stop requests are ordered before any
    /// subsequent open on the same device lane. A start that never completed does not save a call.
    func stop() async -> AudioSink.Result {
        guard let run else {
            await releasing?.value
            return .init()
        }
        self.run = nil
        run.routeListeners.values.forEach { $0() }
        run.recoveries.values.forEach { $0.cancel() }
        var result = AudioSink.Result()
        if let startup = run.startup {
            startup.cancel()
            run.sink.discard()
        } else {
            result = run.sink.finish()
            result.incomplete = result.incomplete || run.incomplete || systemStatus() == .denied
        }
        let devices = Array(run.devices.values)
        let task = Task {
            await CaptureDeviceLane.close(devices)
            releasing = nil
        }
        releasing = task
        await task.value
        return result
    }

    var meters: (mic: TrackWriter.Meter, system: TrackWriter.Meter) {
        (run?.sink.mic.meter ?? .init(), run?.sink.system.meter ?? .init())
    }
}
