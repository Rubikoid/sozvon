// Settings window: a standard Mac preferences window. Toolbar tabs (NSTabViewController, .toolbar style) over
// four grouped SwiftUI forms; the window takes each pane's height with an animation.

import AppKit
import Combine
import SozvonCore
import SwiftUI

/// Which pane the Settings window shows; showSettings(tab:) switches it while the window is open.
@MainActor
final class SettingsNav: ObservableObject {
    @Published var tab: SettingsTab = .general
}

// MARK: - Window

/// The preferences window's content: one toolbar tab per pane, the window title follows the tab, the window
/// animates to the height of each pane (up to a cap, the form scrolls beyond), nothing is focused on open or
/// on a tab switch (a stray keystroke must not overwrite the name field).
final class SettingsTabController: NSTabViewController {
    /// Pane width, like the preferences windows of Apple's apps.
    static let width: CGFloat = 580
    /// Content heights measured per pane, kept across window openings so a reopened window starts right.
    private static var heights: [SettingsTab: CGFloat] = [:]

    private let nav: SettingsNav
    private var tabWatch: AnyCancellable?
    private var didAppear = false

    /// Taller panes scroll instead of growing the window past this (toolbar excluded).
    static var maxHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 900
        return min(720, screen - 140)
    }

    init(nav: SettingsNav, content: (SettingsTab) -> AnyView) {
        self.nav = nav
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        // No crossfade: on macOS 26 a pane shown for the first time through it keeps a scroll edge "pocket" as
        // tall as the toolbar over its top (a blurred band over the first section until the next visit).
        transitionOptions = [.allowUserInteraction]
        for tab in SettingsTab.allCases {
            let pane = SettingsPane(content: content(tab)) { [weak self] h in
                self?.measured(tab, h)
            }
            let host = SettingsPaneHost(rootView: pane)
            // The window size is ours (see fit), SwiftUI only lays out inside it.
            host.sizingOptions = []
            // The pane sits below the toolbar (no full-size content), so it has no safe area to keep clear.
            host.safeAreaRegions = []
            host.title = tab.title
            host.view.frame.size = NSSize(width: Self.width, height: Self.height(tab))
            let item = NSTabViewItem(viewController: host)
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
            addTabViewItem(item)
        }
        selectedTabViewItemIndex = SettingsTab.allCases.firstIndex(of: nav.tab) ?? 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func height(_ tab: SettingsTab) -> CGFloat {
        min(heights[tab] ?? 460, maxHeight)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.frame.size = NSSize(width: Self.width, height: Self.height(nav.tab))
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        view.window?.title = nav.tab.title
        // Changing the selection in code switches the tab of the open window. Setting the same tab
        // again (clicking the current one) is not a switch: keep the focus.
        tabWatch = nav.$tab.removeDuplicates().sink { [weak self] tab in
            MainActor.assumeIsolated {
                guard let self, let i = SettingsTab.allCases.firstIndex(of: tab) else { return }
                if self.selectedTabViewItemIndex != i { self.selectedTabViewItemIndex = i }
                self.clearFocus()
            }
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        didAppear = true
        fit(animated: false)
        clearFocus()
    }

    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        let tab = SettingsTab.allCases[selectedTabViewItemIndex]
        if nav.tab != tab { nav.tab = tab }
        view.window?.title = tab.title
        fit(animated: didAppear)
    }

    /// A pane reported its form's content height (on first layout and whenever rows appear or go).
    private func measured(_ tab: SettingsTab, _ height: CGFloat) {
        let h = height.rounded(.up)
        guard h > 0, Self.heights[tab] != h else { return }
        Self.heights[tab] = h
        if tab == nav.tab { fit(animated: didAppear) }
    }

    /// Resize the window to the selected pane, keeping its top edge in place.
    private func fit(animated: Bool) {
        guard let window = view.window else { return }
        let content = NSSize(width: Self.width, height: Self.height(nav.tab))
        let frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: content))
        guard abs(frame.height - window.frame.height) > 0.5 || abs(frame.width - window.frame.width) > 0.5 else { return }
        var target = window.frame
        target.origin.y += target.height - frame.height
        target.size = frame.size
        window.setFrame(target, display: true, animate: animated)
    }

    private func clearFocus() {
        clearSettingsFocus(view.window)
    }
}

/// A pane's hosting controller: SwiftUI focuses the first text field once the pane is in the window, take
/// that back so typing doesn't land in the name field.
private final class SettingsPaneHost: NSHostingController<SettingsPane> {
    override func viewDidAppear() {
        super.viewDidAppear()
        clearSettingsFocus(view.window)
    }
}

