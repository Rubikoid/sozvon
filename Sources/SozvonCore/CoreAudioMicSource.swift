// Which processes use the microphone, from Core Audio (macOS 14.2+ process objects).
//
// No permission is needed: these are Core Audio HAL properties (is a device running, which client
// processes have input running, their pid and bundle id), not audio. Nothing here opens an input
// stream or reads a sample, so the microphone TCC prompt never appears and the orange mic indicator
// is not lit by Sozvon. The same properties are what mic-indicator utilities read.
//
import CoreAudio
import Darwin
import Foundation

@MainActor
public enum CoreAudioMicSource {
    public static func activeClients() -> [MicClient] {
        Self.processObjects().compactMap { obj in
            guard Self.uint32(obj, kAudioProcessPropertyIsRunningInput) == 1 else { return nil }
            let pid = Self.pid(obj)
            return MicClient(pid: pid, bundleID: Self.string(obj, kAudioProcessPropertyBundleID) ?? "",
                             processName: Self.processName(pid))
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func processObjects() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func uint32(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = address(selector)
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(obj, &address, 0, nil, &size, &v) == noErr ? v : nil
    }

    private static func pid(_ obj: AudioObjectID) -> Int32 {
        var address = address(kAudioProcessPropertyPID)
        var v: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        return AudioObjectGetPropertyData(obj, &address, 0, nil, &size, &v) == noErr ? v : -1
    }

    private static func string(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(obj, &address, 0, nil, &size, $0) }
        guard status == noErr, let s = value?.takeRetainedValue() else { return nil }
        return s as String
    }

    private static func processName(_ pid: Int32) -> String {
        guard pid > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buf, UInt32(buf.count)) > 0 else { return "" }
        return String(cString: buf)
    }
}
