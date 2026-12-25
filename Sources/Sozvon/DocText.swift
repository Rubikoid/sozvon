// The summary and the transcript as one selectable text each (TextKit 1 NSTextView inside the card's scroll view):
// a selection runs across lines, sections and paragraphs, ⌘A selects all of it, ⌘C copies the plain text TextDoc
// makes. Row highlights, the star, task rings, owners and group boxes are drawn around the text.

import AppKit
import SozvonCore
import SwiftUI

extension SZ {
    /// The NSColor behind a design color (dynamic: it follows the appearance it is drawn in).
    static func ns(_ c: Color) -> NSColor { NSColor(c) }
}

/// A read-only text view over a TextDoc that sizes to its text (the card scrolls, not the text view).
class DocTextView: NSTextView {
    private(set) var doc = TextDoc()
    /// Each paragraph's line fragments (spacing included), in view coordinates; nil after a change.
    private var rectsCache: [NSRect]?

    convenience init() {
        let storage = NSTextStorage()
        let lm = NSLayoutManager()
        lm.allowsNonContiguousLayout = false
        storage.addLayoutManager(lm)
        let tc = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        tc.lineFragmentPadding = 0
        // The container follows the frame by hand (trackFrame): SwiftUI's size probes resize it in between.
        tc.widthTracksTextView = false
        lm.addTextContainer(tc)
        self.init(frame: NSRect(x: 0, y: 0, width: 600, height: 10), textContainer: tc)
        isEditable = false
        isSelectable = true
        isRichText = true
        drawsBackground = false
        textContainerInset = .zero
        isVerticallyResizable = false
        isHorizontallyResizable = false
        usesFindBar = false
        isAutomaticLinkDetectionEnabled = false
        linkTextAttributes = [.foregroundColor: SZ.ns(SZ.accent), .cursor: NSCursor.pointingHand]
    }

    func set(_ doc: TextDoc, _ text: NSAttributedString) {
        self.doc = doc
        textStorage?.setAttributedString(text)
        setSelectedRange(NSRange(location: 0, length: 0))
        rectsCache = nil
        heights = [:]
        needsDisplay = true
    }

    /// Heights by width for the current text: SwiftUI asks for several widths, laying a long transcript out is slow.
    private var heights: [CGFloat: CGFloat] = [:]

    /// The height of the text laid out `width` wide. The text stays laid out at the view's own width.
    func fittingHeight(width: CGFloat) -> CGFloat {
        let w = width.rounded()
        if let h = heights[w] { return h }
        guard let tc = textContainer, let lm = layoutManager else { return 0 }
        tc.size = NSSize(width: w, height: CGFloat.greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        let h = ceil(lm.usedRect(for: tc).height)
        heights[w] = h
        trackFrame()
        return h
    }

    /// The text container as wide as the view (a size probe may have changed it).
    private func trackFrame() {
        guard let tc = textContainer, frame.width > 1, abs(tc.size.width - frame.width) > 0.5 else { return }
        tc.size = NSSize(width: frame.width, height: CGFloat.greatestFiniteMagnitude)
        rectsCache = nil
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        trackFrame()
    }

    var paragraphRects: [NSRect] {
        if let r = rectsCache { return r }
        guard let lm = layoutManager, let tc = textContainer else { return [] }
        lm.ensureLayout(for: tc)
        let origin = textContainerOrigin
        let r = doc.paragraphs.map { p -> NSRect in
            let chars = p.range.length > 0 ? p.range : NSRange(location: min(p.range.location, max(0, doc.length - 1)), length: doc.length > 0 ? 1 : 0)
            let glyphs = lm.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
            var u = NSRect.null
            lm.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in u = u.union(rect) }
            return u.isNull ? .zero : u.offsetBy(dx: origin.x, dy: origin.y)
        }
        rectsCache = r
        return r
    }

