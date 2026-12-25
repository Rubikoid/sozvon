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

/// Recording sounds stay silent when a call app or browser is using the microphone.
public enum CallApps {
    public static let safariBundleID = "com.apple.Safari"
    private static let webKitGPU = "com.apple.WebKit.GPU"
    private static let bundleIDs = [
        "us.zoom",
        "ru.keepcoder.Telegram",
        "com.tdesktop.Telegram",
        "org.telegram.desktop",
        safariBundleID,
        "com.google.Chrome",
        "com.microsoft.edgemac",
        "org.mozilla.firefox",
        "company.thebrowser.Browser",
        "com.brave.Browser",
        "ru.yandex.desktop.yandex-browser",
        "ru.trueconf",
        "com.trueconf",
        "com.apple.FaceTime",
        "com.tinyspeck.slackmacgap",
        "com.microsoft.teams",
        "com.microsoft.teams2",
        "com.hnc.Discord",
        "com.skype.skype",
        "com.cisco.webexmeetingsapp",
        "com.webex.meetingmanager",
        "net.whatsapp.WhatsApp",
        "desktop.WhatsApp",
    ]

    public static func contains(_ client: MicClient, safariRunning: Bool = false) -> Bool {
        let id = client.bundleID
        // The WebKit GPU process is shared with other apps, including Mail.
        if id == webKitGPU || id.hasPrefix(webKitGPU + ".") { return safariRunning }
        // FaceTime audio can run in a daemon without a bundle ID.
        return client.processName == "avconferenced" || bundleIDs.contains { id == $0 || id.hasPrefix($0 + ".") }
    }
}
