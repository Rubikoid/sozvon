import AppKit
import SozvonCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let panel = FloatingPanel()
    private var recording: RecordingController!
    private var menu: MenuController?
    private var tickTimer: Timer?
    /// ⌃⌥I "important", system-wide while recording.
    private lazy var importantKey = HotKey.important { [weak self] in self?.recording.mark() }
    /// Single-instance lock, held until the app quits.
    private var instanceLock: InstanceLock?
    private var calls: LibraryCallsModel?
    private let settingsNav = SettingsNav()

    func applicationDidFinishLaunching(_ n: Notification) {
        guard let root = Paths.libraryRoot else {
            let alert = NSAlert()
            alert.messageText = L("Не удалось открыть библиотеку звонков")
            alert.informativeText = L("SOZVON_LIBRARY_DIR должен быть абсолютным путём.")
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        launch(root)
    }

    private func takeInstanceLock(in root: URL) -> Bool {
        if let lock = InstanceLock.acquire(in: root) {
            instanceLock = lock
            return true
        }
        let alert = NSAlert()
        alert.messageText = L("Sozvon уже запущен")
        alert.informativeText = L("Другая копия Sozvon уже работает с этой папкой данных. Её значок в строке меню. Эта копия закроется.")
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        exit(0)
    }

    private func launch(_ root: URL) {
        let library: CallLibrary
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard takeInstanceLock(in: root) else { return }
            library = try CallLibrary(root: root)
            try library.interruptSummaries()
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = L("Не удалось открыть библиотеку звонков")
            alert.informativeText = "\(root.path)\n\(error.localizedDescription)"
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        recording = RecordingController(library: library, panel: panel.model)
        let model = LibraryCallsModel(library)
        calls = model
        model.showCallWindow = { [weak self] id in self?.showCalls(select: id) }
        let show = { [weak self] in self?.showCalls() }
        let settings = { [weak self] in self?.showSettings() }
        let quit = { NSApp.terminate(nil) }
        MenuController.installMainMenu(settings: { settings() }, calls: { show() }, quit: quit)
        #if !SOZVON_BACKGROUND_TESTS
        menu = MenuController(actions: MenuActions(
            toggleRecording: { [weak self] in self?.recording.toggle() },
            mark: { [weak self] in self?.recording.mark() },
            showSetup: { [weak self] in self?.showSettings(tab: .recognition) }, showCalls: { show() },
            showProjects: { [weak self] in self?.showCalls(section: .projects) },
            showCommitments: { [weak self] in self?.showCalls(section: .commitments) },
            showSettings: { settings() },
            togglePanel: { [weak self] in
                FloatingPanel.enabled.toggle()
                self?.stateChanged()
            },
            describePending: { [weak self, weak model] in
                guard let self, let model else { return }
                model.perform {
                    if let pending = try model.library.callsAwaitingConfirmation().first {
                        self.showCalls(select: pending)
                    }
                }
            }, quit: quit
        ), snapshot: { [unowned self] in
            return MenuSnapshot(recording: self.recording.state, processing: model.pipeline.isBusy,
                                engineReady: Engine.isReady(in: root), panelEnabled: FloatingPanel.enabled,
                                pendingInfo: (try? model.library.callsAwaitingConfirmation().count) ?? 0)
        })
        #endif
        model.pipeline.waitsForModelInstall = { EngineInstaller.shared.isRunning }
        model.onPipelineChange = { [weak self] in self?.stateChanged() }
        recording.onChange = { [weak self] in self?.stateChanged() }
        recording.onLevels = { [weak self] in self?.panel.fit() }
        panel.model.onRecord = { [weak self] in self?.recording.start() }
        panel.model.onStop = { [weak self] in self?.recording.stop() }
        panel.model.onMark = { [weak self] in self?.recording.mark() }
        panel.model.onHide = { [weak self] in
            FloatingPanel.enabled = false
            self?.stateChanged()
        }
        recording.onSaved = { [weak self] session in
            self?.recording.dismissSaved(session.dir)
            self?.calls?.reload()
        }
        recording.onLibrarySaveFailure = { [weak self] dir, error in
            // The write failed; the closed audio files are still in the recording directory.
            let alert = NSAlert(error: error)
            alert.messageText = L("Не удалось сохранить данные звонка")
            alert.informativeText = "\(dir.path)\n\(error.localizedDescription)"
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            self?.showCalls()
        }
        showCalls()
        stateChanged()
        model.pipeline.resume()
        model.startAutomaticSummaries()
        model.transferAudio()
        if !CommandLine.arguments.contains("--library-smoke") {
            model.mcp.start()
            model.startRetention()
        }
        #if DEBUG
        LibrarySmoke.start(model) { [weak self] id in self?.showCalls(select: id) }
        #endif
    }

    private func stateChanged() {
        let state = recording.state
        calls?.recordingStartedAt = state.isRecording ? state.session?.startedAt : nil
        if state.isCapturing { panel.model.state = .recording }
        else if state.isStarting { panel.model.state = .starting }
        else if calls?.pipeline.isBusy == true { panel.model.state = .processing }
        else if case .saved = state { panel.model.state = .saved }
        else { panel.model.state = .idle }
        panel.model.elapsed = state.session?.elapsed() ?? "0:00"
        importantKey.setActive(state.isRecording)
        panel.sync()
        menu?.stateChanged()
        refreshRecordingTimer()
    }

    private func showSettings(tab: SettingsTab? = nil) {
        guard let calls else { return }
        let key = "library-settings"
        let nav = settingsNav
        if let tab { nav.tab = tab }
        else if WindowsRegistry.shared.window(key) == nil { nav.tab = .general }
        let spec = WindowSpec(key: key, title: nav.tab.title, style: [.titled, .closable], toolbarStyle: .preference) { [weak self] in
            SettingsTabController(nav: nav) { tab in
                AnyView(LibrarySettingsView(model: calls, tab: tab) { [weak self] in
                    self?.stateChanged()
                } onShowVoices: { [weak self] in
                    self?.showCalls(section: .voices)
                })
            }
        }
        WindowsRegistry.shared.show(spec)
    }

    private func showCalls(select id: UUID? = nil, section: LibraryWindowSection = .calls) {
        guard let calls else { return }
        calls.section = section
        calls.reload(select: id)
        let spec = WindowSpec(key: "local-calls", title: calls.section.title,
                              style: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              contentSize: NSSize(width: 960, height: 640), toolbarStyle: .unified,
                              autosaveName: "SozvonLibraryCalls") {
            let host = NSHostingController(rootView: LibraryCallsView(model: calls))
            host.sceneBridgingOptions = [.toolbars, .title]
            return host
        }
        WindowsRegistry.shared.show(spec)
    }

    private func refreshRecordingTimer() {
        if recording.state.isRecording, tickTimer == nil {
            // In .common mode the timer keeps running while the menu is open.
            tickTimer = Timer.repeatingOnMain(every: 1) { [weak self] in self?.tick() }
        } else if !recording.state.isRecording {
            tickTimer?.invalidate()
            tickTimer = nil
        }
    }

    /// Once a second while recording: update only the time, don't rebuild the menu.
    private func tick() {
        panel.model.elapsed = recording.state.session?.elapsed() ?? "0:00"
        menu?.tick()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        calls?.pipeline.shutdown()
        calls?.mcp.stop()
        calls?.stopRetention()
        guard let finalize = recording?.finalizeForTermination() else { return .terminateNow }
        Task {
            await finalize.value
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
