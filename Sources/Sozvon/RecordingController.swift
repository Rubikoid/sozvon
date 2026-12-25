// Call recording: the state machine (SozvonCore.RecordingMachine), capture, levels for the panel.
// Stop, capture failure and app quit all finalize the files through one and the same task.

import AppKit
import SozvonCore

@MainActor
final class RecordingController {
    private(set) var machine = RecordingMachine()
    var state: RecordingState { machine.state }

    private let recorder = Recorder()
    private let panel: PanelModel
    private var levelTimer: Timer?
    private var monitor = SignalMonitor()
    /// "Important" presses on the same host clock as the audio samples.
    private var marks: [Double] = []
    /// The start in progress (permissions, then capture), cancellable from Stop or Quit.
    private var startTask: Task<Void, Never>?
    private var cancelStartTask: Task<Void, Never>?
    private var micWatch = SilenceWatch()
    private var systemWatch = SilenceWatch(patient: true)
    private var quietWatch = QuietMicWatch()
    private var zeroWatch = ZeroWatch()
    private var missingSources: Set<AudioSource> = []
    private var reportedUnavailable: Set<AudioSource> = []
    private var startedAt = Date()

    /// State changed: redraw the menu and panel.
    var onChange: () -> Void = {}
    var onSaved: (RecordingSession) -> Void = { _ in }
    var onLibrarySaveFailure: (URL, Error) -> Void = { _, _ in }
    private let library: CallLibrary

    init(library: CallLibrary, panel: PanelModel) {
        self.library = library
        self.panel = panel
        recorder.onSourceIssue = { [weak self] source, error in
            self?.reportedUnavailable.insert(source)
            let title = source == .mic ? L("Микрофон недоступен") : L("Системный звук недоступен")
            let action: NotifyAction
            if case .permission(.system) = error as? Recorder.Failure { action = .systemAudioPermission }
            else { action = .openSoundSettings }
            notify(title, error.localizedDescription, action: action)
        }
    }

    // MARK: Transitions

    func toggle() {
        state.isCapturing || state.isStarting ? stop() : start()
    }

    func start() {
        guard state.canBegin else { return }
        let capture: CallLibrary.Capture
        do {
            capture = try library.makeCapture()
        } catch {
            showStartFailure(error)
            return
        }
        let dir = capture.directory
        guard machine.begin(dir) else { _ = rmdir(dir.path); return }
        onChange()
        startTask = Task {
            do {
                try await recorder.start(into: dir)
                guard !Task.isCancelled else { return }
                startTask = nil
                machine.started(RecordingSession(capture: capture, startedAt: Date()))
                remindConsentIfChosen()
                marks = []
                panel.marks = 0
                startLevelTimer()
                Sounds.play(.start)
                onChange()
            } catch {
                guard !Task.isCancelled else { return }
                startTask = nil
                // Failed to start: don't leave our empty folder behind, it would look like a recording in "Calls".
                _ = rmdir(dir.path)
                machine.startFailed()
                onChange()
                showStartFailure(error)
            }
        }
    }