    /// The paragraph under a point (its whole row, spacing included).
    func paragraph(at point: NSPoint) -> Int? {
        let rects = paragraphRects
        var lo = 0, hi = rects.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if point.y < rects[mid].minY { hi = mid - 1 } else if point.y >= rects[mid].maxY { lo = mid + 1 } else { return mid }
        }
        return nil
    }

    /// The baseline of the first line of a paragraph, in view coordinates.
    func firstBaseline(_ p: Int) -> CGFloat? {
        guard let lm = layoutManager, doc.paragraphs.indices.contains(p), doc.length > 0 else { return nil }
        let g = lm.glyphIndexForCharacter(at: min(doc.paragraphs[p].range.location, doc.length - 1))
        let line = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        return line.minY + lm.location(forGlyphAt: g).y + textContainerOrigin.y
    }

    /// Where a range of characters is drawn, in view coordinates.
    func rect(of range: NSRange) -> NSRect? {
        guard let lm = layoutManager, let tc = textContainer, range.location != NSNotFound, NSMaxRange(range) <= doc.length else { return nil }
        let g = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return lm.boundingRect(forGlyphRange: g, in: tc).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    // MARK: Copy: the plain text of the doc ("[1:12] Anna: …", "• item"), never the tabs it is laid out with.

    var selectionCopyText: String {
        selectedRanges.map { doc.copyText($0.rangeValue) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string else { return false }
        let s = selectionCopyText
        return !s.isEmpty && pboard.setString(s, forType: .string)
    }

    override func copy(_ sender: Any?) {
        let s = selectionCopyText
        guard !s.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    // MARK: Scrolling the card

    /// Scrolls the card's scroll view to show `rect` (view coordinates): centered, or just into view.
    func reveal(_ rect: NSRect, center: Bool, animated: Bool = true) {
        guard let sv = enclosingScrollView else {
            scrollToVisible(rect)
            return
        }
        let clip = sv.contentView
        let r = convert(rect, to: clip)
        let insets = sv.contentInsets
        let visible = NSRect(x: clip.bounds.minX, y: clip.bounds.minY + insets.top, width: clip.bounds.width,
                             height: clip.bounds.height - insets.top - insets.bottom)
        var y = clip.bounds.minY
        if center || r.height > visible.height {
            y = r.midY - insets.top - visible.height / 2
            if r.height > visible.height { y = r.minY - insets.top - 8 }
        } else if r.minY < visible.minY {
            y = r.minY - insets.top - 8
        } else if r.maxY > visible.maxY {
            y = r.maxY - clip.bounds.height + insets.bottom + 8
        } else {
            return
        }
        let target = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: y), size: clip.bounds.size)).origin
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(target)
            }
        } else {
            clip.setBoundsOrigin(target)
        }
        sv.reflectScrolledClipView(clip)
    }

    /// Draws an SF Symbol centered in `rect`, in a color resolved for the appearance being drawn.
    func drawSymbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor, in rect: NSRect) {
        var resolved = color
        effectiveAppearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB) ?? color }
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: [resolved]))
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        let s = img.size
        let r = NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height)
        img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

}

/// Paragraph styles and fonts of the two texts.
enum DocStyle {
    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size, weight: weight) }

    /// SZTextStyle's line height: the extra over the font's natural line height, split around the line.
    static func extra(_ s: SZTextStyle) -> CGFloat { max(0, s.lineHeight - s.naturalLineHeight) }

    static func paragraph(_ build: (NSMutableParagraphStyle) -> Void) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.tabStops = []
        build(p)
        return p
    }
}

// MARK: - Transcript

/// Lets the card scroll the transcript (to the playing paragraph, to a find match): it scrolls the card's scroll
/// view, since the transcript is one text view in it rather than rows.
@MainActor
final class TranscriptScroller {
    weak var view: TranscriptTextView?

    /// Shows paragraph number `line` (just into view, as playback follows the text).
    func reveal(line: Int) {
        guard let v = view, let p = v.doc.paragraph(forLine: line), v.paragraphRects.indices.contains(p) else { return }
        v.reveal(v.paragraphRects[p], center: false)
    }

