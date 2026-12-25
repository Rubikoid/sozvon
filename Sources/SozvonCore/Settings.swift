import Foundation

/// "Warn About Silence": the notifications when you or the other side can't be heard even after the
/// automatic recapture. Off silences only those notifications; the recapture itself always runs.
public enum SilenceAlerts {
    public static let key = "silenceAlerts"

    public static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    public static var enabled: Bool {
        get { isEnabled(in: .standard) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}


public enum CallAutomation {

    public static let remindConsentKey = "remindConsent"

    /// "Remind me to say the call is recorded" (off by default).
    public static func remindConsent(_ d: UserDefaults = .standard) -> Bool {
        d.bool(forKey: remindConsentKey)
    }
}
