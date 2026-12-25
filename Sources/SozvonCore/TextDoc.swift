import Foundation

public struct TextDoc: Sendable {
    /// How a piece of text looks.
    public enum Role: Equatable, Sendable {
        /// "\t1:12\t": the time column of a transcript paragraph.
        case time
        case speaker
        /// The words of a transcript paragraph.
        case words
        /// Between paragraphs.
        case newline
    }

    public struct Segment: Sendable {
        public var role: Role
        public var text: String
        /// What Copy writes when the selection touches this segment, whole; nil: the selected part of `text`.
        public var copy: String?
    }

    public struct Paragraph: Sendable {
        public var starred: Bool
        /// Without the newline after it (UTF-16, as NSString and the text view count).
        public var range: NSRange
        /// A transcript paragraph: where the words of `TranscriptLine.text` start.
        public var textStart: Int?
    }

    public private(set) var segments: [Segment] = []
    /// Where each segment starts.
    public private(set) var starts: [Int] = []
    public private(set) var paragraphs: [Paragraph] = []
    public private(set) var string = ""
    public private(set) var length = 0
    public init() {}

    /// Starts a paragraph; segments appended after it belong to it.
    mutating func begin(starred: Bool) {
        if !paragraphs.isEmpty { add(.newline, "\n") }
        paragraphs.append(Paragraph(starred: starred, range: NSRange(location: length, length: 0)))
    }

    mutating func add(_ role: Role, _ text: String, copy: String? = nil) {
        guard !text.isEmpty else { return }
        let n = text.utf16.count
        segments.append(Segment(role: role, text: text, copy: copy))
        starts.append(length)
        string += text
        length += n
        if role != .newline, !paragraphs.isEmpty {
            paragraphs[paragraphs.count - 1].range.length = length - paragraphs[paragraphs.count - 1].range.location
        }
    }

    mutating func setTextStart(_ at: Int) { paragraphs[paragraphs.count - 1].textStart = at }

    /// The segment holding a character (binary search).
    private func segment(at loc: Int) -> Int? {
        guard loc >= 0, loc < length else { return nil }
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= loc { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// The segment holding a character, and where it is.
    public func segment(containing loc: Int) -> (segment: Segment, range: NSRange)? {
        guard let i = segment(at: loc) else { return nil }
        return (segments[i], NSRange(location: starts[i], length: segments[i].text.utf16.count))
    }

    /// The plain text Copy writes for a selection.
    public func copyText(_ r: NSRange) -> String {
        guard r.location != NSNotFound, r.length > 0, let first = segment(at: r.location) else { return "" }
        let end = min(NSMaxRange(r), length)
        var out = ""
        var i = first
        while i < segments.count, starts[i] < end {
            let s = segments[i]
            if let c = s.copy {
                out += c
            } else {
                let from = max(r.location, starts[i]) - starts[i]
                let to = min(end, starts[i] + s.text.utf16.count) - starts[i]
                out += (s.text as NSString).substring(with: NSRange(location: from, length: to - from))
            }
            i += 1
        }
        return out
    }

    /// The paragraph a character belongs to (a newline goes with the paragraph before it).
    public func paragraph(at loc: Int) -> Int? {
        guard loc >= 0, loc < length, !paragraphs.isEmpty else { return nil }
        var lo = 0, hi = paragraphs.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if paragraphs[mid].range.location <= loc { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// The paragraph showing transcript paragraph number `line`.
    public func paragraph(forLine line: Int) -> Int? { paragraphs.indices.contains(line) ? line : nil }
}

/// Each structured utterance has exactly one display paragraph.
public enum TranscriptText {
    public static func build(_ lines: [TranscriptLine], starredLines: Set<Int>) -> TextDoc {
        var doc = TextDoc()
        for (index, line) in lines.enumerated() {
            doc.begin(starred: starredLines.contains(index))
            let clock = Call.clock(Int(line.start), empty: "0:00")
            doc.add(.time, "\t\(clock)\t", copy: "[\(clock)] ")
            doc.add(.speaker, line.speaker.name)
            doc.add(.speaker, line.speaker.marker, copy: "")
            doc.add(.speaker, ":")
            doc.setTextStart(doc.length + 1)
            if !line.text.isEmpty { doc.add(.words, " " + line.text) }
        }
        return doc
    }

    /// Where a find match is in the text (`lines`: the transcript paragraphs the matches were found in).
    public static func range(of m: TranscriptFind.Match, lines: [TranscriptLine], in d: TextDoc) -> NSRange? {
        guard lines.indices.contains(m.line), let p = d.paragraph(forLine: m.line),
              let start = d.paragraphs[p].textStart else { return nil }
        let t = lines[m.line].text
        let from = t.utf16.distance(from: t.startIndex, to: m.range.lowerBound)
        let n = t.utf16.distance(from: m.range.lowerBound, to: m.range.upperBound)
        let r = NSRange(location: start + from, length: n)
        return NSMaxRange(r) <= NSMaxRange(d.paragraphs[p].range) ? r : nil
    }
}

/// The transcript: a plain click on a paragraph plays from there; a drag, a double or triple click, or a click with
/// Shift or Command selects text instead.
public enum ClickToPlay {
    /// How far (points) the pointer may move between mouse down and up and still be a click.
    public static let slop = 4.0

    public static func plays(clickCount: Int, modified: Bool, moved: Double, selectionLength: Int) -> Bool {
        clickCount == 1 && !modified && moved < slop && selectionLength == 0
    }
}
