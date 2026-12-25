// System notifications from Sozvon (with its own icon) with a click action, plus recording sounds.

import AppKit
import AudioToolbox
import SozvonCore
import UserNotifications

/// What to do when the notification is clicked.
enum NotifyAction: String, CaseIterable {
    case open
    case openLog
    case openSoundSettings
    case systemAudioPermission

    var buttonTitle: String? {
        switch self {
        case .open: return nil
        case .openLog: return L("Открыть журнал")
        case .openSoundSettings: return L("Настройки звука")
        case .systemAudioPermission: return L("Открыть настройки")
        }
    }

    var category: String { "sozvon.\(rawValue)" }
}

@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// Action handler; by default just opens the file.
    var onAction: (NotifyAction, URL?) -> Void = { _, url in
        if let url { NSWorkspace.shared.open(url) }
    }

    func setup() {
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        c.setNotificationCategories(Set(NotifyAction.allCases.map { a in
            let actions = a.buttonTitle.map {
                [UNNotificationAction(identifier: a.rawValue, title: $0, options: [.foreground])]
            } ?? []
            return UNNotificationCategory(identifier: a.category, actions: actions, intentIdentifiers: [])
        }))
        c.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func post(_ title: String, _ body: String, action: NotifyAction = .open, url: URL? = nil,
              id: String = UUID().uuidString, sound: Bool = true) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }
        content.categoryIdentifier = action.category
        var info: [String: String] = ["action": action.rawValue]
        if let url { info["url"] = url.absoluteString }
        content.userInfo = info
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    // Show the banner even if the app is active.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        // A button press names its own action; a click on the notification uses the one it was posted with.
        let action = NotifyAction(rawValue: response.actionIdentifier)
            ?? (info["action"] as? String).flatMap(NotifyAction.init(rawValue:)) ?? .open
        let url = (info["url"] as? String).flatMap(URL.init(string:))
        guard response.actionIdentifier != UNNotificationDismissActionIdentifier else { return }
        await MainActor.run { self.onAction(action, url) }
    }
}

@MainActor
func notify(_ title: String, _ text: String, action: NotifyAction = .open, url: URL? = nil) {
    Notifier.shared.post(title, text, action: action, url: url)
}

/// Short system sounds for recording. The Core Audio tap excludes Sozvon itself.
enum Sounds {
    enum Kind { case start, stop, mark }
    static let key = "sounds"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    @MainActor static func play(_ k: Kind) {
        guard enabled else { return }
        // Without headphones the call's microphone would hear the chime and the other side would too
        // (a stop before hanging up included).
        if CallApps.inCall() { return }
        switch k {
        // Our own pair: two soft tones up to start, the same tones down to stop.
        case .start: bundled("record-start")
        case .stop: bundled("record-stop")
        case .mark: system("/System/Library/Sounds/Morse.aiff")
        }
    }

    private static func bundled(_ name: String) {
        guard let url = Bundle.main.url(forResource: name, withExtension: "wav") else { return }
        system(url.path)
    }

    /// Like a system UI sound (Finder): plays at the quiet "UI sounds" volume
    /// and is muted along with them in System Settings → Sound.
    static func system(_ path: String) {
        var id: SystemSoundID = 0
        guard AudioServicesCreateSystemSoundID(URL(fileURLWithPath: path) as CFURL, &id) == noErr else { return }
        let sound = id
        AudioServicesPlaySystemSoundWithCompletion(sound) { AudioServicesDisposeSystemSoundID(sound) }
    }
}

extension CallApps {
    /// A known call app is using the microphone right now (Zoom, Meet in a browser, Telegram, ...).
    @MainActor
    static func inCall() -> Bool {
        let safari = !NSRunningApplication.runningApplications(withBundleIdentifier: safariBundleID).isEmpty
        let own = ProcessInfo.processInfo.processIdentifier
        return CoreAudioMicSource.activeClients().contains { c in
            c.pid != own && CallApps.app(for: c, safariRunning: safari) != nil
        }
    }
}
