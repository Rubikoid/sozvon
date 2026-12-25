// App windows: one window per key, a single description (WindowSpec) for every window,
// close observers are removed together with the window.

import AppKit

/// What a window looks like and what it contains.
@MainActor
struct WindowSpec {
    let key: String
    var title = ""
    var style: NSWindow.StyleMask = [.titled, .closable]
    var contentSize: NSSize?
    var toolbarStyle: NSWindow.ToolbarStyle?
    /// Autosave name for position and size.
    var autosaveName: String?
    let content: () -> NSViewController
}

@MainActor
final class WindowsRegistry {
    static let shared = WindowsRegistry()

    private struct Entry {
        let window: NSWindow
        let observer: NSObjectProtocol
    }

    private var entries: [String: Entry] = [:]

    func window(_ key: String) -> NSWindow? { entries[key]?.window }

    /// Show the window; if one is already open, bring it to front.
    @discardableResult
    func show(_ spec: WindowSpec) -> NSWindow {
        if let w = entries[spec.key]?.window {
            present(w)
            return w
        }
        #if SOZVON_BACKGROUND_TESTS
        let w = BackgroundTestWindow(contentViewController: spec.content())
        #else
        let w = NSWindow(contentViewController: spec.content())
        #endif
        w.title = spec.title
        w.styleMask = spec.style
        if let t = spec.toolbarStyle { w.toolbarStyle = t }
        if let s = spec.contentSize { w.setContentSize(s) }
        w.isReleasedWhenClosed = false
        if let name = spec.autosaveName {
            w.setFrameAutosaveName(name)
            if !w.setFrameUsingName(name) { w.center() }
        } else {
            w.center()
            // SwiftUI gives the window its real size only after the first layout passes; centered before
            // that (still tiny) it ends up off center. Center again on each resize in the first second,
            // before anyone could have moved it.
            RecenterWhileSizing.watch(w)
        }
        let key = spec.key
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w,
                                                              queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.closed(key) }
        }
        entries[key] = Entry(window: w, observer: observer)
        present(w)
        return w
    }

    private func closed(_ key: String) {
        guard let e = entries.removeValue(forKey: key) else { return }
        NotificationCenter.default.removeObserver(e.observer)
        // The window is still closing: change the activation policy on the next run loop pass.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                if self?.entries.isEmpty == true { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }

    /// While a window is open, Sozvon has a Dock icon and shows
    /// up in ⌘Tab, so the window doesn't get lost behind others.
    private func present(_ window: NSWindow) {
        #if SOZVON_BACKGROUND_TESTS
        BackgroundTestWindow.present(window)
        #else
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        #endif
    }
}

/// Keeps a newly opened window centered while SwiftUI settles its size (the first second).
@MainActor
private final class RecenterWhileSizing {
    private static var active: [ObjectIdentifier: RecenterWhileSizing] = [:]
    private var token: NSObjectProtocol?

    static func watch(_ w: NSWindow) {
        let r = RecenterWhileSizing()
        let id = ObjectIdentifier(w)
        active[id] = r
        r.token = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: w,
                                                         queue: .main) { [weak w] _ in
            MainActor.assumeIsolated { w?.center() }
        }
        mainAfter(1) {
            if let t = active.removeValue(forKey: id)?.token { NotificationCenter.default.removeObserver(t) }
        }
    }
}
