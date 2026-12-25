import Foundation

public enum Voices {
    public static func isGenericLabel(_ name: String, me: String = "") -> Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { return true }
        if sameName(n, me) { return true }
        let lower = n.lowercased()
        if lower == "я" || lower == "me" { return true }  // l10n-ignore
        if lower.hasSuffix("+ собеседники") || lower.hasSuffix("+ others") { return true }  // l10n-ignore
        return lower.range(of: #"^(собеседник|спикер|speaker)([ _]*([0-9]+|\?|n))?$"#, options: .regularExpression) != nil  // l10n-ignore
    }
    public static func sameName(_ a: String, _ b: String) -> Bool {
        let (x, y) = (latin(a), latin(b))
        return !x.isEmpty && x == y
    }

    // l10n-ignore-start
    private static let latinLetters: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "e", "ж": "zh", "з": "z", "и": "i", "й": "y",
        "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f",
        "х": "h", "ц": "c", "ч": "ch", "ш": "sh", "щ": "sch", "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya",
    ]
    // l10n-ignore-end

    private static func latin(_ s: String) -> String {
        s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .map { latinLetters[$0] ?? String($0) }.joined()
    }
}
