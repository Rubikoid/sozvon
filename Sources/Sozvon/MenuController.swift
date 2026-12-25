// Menu bar icon and its menu, plus the app's main menu (visible while a window is open).
// The menu is built on open (menuNeedsUpdate); once a second only the timer line changes.

import AppKit
import SozvonCore

/// Menu item with a closure instead of a selector.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func fire() { handler() }
}

/// What the menu can do: everything except display is delegated to the owner.
@MainActor
struct MenuActions {
    var toggleRecording: () -> Void
    var mark: () -> Void
    var showSetup: () -> Void
    var showCalls: () -> Void
    var showProjects: () -> Void
    var showCommitments: () -> Void
    var showSettings: () -> Void
    var togglePanel: () -> Void
    /// Open "What was the call about?" for the oldest call waiting for its description.
    var describePending: () -> Void
    var quit: () -> Void
}

/// What to show in the menu right now.
@MainActor
struct MenuSnapshot {
    var recording: RecordingState
    var processing: Bool
    var engineReady: Bool
    var panelEnabled: Bool
    /// Calls waiting for their description ("Later").
    var pendingInfo: Int = 0

}

@MainActor
final class MenuController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let actions: MenuActions
    private let snapshot: () -> MenuSnapshot
    private weak var header: NSMenuItem?

    init(actions: MenuActions, snapshot: @escaping () -> MenuSnapshot) {
        self.actions = actions
        self.snapshot = snapshot
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        stateChanged()
    }

    var button: NSStatusBarButton? { item.button }

    /// State changed: icon and tooltip. The menu itself is rebuilt when opened.
    func stateChanged() {
        let s = snapshot()
        // Icon only, no timer: macOS hides wide items under the camera notch.
        if s.recording.isRecording {
            item.button?.image = symbol("record.circle.fill", .systemRed)
        } else if s.processing {
            item.button?.image = symbol("waveform.badge.magnifyingglass") ?? symbol("hourglass")
        } else {
            item.button?.image = symbol("waveform")
        }
        tick()
    }

    /// Once a second while recording: the tooltip and the status line of the open menu.
    func tick() {
        let s = snapshot()
        let elapsed = s.recording.session?.elapsed() ?? ""
        item.button?.toolTip = s.recording.isRecording ? L("Sozvon: идёт запись %@", elapsed) : "Sozvon"
        header?.title = "Sozvon · " + status(s)
    }

    private func status(_ s: MenuSnapshot) -> String {
        if s.recording.isRecording { return L("Идёт запись %@", s.recording.session?.elapsed() ?? "") }
        if s.recording.isStarting { return L("Начинаю запись…") }
        if s.recording.isStopping { return L("Сохраняю запись…") }
        if !s.engineReady { return L("Нужна настройка") }
        if s.processing { return L("Расшифровка…") }
        return L("Готов к записи")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild()
    }

    private func rebuild() {
        let s = snapshot()
        menu.removeAllItems()
        func add(_ title: String, _ sym: String? = nil, key: String = "", tint: NSColor? = nil, on: Bool? = nil,
                 _ handler: @escaping () -> Void) {
            let i = ActionMenuItem(title, key: key, handler: handler)
            if let sym, var img = NSImage(systemSymbolName: sym, accessibilityDescription: title) {
                if let tint { img = img.withSymbolConfiguration(.init(paletteColors: [tint])) ?? img }
                i.image = img
            }
            if let on { i.state = on ? .on : .off }
            menu.addItem(i)
        }
        // Header with status, like the system Control Center menus.
        let h = NSMenuItem.sectionHeader(title: "Sozvon · " + status(s))
        menu.addItem(h)
        header = h
        if s.recording.isRecording {
            add(L("Остановить запись"), "stop.circle.fill", key: "r", tint: .systemRed, actions.toggleRecording)
            add(L("Отметить важное"), "star", actions.mark)
            if let mark = menu.items.last {
                mark.keyEquivalent = "i"
                mark.keyEquivalentModifierMask = [.control, .option]
            }
        } else if s.recording.isStarting {
            add(L("Отменить запуск"), "stop.circle", key: "r", actions.toggleRecording)
        } else if s.recording.canBegin {
            add(L("Начать запись"), "record.circle", key: "r", tint: .systemRed, actions.toggleRecording)
        }
        if !s.engineReady { add(L("Завершить настройку…"), "arrow.down.circle.dotted", actions.showSetup) }
        menu.addItem(.separator())
        if s.pendingInfo > 0, !s.recording.isCapturing, !s.recording.isStarting {
            add(L("Ждут описания: %@", s.pendingInfo), "text.bubble", actions.describePending)
        }
        add(L("Звонки…"), "list.bullet.rectangle", key: "l", actions.showCalls)
        add(L("Проекты…"), "folder.badge.person.crop", actions.showProjects)
        add(L("Обязательства"), "checklist", actions.showCommitments)
        menu.addItem(.separator())
        add(L("Плавающая панель"), "pip", on: s.panelEnabled, actions.togglePanel)
        menu.addItem(.separator())
        add(L("Настройки…"), "gearshape", key: ",", actions.showSettings)
        add(L("Выйти из Sozvon"), "rectangle.portrait.and.arrow.right", key: "q", actions.quit)
    }

    private func symbol(_ name: String, _ color: NSColor? = nil) -> NSImage? {
        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        var img = NSImage(systemSymbolName: name, accessibilityDescription: "Sozvon")?.withSymbolConfiguration(cfg)
        if let color {
            img = img?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [color]))
            img?.isTemplate = false
        } else {
            img?.isTemplate = true
        }
        return img
    }

    /// Main menu (visible while a window is open): without Edit, ⌘C/⌘V/⌘Z don't work in text fields.
    static func installMainMenu(settings: (() -> Void)? = nil, calls: @escaping () -> Void, quit: @escaping () -> Void) {
        let main = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            item.submenu = m
            main.addItem(item)
        }
        func it(_ t: String, _ a: Selector?, _ k: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = mods
            return i
        }
        var app = [
            it(L("О программе Sozvon"), #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            NSMenuItem.separator(),
        ]
        if let settings { app.append(ActionMenuItem(L("Настройки…"), key: ",", handler: settings)) }
        app += [
            ActionMenuItem(L("Звонки…"), key: "l", handler: calls),
            .separator(),
            it(L("Скрыть Sozvon"), #selector(NSApplication.hide(_:)), "h"),
            ActionMenuItem(L("Выйти из Sozvon"), key: "q", handler: quit),
        ]
        sub("Sozvon", app)
        sub(L("Правка"), [
            it(L("Отменить"), Selector(("undo:")), "z"),
            it(L("Повторить"), Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            it(L("Вырезать"), #selector(NSText.cut(_:)), "x"),
            it(L("Копировать"), #selector(NSText.copy(_:)), "c"),
            it(L("Вставить"), #selector(NSText.paste(_:)), "v"),
            it(L("Выбрать все"), #selector(NSText.selectAll(_:)), "a"),
        ])
        sub(L("Окно"), [
            it(L("Свернуть"), #selector(NSWindow.performMiniaturize(_:)), "m"),
            it(L("Закрыть"), #selector(NSWindow.performClose(_:)), "w"),
        ])
        NSApp.mainMenu = main
    }
}