/// Drop the focus now and again over the next passes: SwiftUI hands it to a field asynchronously.
@MainActor
private func clearSettingsFocus(_ window: NSWindow?) {
    guard let window else { return }
    window.makeFirstResponder(nil)
    for delay in [0.0, 0.05, 0.2] {
        mainAfter(delay) { [weak window] in
            if window?.firstResponder is NSText || window?.firstResponder is NSTextField {
                window?.makeFirstResponder(nil)
            }
        }
    }
}

/// One pane in its tab: the form, reporting how tall its content is.
private struct SettingsPane: View {
    let content: AnyView
    let onHeight: (CGFloat) -> Void

    var body: some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) { g in
                g.contentSize.height + g.contentInsets.top + g.contentInsets.bottom
            } action: { _, h in
                onHeight(h)
            }
            .frame(width: SettingsTabController.width)
            .frame(maxHeight: .infinity)
            .modifier(NoTopScrollEdge())
    }
}

/// No scroll edge blur under the toolbar: the pane starts below it, there is nothing to blend into.
private struct NoTopScrollEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}

// MARK: - Panes

/// One pane. Everything applies immediately, with no "Save" button.
enum SettingsTab: CaseIterable {
    case general, recognition, assistants, about
    var title: String {
        switch self {
        case .general: return L("Основные")
        case .recognition: return L("Распознавание")
        case .assistants: return L("Ассистенты")
        case .about: return L("О программе")
        }
    }
    /// The toolbar tab's SF Symbol.
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .recognition: return "waveform"
        case .assistants: return "sparkles"
        case .about: return "info.circle"
        }
    }
}

struct AboutPane: View {
    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "Sozvon").font(.title2.weight(.semibold))
                        Text(L("Версия %@", Self.version)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
            }

            Section(L("Ссылки")) {
                LabeledContent(L("Сайт")) { Link(String("able1991.github.io/sozvon"), destination: URL(string: "https://able1991.github.io/sozvon/")!) }
                LabeledContent(L("Документация")) { Link(L("Открыть"), destination: Self.docsURL) }
                LabeledContent(L("Исходный код")) { Link(String("GitHub"), destination: URL(string: "https://github.com/\(AppVersion.repo)")!) }
                LabeledContent(L("Что нового")) { Link(L("Список изменений"), destination: AppVersion.releasesURL) }
                LabeledContent(L("Лицензия")) { Text(verbatim: "MIT").foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
    }

    /// The docs in the interface language (the English half starts at #en).
    static var docsURL: URL {
        let en = Bundle.main.preferredLocalizations.first == "en"
        return URL(string: "https://able1991.github.io/sozvon/docs.html" + (en ? "#en" : ""))!
    }

    /// "1.4.2 (318)": the version and the build number (only when they differ).
    static var version: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty || build == AppVersion.current ? AppVersion.current : "\(AppVersion.current) (\(build))"
    }
}

/// "Permissions": what a recording needs from macOS, with a way to ask for each or open its switch.
struct PermissionsSection: View {
    var appName: String? = nil
    @StateObject private var p = RecordingPermissions()
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Section {
            row(L("Микрофон"), L("Твой голос"), ok: p.mic) {
                Button(L("Разрешить")) { Task { await p.requestMic() } }
            }
            row(L("Запись системного аудио"),
                p.systemAudio == .denied && appName != nil
                    ? L("Включи %@ в разделе «Только запись системного аудио»", appName ?? "")
                    : SystemAudioCopy.detail(p), ok: p.systemAudio == .granted) {
                if p.checkingSystemAudio {
                    ProgressView().controlSize(.small)
                } else {
                    Button(SystemAudioCopy.button(p)) { Task { await p.requestSystemAudio() } }
                }
            }
        } header: {
            Text(L("Разрешения"))
        } footer: {
            SettingsFooter(L("Включаются в Системных настройках: Конфиденциальность и безопасность."))
        }
        .onAppear { p.refresh() }
        .onReceive(timer) { _ in p.refresh() }
    }

    /// A permission: what it is for, and "Allowed" or the buttons to get it.
    private func row(_ title: String, _ detail: String, ok: Bool,
                     @ViewBuilder actions: () -> some View) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                if ok { SZSettingsStatus(text: L("Разрешено")) } else { actions() }
            }
        } label: {
            Text(title)
            Text(detail)
        }
    }
}