    /// Settings: "Remind me to say the call is recorded": a few seconds on the capsule, or a notification without it.
    private func remindConsentIfChosen() {
        guard CallAutomation.remindConsent() else { return }
        let text = L("Скажи собеседникам, что идёт запись")
        guard FloatingPanel.enabled else { Notifier.shared.post(text, "", sound: false); return }
        panel.hint = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            self?.panel.hint = nil
        }
    }

    func stop() {
        if state.isStarting { _ = cancelStart(); return }
        guard beginStop(announce: true) != nil else { return }
        Sounds.play(.stop)
    }

    /// "Important": remember this moment; the transcript highlights it and the summary says what was said.
    func mark() {
        guard state.isRecording else { return }
        let now = CaptureClock.now
        if let last = marks.last, now - last < CallMarks.minGap { return }
        marks.append(now)
        panel.marked()
        Sounds.play(.mark)
    }

    func dismissSaved(_ dir: URL) {
        if machine.dismissSaved(dir) { onChange() }
    }

    /// App quit waits for a running recording to finalize, not for an unanswered permission prompt.
    func finalizeForTermination() -> Task<Void, Never>? {
        if let t = state.finalizeTask { return t }
        if state.isStarting { return cancelStart() }
        return beginStop(announce: false)
    }

    private func cancelStart() -> Task<Void, Never>? {
        if let cancelStartTask { return cancelStartTask }
        guard case .starting(let dir) = state else { return nil }
        startTask?.cancel()
        startTask = nil
        let cancelling = Task {
            _ = await recorder.stop()
            _ = rmdir(dir.path)
            machine.startFailed()
            cancelStartTask = nil
            onChange()
        }
        cancelStartTask = cancelling
        return cancelling
    }

    /// Stop capture and start the finalize task (shared by "Stop", failure and quit).
    private func beginStop(announce: Bool) -> Task<Void, Never>? {
        guard state.isRecording else { return nil }
        stopLevelTimer()
        // The task won't start until we yield the main thread, so the machine is already in stopping.
        let finalize = Task { @MainActor in
            if let session = await self.finalize(), announce { self.onSaved(session) }
        }
        guard machine.stop(finalize: finalize) != nil else { return nil }
        onChange()
        return finalize
    }

    /// Close the files (an m4a without an index can't be read) before committing the catalogue entry.
    private func finalize() async -> RecordingSession? {
        guard let session = state.session else { return nil }
        let result = await recorder.stop()
        let audio = result.audio
        let dir = session.dir
        let details = result.failureDetails(excluding: reportedUnavailable)
        if !details.isEmpty {
            let title = audio.duration > 0 ? L("Запись звука неполная") : L("В записи нет звука")
            if result.failures.isEmpty {
                notify(title, details.joined(separator: "\n"), action: .openSoundSettings)
            } else {
                notify(title, details.joined(separator: "\n"),
                       action: .openLog, url: Paths.logs.appendingPathComponent("recorder.log"))
            }
        }
        guard audio.micSeconds > 0 || audio.systemSeconds > 0 else {
            marks = []
            _ = rmdir(dir.path)
            machine.finalized(saved: false)
            onChange()
            return nil
        }
        let offsets = CallMarks.offsets(marks, audio: audio)
        marks = []
        do {
            try library.saveStopped(session.capture, startedAt: session.startedAt, audio: audio,
                                    marks: offsets, captureIncomplete: result.incomplete)
        } catch {
            machine.finalized(saved: false)
            onChange()
            onLibrarySaveFailure(dir, error)
            return nil
        }
        machine.finalized()
        onChange()
        return session
    }

    private func showStartFailure(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L("Не удалось начать запись")
        alert.informativeText = error.localizedDescription
        if case .permission(let source) = error as? Recorder.Failure {
            alert.addButton(withTitle: L("Открыть настройки"))
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                Permissions.openPane(source == .mic ? "Privacy_Microphone" : "Privacy_ScreenCapture")
            }
        } else {
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    // MARK: Panel levels

    /// 10 times a second: levels for the panel and tracking of missing audio.
    private func startLevelTimer() {
        monitor = SignalMonitor()
        micWatch = SilenceWatch()
        systemWatch = SilenceWatch(patient: true)
        quietWatch = QuietMicWatch()
        zeroWatch = ZeroWatch()
        missingSources = []
        reportedUnavailable = []
        startedAt = Date()
        // A low input volume (often set by a browser call) makes your voice very quiet: say it right away
        // (unless sound warnings are off in Settings).
        if SilenceAlerts.enabled, let v = InputVolume.current(), v < 0.5 {
            notify(L("Громкость микрофона %@%%", Int((v * 100).rounded())),
                   L("Тебя будет тихо слышно в записи. Подними громкость входа в Системных настройках → Звук."),
                   action: .openSoundSettings)
        }
        levelTimer = Timer.repeatingOnMain(every: 0.1) { [weak self] in self?.sampleLevels() }
    }

    private func sampleLevels() {
        let now = Date()
        recorder.refreshSystemPermission(now: now)
        let m = recorder.meters
        let r = monitor.update(now: now, mic: (m.mic.level, m.mic.lastBufferAt),
                               system: (m.system.level, m.system.lastBufferAt), micZero: m.mic.zero)
        func fresh(_ t: TrackWriter.Meter) -> Bool {
            t.lastBufferAt.map { now.timeIntervalSince($0) < SignalMonitor.freshness } ?? false
        }
        // The waveform uses the wider display scale; a stale track shows nothing.
        panel.push(mic: fresh(m.mic) ? m.mic.display : 0, sys: fresh(m.system) ? m.system.display : 0)

        let unavailable = recorder.unavailable
        let missing = Set([AudioSource.mic, .system].filter {
            ($0 == .mic ? r.micMissing : r.systemMissing) >= SignalMonitor.missingWarningAfter
        })
        for source in missing.subtracting(missingSources) {
            recorder.markIncomplete()
            recorder.scheduleRecovery(source, reason: .missingPackets)
            if SilenceAlerts.enabled, reportedUnavailable.insert(source).inserted {
                notify(source == .mic ? L("Микрофон недоступен") : L("Системный звук недоступен"),
                       L("Не поступают пакеты аудио. Пробую переподключить источник."), action: .openSoundSettings)
            }
        }
        missingSources = missing
        let micAction = micWatch.update(silent: r.micSilent)
        let systemAction = systemWatch.update(silent: r.systemSilent, sound: r.system > SignalMonitor.silenceLevel)
        if !missing.contains(.mic) && !unavailable.contains(.mic) {
            recover(.mic, micAction, seconds: r.micSilent)
        }
        if !missing.contains(.system) && !unavailable.contains(.system) {
            recover(.system, systemAction, seconds: r.systemSilent)
        }
        // Missing packets, an open error after a route change, or a write error are not ordinary silence.
        let broken = missing.union(unavailable)
        let warning: PanelModel.Warning?
        if broken.contains(.mic) || m.mic.writeFailure != nil || micWatch.warns(silent: r.micSilent) {
            warning = .mic(seconds: r.micSilent)
        } else if broken.contains(.system) || m.system.writeFailure != nil || systemWatch.warns(silent: r.systemSilent) {
            warning = .them(seconds: r.systemSilent)
        } else {
            warning = nil
        }
        if panel.warning != warning { panel.warning = warning }

        // Only while the mic delivers real sound: a dead mic is the "can't hear you" warning, not a quiet one.
        if r.micSilent == 0, quietWatch.update(level: r.mic, seconds: Int(now.timeIntervalSince(startedAt))),
           SilenceAlerts.enabled {
            let v = InputVolume.current().map { L(" Громкость входа сейчас %@%%.", Int(($0 * 100).rounded())) } ?? ""
            notify(L("Тебя очень тихо слышно"),
                   L("Три минуты твой голос почти не слышен в микрофоне.%@ Подними громкость входа или сядь ближе к Mac.", v),
                   action: .openSoundSettings)
        }
        // Digital zeros from the system track (a FaceTime call moved the audio, the tap went deaf): a new tap
        // within seconds, not after the two minutes a quiet call gets.
        if zeroWatch.update(now: now, zero: fresh(m.system) ? m.system.zero : nil) == .newTap {
            recorder.scheduleRecovery(.system)
        }
        onLevels()
    }

    /// A source silent for two minutes is captured again (quietly, always); still silent at the watch's
    /// `tellAfter`: tell the user, if sound warnings are on.
    private func recover(_ source: Recorder.Source, _ action: SilenceWatch.Action, seconds: Int) {
        switch action {
        case .none: return
        case .restart:
            recorder.scheduleRecovery(source)
        case .tell:
            guard SilenceAlerts.enabled else { return }
            let time = Call.clock(seconds, empty: "0:00")
            if source == .mic {
                notify(L("Тебя не слышно %@", time),
                       L("Микрофон молчит, и переподключение не помогло. Проверь, какой микрофон выбран в Системных настройках → Звук, и не отключились ли наушники."),
                       action: .openSoundSettings)
            } else {
                notify(L("Их не слышно %@", time),
                       L("Звук собеседников не приходит, и переподключение не помогло. Если они говорят, проверь, что звук звонка идёт через этот Mac, а не через телефон или другое устройство."),
                       action: .openSoundSettings)
            }
        }
    }

    /// Levels updated (the panel resizes to fit a warning).
    var onLevels: () -> Void = {}

    private func stopLevelTimer() {
        levelTimer?.invalidate()
        levelTimer = nil
        panel.resetLevels()
    }

}
