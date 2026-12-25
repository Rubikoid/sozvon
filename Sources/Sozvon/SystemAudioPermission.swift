// "System Audio Recording": the permission behind the Core Audio process tap that records the other side of a
// call (Recorder's SystemTap). macOS asks for it the first time a tap starts. There is no public API to read
// its state, so the status comes from TCC's preflight call when the system has it, and is `.unknown` otherwise.

import Darwin
import Foundation
import SozvonCore

@MainActor
enum SystemAudioPermission {
    enum Status: Equatable {
        case granted
        case denied
        /// Never asked, or the state can't be read on this macOS.
        case unknown
    }

    /// `TCCAccessPreflight(service, options)`: 0 granted, 1 denied, anything else not decided yet.
    /// Read-only, never shows a prompt.
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32

    private static let preflight: Preflight? = {
        guard let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW),
              let symbol = dlsym(tcc, "TCCAccessPreflight") else { return nil }
        return unsafeBitCast(symbol, to: Preflight.self)
    }()

    static var status: Status {
        guard let preflight else { return .unknown }
        return status(preflight: preflight("kTCCServiceAudioCapture" as CFString, nil))
    }

    static func status(preflight code: Int32) -> Status {
        switch code {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

}

/// The permissions for the two independent audio sources, refreshed by Setup and Settings.
@MainActor
final class RecordingPermissions: ObservableObject {
    @Published private(set) var mic = Permissions.mic
    @Published private(set) var systemAudio = SystemAudioPermission.status
    @Published private(set) var checkingSystemAudio = false
    @Published private(set) var systemAudioAsked = false
    @Published private(set) var systemAudioError: String?

    var canCheck: Bool { mic && systemAudio != .denied }

    func refresh() {
        if mic != Permissions.mic { mic = Permissions.mic }
        let status = SystemAudioPermission.status
        if !checkingSystemAudio, systemAudio != status {
            systemAudio = status
            systemAudioError = nil
        }
    }

    func requestMic() async {
        await Permissions.requestMic()
        refresh()
    }

    func requestSystemAudio() async {
        refresh()
        guard !checkingSystemAudio else { return }
        guard systemAudio != .denied, !systemAudioAsked else {
            Permissions.openPane("Privacy_ScreenCapture")
            return
        }
        checkingSystemAudio = true
        systemAudioError = nil
        defer {
            checkingSystemAudio = false
            refresh()
        }
        do {
            try await Recorder.requestSystemAudio()
            systemAudioAsked = true
        } catch {
            let failure = Recorder.Failure.open(.system, error)
            RecorderLog.write("system audio permission: \(failure.localizedDescription)")
            systemAudioError = failure.localizedDescription
        }
    }
}

/// What the setup assistant and Settings say about system audio recording.
@MainActor
enum SystemAudioCopy {
    static func detail(_ p: RecordingPermissions) -> String {
        if let error = p.systemAudioError { return error }
        switch p.systemAudio {
        case .denied:
            return L("Включи Sozvon в разделе «Только запись системного аудио»")
        case .unknown where p.systemAudioAsked:
            return L("Проверь в Системных настройках, раздел «Только запись системного аудио»")
        default:
            return L("Звук собеседников из любого приложения, FaceTime тоже")
        }
    }

    /// The button next to a status that isn't "Allowed".
    static func button(_ p: RecordingPermissions) -> String {
        p.systemAudio == .denied || p.systemAudioAsked ? L("Открыть настройки") : L("Разрешить")
    }
}
