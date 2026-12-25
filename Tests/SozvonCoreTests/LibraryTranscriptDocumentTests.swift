import XCTest
@testable import SozvonCore

final class LibraryTranscriptDocumentTests: XCTestCase {
    func testSavingAnUnnamedVoiceDoesNotImplyAnAutomaticName() throws {
        let transcript = LibraryTranscript(raw: [
            .init(source: .system, start: 0, end: 1, text: "Привет"),
            .init(source: .mic, start: 1, end: 2, text: "Да")
        ], intervals: [.init(source: .system, start: 0, end: 1, label: "A")], replacements: [], partial: false)
        var voices = TranscriptVoices()
        voices.saved = ["A"]
        let document = LibraryTranscriptDocument(transcript, voices: voices, marks: [])
        let person = try XCTUnwrap(document.participants["A"])
        XCTAssertEqual(person.kind, .numbered(1))
        XCTAssertTrue(person.hasSample)
        XCTAssertTrue(person.marker.isEmpty)
        XCTAssertEqual(document.lines.map(\.speaker.kind), [.numbered(1), .me])
    }

    func testNamesakesAreStyledAndIdentifiedBySpeakerID() {
        let words = [0.2, 1.2, 2.2, 3.2].map {
            SpeechWord(source: .system, start: $0, end: $0 + 0.3, text: "да")
        }
        let turns = ["A", "B", "A", "C"].enumerated().map { i, speaker in
            SpeakerInterval(source: .system, start: Double(i), end: Double(i + 1), label: speaker)
        }
        let transcript = LibraryTranscript(raw: words, intervals: turns, replacements: [], partial: false)
        var voices = TranscriptVoices()
        voices.names = ["A": "Саша", "B": "Саша", "C": "Даша"]
        voices.saved = ["A"]
        voices.confirmed = ["B"]
        let document = LibraryTranscriptDocument(transcript, voices: voices, marks: [])
        let people = document.lines.map(\.speaker)
        XCTAssertEqual(people.map(\.name), ["Саша", "Саша", "Саша", "Даша"])
        XCTAssertEqual(people.map(\.kind), [.automatic, .confirmed, .automatic, .automatic])
        XCTAssertEqual(people.map(\.hasSample), [true, false, true, false])
        let choices = Dictionary(uniqueKeysWithValues: document.speakers.map { ($0.id, $0.name) })
        XCTAssertEqual(choices["A"], "Саша · " + transcript.label(forSpeaker: "A"))
        XCTAssertEqual(choices["B"], "Саша · " + transcript.label(forSpeaker: "B"))
        XCTAssertEqual(choices["C"], "Даша")
    }

    func testRepeatedWordsKeepTheirOwnUTF16RangesAndTracks() throws {
        let text = LibraryTranscript(raw: [
            .init(source: .system, start: 0.1, end: 0.2, text: "🧪"),
            .init(source: .system, start: 0.3, end: 0.5, text: "да"),
            .init(source: .mic, start: 0.6, end: 0.64, text: "да"),
            .init(source: .system, start: 0.6, end: 0.8, text: "да"),
            .init(source: .system, start: 0.9, end: 1, text: "⭐"),
        ], intervals: [.init(source: .system, start: 0, end: 1, label: "A")], replacements: [], partial: false)
        var voices = TranscriptVoices()
        voices.names = ["A": "Аня"]
        voices.saved = ["A"]
        let document = LibraryTranscriptDocument(text, voices: voices, marks: [0.3])
        let first = document.words[0][1]
        let second = document.words[0][2]
        let microphone = document.words[1][0]
        XCTAssertEqual(first.id, 1)
        XCTAssertEqual(second.id, 3)
        XCTAssertEqual(microphone.id, 2)
        XCTAssertEqual(document.word(at: second.range.location), second)
        XCTAssertEqual(document.word(at: microphone.range.location)?.source, .mic)
        XCTAssertNil(document.word(at: first.range.location - 1))
        XCTAssertEqual((document.text.string as NSString).substring(with: second.range), "да")
        XCTAssertEqual(document.text.copyText(NSRange(location: 0, length: document.text.length)),
                       "[0:00] Аня: 🧪 да да ⭐\n[0:00] Я: да")
        let crossing = NSRange(location: second.range.location, length: NSMaxRange(microphone.range) - second.range.location)
        XCTAssertEqual(document.ids(in: [crossing]), [2, 3, 4])
        XCTAssertTrue(document.text.copyText(crossing).hasPrefix("да ⭐\n[0:00] Я: да"))
        let matches = TranscriptFind.matches("Да", in: document.lines.map(\.text))
        XCTAssertEqual(matches.compactMap { TranscriptText.range(of: $0, lines: document.lines, in: document.text) },
                       [first.range, second.range, microphone.range])
        XCTAssertEqual(document.target(at: 0.6, source: .mic), 1)
        XCTAssertEqual(document.target(at: 0.6, source: .system), 0)
        XCTAssertEqual(Set(document.active(at: 0.61).words), [second.range, microphone.range])
        XCTAssertEqual(document.active(at: 0.7).line, 0, "the remaining system word, not the earlier-ended mic line")
    }

    func testEditedDisplayWordRetainsAllCoveredRawIDsWithoutTakingMicWord() throws {
        var transcript = LibraryTranscript(raw: [
            .init(source: .system, start: 1, end: 1.2, text: "было"),
            .init(source: .mic, start: 1.15, end: 1.2, text: "да"),
            .init(source: .system, start: 1.2, end: 1.5, text: "слово"),
        ], intervals: [.init(source: .system, start: 1, end: 2, label: "A")], replacements: [], partial: false)
        transcript.replaceText("стало", indices: [0, 2])
        let document = LibraryTranscriptDocument(transcript, voices: TranscriptVoices(), marks: [])
        let replacement = try XCTUnwrap(document.words.first?.first)
        XCTAssertEqual(document.words.map(\.count), [1, 1])
        XCTAssertEqual(document.ids(in: [replacement.range]), [0, 2])
        XCTAssertEqual(replacement.start, 1)
        XCTAssertEqual(replacement.end, 1.5)
        XCTAssertEqual(document.active(at: 1.3, source: .system).words, [replacement.range])
    }
}
