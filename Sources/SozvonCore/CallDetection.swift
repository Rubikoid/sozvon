import Foundation

/// A process that is capturing audio input.
public struct MicClient: Equatable, Hashable, Sendable {
    public let pid: Int32
    /// Bundle id; empty for daemons without a bundle.
    public let bundleID: String
    /// Executable name (fallback for processes without a bundle id).
    public let processName: String

    public init(pid: Int32, bundleID: String, processName: String = "") {
        self.pid = pid
        self.bundleID = bundleID
        self.processName = processName
    }
}

/// A call app as the user knows it. Helper processes (Chrome Helper, WebKit GPU) map to their app.
public struct CallApp: Equatable, Hashable, Sendable {
    /// Display name, also the identity: Chrome and its helpers are one app.
    public let name: String
    public init(name: String) { self.name = name }
}

public enum CallApps {
    /// Bundle id (or bundle id prefix followed by ".") to app name. Only these apps trigger the prompt:
    /// dictation, Siri, voice memos and anything unknown never do. Browsers are here for Meet and other web calls.
    static let byBundle: [(String, String)] = [
        ("us.zoom", "Zoom"),
        ("ru.keepcoder.Telegram", "Telegram"),
        ("com.tdesktop.Telegram", "Telegram"),
        ("org.telegram.desktop", "Telegram"),
        ("com.apple.Safari", "Safari"),
        ("com.google.Chrome", "Chrome"),
        ("com.microsoft.edgemac", "Edge"),
        ("org.mozilla.firefox", "Firefox"),
        ("company.thebrowser.Browser", "Arc"),
        ("com.brave.Browser", "Brave"),
        ("ru.yandex.desktop.yandex-browser", "Yandex Browser"),
        ("ru.trueconf", "TrueConf"),
        ("com.trueconf", "TrueConf"),
        ("com.apple.FaceTime", "FaceTime"),
        ("com.tinyspeck.slackmacgap", "Slack"),
        ("com.microsoft.teams", "Teams"),
        ("com.microsoft.teams2", "Teams"),
        ("com.hnc.Discord", "Discord"),
        ("com.skype.skype", "Skype"),
        ("com.cisco.webexmeetingsapp", "Webex"),
        ("com.webex.meetingmanager", "Webex"),
        ("net.whatsapp.WhatsApp", "WhatsApp"),
        ("desktop.WhatsApp", "WhatsApp"),
    ]

    /// Daemons without a bundle id, by executable name. FaceTime audio runs in avconferenced.
    static let byProcess: [String: String] = ["avconferenced": "FaceTime"]

    /// Safari captures the microphone in the WebKit GPU process, which every WebKit app shares (Mail, a Help
    /// viewer, any app with a web view): it counts as Safari only while Safari is running, otherwise it is ignored.
    static let webKitGPU = "com.apple.WebKit.GPU"
    public static let safariBundleID = "com.apple.Safari"

    public static func app(for c: MicClient, safariRunning: Bool = false) -> CallApp? {
        let b = c.bundleID
        if b == webKitGPU || b.hasPrefix(webKitGPU + ".") { return safariRunning ? CallApp(name: "Safari") : nil }
        if !b.isEmpty, let hit = byBundle.first(where: { b == $0.0 || b.hasPrefix($0.0 + ".") }) {
            return CallApp(name: hit.1)
        }
        return byProcess[c.processName].map(CallApp.init(name:))
    }
}
