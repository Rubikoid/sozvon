import AVFoundation
import CoreMedia
import SozvonCore

/// The shared clock for samples and user marks. Wall time is only for meter freshness.
enum CaptureClock {
    static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    static func seconds(hostTime: UInt64) -> Double? {
        guard hostTime > 0 else { return nil }
        let seconds = CMClockMakeHostTimeFromSystemUnits(hostTime).seconds
        return seconds.isFinite ? seconds : nil
    }

}

/// PCM owned by Sozvon before the input tap can reuse it.
struct MicrophonePacket: @unchecked Sendable {
    let pcm: AVAudioPCMBuffer
    let pts: Double

    init?(buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        guard time.isHostTimeValid, let pts = CaptureClock.seconds(hostTime: time.hostTime),
              let pcm = copyPCM(buffer) else { return nil }
        self.pcm = pcm
        self.pts = pts
    }
}

/// Copy PCM payload (or its unconsumed tail), including interleaved and planar buffers.
func copyPCM(_ source: AVAudioPCMBuffer, dropping frames: AVAudioFrameCount = 0) -> AVAudioPCMBuffer? {
    guard frames < source.frameLength else { return nil }
    let length = source.frameLength - frames
    guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: length) else { return nil }
    copy.frameLength = length
    let bytesPerFrame = Int(source.format.streamDescription.pointee.mBytesPerFrame)
    let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: source.audioBufferList))
    let output = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
    guard bytesPerFrame > 0, input.count == output.count else { return nil }
    let offset = Int(frames) * bytesPerFrame
    let bytes = Int(length) * bytesPerFrame
    for (from, to) in zip(input, output) {
        guard let data = from.mData, let destination = to.mData,
              from.mDataByteSize >= offset + bytes, to.mDataByteSize >= bytes else { return nil }
        memcpy(destination, data.advanced(by: offset), bytes)
    }
    return copy
}

/// A Core Audio input graph with no output connection and no voice processing.
final class MicrophoneInput: CaptureDevice, @unchecked Sendable {
    struct NoInput: LocalizedError {
        var errorDescription: String? { L("Нет доступного устройства ввода.") }
    }

    private let engine = AVAudioEngine()
    private var tapped = false

    init(receiver: AudioSink.Input) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw NoInput() }
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, time in
            guard let packet = MicrophonePacket(buffer: buffer, at: time) else {
                receiver.rejectPacket()
                return
            }
            receiver.append(packet)
        }
        tapped = true
        do {
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        guard tapped else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        tapped = false
    }

    deinit { stop() }
}
