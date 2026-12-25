import Foundation

extension LibraryTranscript {
    mutating func applyVocabulary(_ replacements: [LibraryReplacement]) {
        let positions = Dictionary(uniqueKeysWithValues: words.indices.map { (words[$0].id, $0) })
        for replacement in replacements where !replacement.from.isEmpty {
            let phrase = NSRegularExpression.escapedPattern(for: replacement.from)
            let pattern = "(?<![\\w])" + phrase + "(?![\\w])"
            guard let regexp = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { continue }
            for utterance in utterances {
                let indices = utterance.words.compactMap { word in word.text.isEmpty ? nil : positions[word.id] }
                var bounds: [Int: NSRange] = [:]
                var text = ""
                for index in indices {
                    if !text.isEmpty { text += " " }
                    let word = words[index].text
                    bounds[index] = NSRange(location: text.utf16.count, length: word.utf16.count)
                    text += word
                }
                let full = NSRange(location: 0, length: text.utf16.count)
                for match in regexp.matches(in: text, range: full).reversed() {
                    let touched = indices.filter { index in
                        bounds[index].map { NSIntersectionRange($0, match.range).length > 0 } == true
                    }
                    guard let first = touched.first, let last = touched.last, let from = bounds[first], let to = bounds[last] else { continue }
                    let originalFirst = words[first].text as NSString
                    let originalLast = words[last].text as NSString
                    let prefix = originalFirst.substring(to: match.range.location - from.location)
                    let suffix = originalLast.substring(from: NSMaxRange(match.range) - to.location)
                    replaceText(prefix + replacement.to + suffix, indices: touched)
                }
            }
        }
    }
}