    /// Centers a find match.
    func reveal(_ match: TranscriptFind.Match) {
        guard let v = view, let r = TranscriptText.range(of: match, lines: v.lines, in: v.doc), let rect = v.rect(of: r) else { return }
        v.reveal(rect, center: true)
    }
}

/// The transcript text: a plain click on a paragraph plays from its start (after the double-click interval, so a
/// double or triple click only selects), a drag selects; the context menu acts on the paragraph under the pointer.
class TranscriptTextView: DocTextView {
    /// The paragraphs the text was built from, by number.
    var lines: [TranscriptLine] = []
    var canPlay = false
    var onPlay: (Int, NSPoint) -> Void = { _, _ in }
    /// The playing paragraph (paragraph index in the doc).
    var current: Int? {
        didSet { if current != oldValue { markCurrent(old: oldValue) } }
    }
    private var pendingPlay: DispatchWorkItem?
    private var starTips: [NSView.ToolTipTag] = []

    static let rowPad: CGFloat = 6
    static let rowGap: CGFloat = 6
    static let timeWidth: CGFloat = 44
    static let starSpace: CGFloat = 20

    /// Style the label separately from its time and words, including any display-only marker.
    static func attributed(_ document: LibraryTranscriptDocument) -> NSAttributedString {
        let d = document.text
        let out = NSMutableAttributedString(string: d.string)
        let s = SZTextStyle.transcript
        let extra = DocStyle.extra(s)
        let pad = rowPad, textX = pad + timeWidth + 10
        let line = { (starred: Bool) in DocStyle.paragraph { p in
            p.firstLineHeadIndent = pad
            p.headIndent = textX
            p.tailIndent = -(pad + (starred ? starSpace : 0))
            p.tabStops = [NSTextTab(textAlignment: .right, location: pad + timeWidth), NSTextTab(textAlignment: .left, location: textX)]
            p.lineSpacing = extra
            // lineSpacing already puts the line height's extra under every line.
            p.paragraphSpacingBefore = pad + extra / 2
            p.paragraphSpacing = pad - extra / 2 + rowGap
        } }
        let plain = line(false), starredStyle = line(true)
        out.addAttributes([.font: DocStyle.font(s.size), .foregroundColor: SZ.ns(SZ.label)],
                          range: NSRange(location: 0, length: out.length))
        for (index, p) in d.paragraphs.enumerated() {
            let r = NSRange(location: p.range.location, length: min(p.range.length + 1, d.length - p.range.location))
            out.addAttribute(.paragraphStyle, value: p.starred ? starredStyle : plain, range: r)
            guard let time = d.segment(containing: p.range.location), let start = p.textStart else { continue }
            out.addAttributes([.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                               .foregroundColor: SZ.ns(SZ.label3), .toolTip: document.utterances[index].source.title],
                              range: time.range)
            let speaker = document.lines[index].speaker
            let label = NSRange(NSMaxRange(time.range)..<(start - 1)) // through the colon, before the space
            out.addAttributes([.font: DocStyle.font(s.size, .semibold), .foregroundColor: SZ.ns(speaker.color),
                               .toolTip: speaker.recognitionTip], range: label)
            if speaker.kind == .automatic {
                out.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.union(.patternDot).rawValue,
                                 range: NSRange(location: label.location, length: speaker.name.utf16.count))
            }
        }
        return out
    }

    override func set(_ doc: TextDoc, _ text: NSAttributedString) {
        super.set(doc, text)
        let c = current
        current = nil
        current = c
        updateStarTips()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if changed { updateStarTips() }
    }

    /// "Marked as important" on hover over a star, as on the star of a row.
    private func updateStarTips() {
        for tag in starTips { removeToolTip(tag) }
        starTips = []
        for (i, p) in doc.paragraphs.enumerated() {
            guard p.starred, let base = firstBaseline(i) else { continue }
            let star = NSRect(x: bounds.width - Self.rowPad - 10, y: base - 10, width: 10, height: 10)
            starTips.append(addToolTip(star, owner: L("Отмечено как важное во время записи") as NSString, userData: nil))
        }
    }

    /// The playing paragraph's time turns accent (its row is drawn in drawBackground).
    private func markCurrent(old: Int?) {
        guard let lm = layoutManager else { return }
        for (p, on) in [(old, false), (current, true)] {
            guard let p, doc.paragraphs.indices.contains(p), let t = doc.segment(containing: doc.paragraphs[p].range.location),
                  t.segment.role == .time else { continue }
            if on {
                lm.addTemporaryAttribute(.foregroundColor, value: SZ.ns(SZ.accent), forCharacterRange: t.range)
            } else {
                lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: t.range)
            }
        }
        needsDisplay = true
    }

    /// Find: every match tinted, the current one in accent with white text.
    func highlight(_ found: [TranscriptFind.Match], current: TranscriptFind.Match?) {
        guard let lm = layoutManager else { return }
        let all = NSRange(location: 0, length: doc.length)
        lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
        lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        for m in found {
            guard let r = TranscriptText.range(of: m, lines: lines, in: doc) else { continue }
            let isCurrent = m == current
            lm.addTemporaryAttribute(.backgroundColor, value: isCurrent ? SZ.ns(SZ.accent) : SZ.ns(SZ.yellow).withAlphaComponent(0.45),
                                     forCharacterRange: r)
            if isCurrent { lm.addTemporaryAttribute(.foregroundColor, value: NSColor.white, forCharacterRange: r) }
        }
        let c = self.current
        self.current = nil
        self.current = c
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        let rects = paragraphRects
        for (i, p) in doc.paragraphs.enumerated() {
            guard rects.indices.contains(i) else { continue }
            let row = NSRect(x: 0, y: rects[i].minY, width: bounds.width, height: rects[i].height - Self.rowGap)
            guard row.intersects(rect) else { continue }
            let shape = NSBezierPath(roundedRect: row, xRadius: SZ.radiusControl, yRadius: SZ.radiusControl)
            if i == current {
                SZ.ns(SZ.accentRow).setFill()
                shape.fill()
                NSGraphicsContext.saveGraphicsState()
                shape.addClip()
                SZ.ns(SZ.accent).setFill()
                NSRect(x: row.minX, y: row.minY, width: 2, height: row.height).fill()
                NSGraphicsContext.restoreGraphicsState()
            } else if p.starred {
                SZ.ns(SZ.starRow).setFill()
                shape.fill()
            }
        }
    }

    /// The stars, above the selection highlight.
    override func draw(_ dirty: NSRect) {
        super.draw(dirty)
        let rects = paragraphRects
        for (i, p) in doc.paragraphs.enumerated() {
            guard p.starred, rects.indices.contains(i), rects[i].intersects(dirty),
                  let base = firstBaseline(i) else { continue }
            drawSymbol("star.fill", size: 10, color: SZ.ns(SZ.yellow),
                       in: NSRect(x: bounds.width - Self.rowPad - 10, y: base - 10, width: 10, height: 10))
        }
    }

    // MARK: Click to play

    override func mouseDown(with e: NSEvent) {
        pendingPlay?.cancel()
        pendingPlay = nil
        let down = convert(e.locationInWindow, from: nil)
        super.mouseDown(with: e)  // tracks the selection until the mouse goes up
        guard canPlay, let window else { return }
        let up = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let modified = !e.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty
        guard ClickToPlay.plays(clickCount: e.clickCount, modified: modified, moved: Double(hypot(up.x - down.x, up.y - down.y)),
                                selectionLength: selectedRange().length),
              let n = paragraph(at: down) else { return }
        // Wait out the double-click interval: a second click selects a word instead.
        let work = DispatchWorkItem { [weak self] in self?.onPlay(n, down) }
        pendingPlay = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }
}
