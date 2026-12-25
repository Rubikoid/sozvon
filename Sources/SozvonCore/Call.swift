import Foundation

public enum Call {
    /// "1 звонок", "3 звонка", "12 звонков"; "1 call", "12 calls".
    public static func callsCount(_ n: Int, language: String) -> String {
        // l10n-ignore-start: plural forms are chosen here, not by a strings key
        if language == "en" { return n == 1 ? "1 call" : "\(n) calls" }
        let tens = n % 100, ones = n % 10
        let word = (11...14).contains(tens) ? "звонков" : ones == 1 ? "звонок" : (2...4).contains(ones) ? "звонка" : "звонков"
        // l10n-ignore-end
        return "\(n) \(word)"
    }

    /// "12:34" or "1:02:03"; empty for zero.
    public static func clock(_ t: Int, empty: String = "") -> String {
        guard t > 0 else { return empty }
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
    /// Duration for the row: "<1 min", "14 min", "1 h 05 min"; empty for zero.
    public static func minutes(_ seconds: TimeInterval) -> String {
        let t = Int(seconds.rounded())
        guard t > 0 else { return "" }
        if t < 60 { return L("<1 мин") }
        let m = t / 60
        if m < 60 { return L("%@ мин", m) }
        return L("%@ ч %@ мин", m / 60, String(format: "%02d", m % 60))
    }
}
