// Selectable transcript: the text one text view shows, what Copy puts on the clipboard, which
// paragraph a character belongs to, and when a click plays instead of selecting.

import XCTest
@testable import SozvonCore

final class TranscriptTextTests: XCTestCase {
    private let lines = [
        TranscriptLine(start: 3, speaker: .init(name: "Anna", kind: .confirmed), text: "Hi Sarah."),
        TranscriptLine(start: 72, speaker: .init(name: "Tom Baker", kind: .automatic), text: "Works for me."),
        TranscriptLine(start: 0, speaker: .init(name: "Speaker 2", kind: .numbered(2)), text: "Ёлка 🎄 тут"),
    ]

    private func doc() -> TextDoc {
        TranscriptText.build(lines, starredLines: [1])
    }

    func testBookmarksAreMetadataNotTranscriptText() {
        let d = doc()
        XCTAssertEqual(d.string, "\t0:03\tAnna: Hi Sarah.\n\t1:12\tTom Baker: Works for me.\n\t0:00\tSpeaker 2: Ёлка 🎄 тут")
        XCTAssertEqual(d.paragraphs.map(\.starred), [false, true, false])
    }

    func testCopyKeepsTheTranscriptFormat() {
        let d = doc()
        XCTAssertEqual(d.copyText(NSRange(location: 0, length: d.length)),
                       "[0:03] Anna: Hi Sarah.\n[1:12] Tom Baker: Works for me.\n[0:00] Speaker 2: Ёлка 🎄 тут")
    }

    func testCopyOfPartOfALineIsJustThoseWords() {
        let d = doc()
        let r = (d.string as NSString).range(of: "Sarah")
        XCTAssertEqual(d.copyText(r), "Sarah")
    }

    func testTimeTouchedBySelectionIsCopiedWhole() {
        let d = doc()
        // From the middle of "1:12" to the end of "Tom".
        let t = (d.string as NSString).range(of: "1:12")
        let tom = (d.string as NSString).range(of: "Tom")
        XCTAssertEqual(d.copyText(NSRange(location: t.location + 2, length: NSMaxRange(tom) - t.location - 2)), "[1:12] Tom")
    }

    func testSelectionAcrossParagraphs() {
        let d = doc()
        let from = (d.string as NSString).range(of: "Sarah").location
        let to = NSMaxRange((d.string as NSString).range(of: "Works"))
        XCTAssertEqual(d.copyText(NSRange(location: from, length: to - from)), "Sarah.\n[1:12] Tom Baker: Works")
    }

    func testParagraphOfACharacter() {
        let d = doc()
        let ns = d.string as NSString
        XCTAssertEqual(d.paragraph(at: 0), 0)
        XCTAssertEqual(d.paragraph(at: ns.range(of: "Hi").location), 0)
        XCTAssertEqual(d.paragraph(at: ns.range(of: "1:12").location), 1)
        XCTAssertEqual(d.paragraph(at: ns.range(of: "тут").location), 2)
        XCTAssertNil(d.paragraph(at: d.length + 5))
        XCTAssertEqual(d.paragraph(forLine: 1), 1)
        XCTAssertNil(d.paragraph(forLine: 7))
    }

    func testSegmentOfACharacter() {
        let d = doc()
        let at = (d.string as NSString).range(of: "1:12").location
        XCTAssertEqual(d.segment(containing: at)?.segment.role, .time)
        XCTAssertEqual(d.segment(containing: at)?.range, NSRange(location: at - 1, length: 6))
        XCTAssertNil(d.segment(containing: -1))
    }

    func testSuggestionNeverBecomesTranscriptTextOnCopy() throws {
        var sample = lines
        sample[2].speaker.hasSuggestions = true
        let d = TranscriptText.build(sample, starredLines: [])
        let marker = (d.string as NSString).range(of: "\u{202F}?")
        XCTAssertNotEqual(marker.location, NSNotFound)
        XCTAssertEqual(d.copyText(marker), "")
        XCTAssertEqual(d.copyText((d.string as NSString).range(of: "2\u{202F}?:")), "2:")
        XCTAssertEqual(d.copyText(NSRange(location: 0, length: d.length)),
                       doc().copyText(NSRange(location: 0, length: doc().length)))
        let found = try XCTUnwrap(TranscriptFind.matches("🎄", in: sample.map(\.text)).first)
        XCTAssertEqual(TranscriptText.range(of: found, lines: sample, in: d), (d.string as NSString).range(of: "🎄"))
    }

    func testFindMatchesMapToTheShownText() {
        let d = doc()
        let texts = lines.map(\.text)
        for (q, expect) in [("sarah", "Sarah"), ("елка", "Ёлка"), ("тут", "тут"), ("me", "me")] {
            let m = TranscriptFind.matches(q, in: texts)
            XCTAssertFalse(m.isEmpty, q)
            for match in m {
                let r = TranscriptText.range(of: match, lines: lines, in: d)
                XCTAssertEqual(r.map { (d.string as NSString).substring(with: $0) }, expect, q)
            }
        }
    }

    func testEmpty() {
        let d = TranscriptText.build([], starredLines: [])
        XCTAssertEqual(d.string, "")
        XCTAssertEqual(d.copyText(NSRange(location: 0, length: 0)), "")
        XCTAssertNil(d.paragraph(at: 0))
    }
}

final class ClickToPlayTests: XCTestCase {
    func testAPlainClickPlays() {
        XCTAssertTrue(ClickToPlay.plays(clickCount: 1, modified: false, moved: 0, selectionLength: 0))
        XCTAssertTrue(ClickToPlay.plays(clickCount: 1, modified: false, moved: 2, selectionLength: 0), "a hand trembles")
    }

    func testDragDoubleAndTripleClickSelectInstead() {
        XCTAssertFalse(ClickToPlay.plays(clickCount: 1, modified: false, moved: 30, selectionLength: 12))
        XCTAssertFalse(ClickToPlay.plays(clickCount: 1, modified: false, moved: 10, selectionLength: 0))
        XCTAssertFalse(ClickToPlay.plays(clickCount: 2, modified: false, moved: 0, selectionLength: 5))
        XCTAssertFalse(ClickToPlay.plays(clickCount: 3, modified: false, moved: 0, selectionLength: 40))
    }

    func testShiftOrCommandClickExtendsTheSelection() {
        XCTAssertFalse(ClickToPlay.plays(clickCount: 1, modified: true, moved: 0, selectionLength: 0))
    }

    func testAClickThatLeftASelectionDoesNotPlay() {
        XCTAssertFalse(ClickToPlay.plays(clickCount: 1, modified: false, moved: 0, selectionLength: 3))
    }
}
