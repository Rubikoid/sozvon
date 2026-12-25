import XCTest
@testable import SozvonCore

final class LibraryPipelineTests: XCTestCase {
    private func newCall() throws -> (CallLibrary, UUID) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let library = try CallLibrary(root: root)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let capture = try library.makeCapture()
        for source in AudioSource.allCases {
            try Data([0, 1, 2]).write(to: capture.directory.appendingPathComponent(source.fileName))
        }
        try library.saveStopped(capture, startedAt: Date(),
                                audio: AudioTimes(micStart: 0, systemStart: 0, micSeconds: 12, systemSeconds: 12))
        return (library, capture.id)
    }

    private func finish(_ library: CallLibrary, expected: LibraryStep, result: SpeechResult = SpeechResult()) throws {
        let job = try XCTUnwrap(library.claimNextStep())
        XCTAssertEqual(job.step, expected)
        XCTAssertTrue(try library.finish(job, result: result, model: "fixture", revision: "1"))
    }

    func testDraftStaysIdleUntilConfirmationAndFreezesContext() throws {
        let (library, id) = try newCall()
        XCTAssertNil(try library.claimNextStep())
        XCTAssertNil(try library.recognitionContext(for: id))
        var draft = LibraryCallContext()
        var project = LibraryProject()
        project.title = "Project"
        project.vocabulary.substitutions = "done=finished"
        try library.saveProject(project)
        draft.project = project.id
        draft.topic = "Topic"
        draft.terms = "Term"
        try library.saveDraft(draft, for: id)
        let reopened = try CallLibrary(root: library.root)
        try reopened.resumeInterruptedJobs()
        XCTAssertNil(try reopened.claimNextStep())
        XCTAssertEqual(try reopened.pipeline(for: id)?.steps, [])
        XCTAssertEqual(try reopened.pipeline(for: id)?.context, draft)
        try reopened.saveVocabulary(LibraryVocabulary(terms: "Shared"))
        XCTAssertTrue(try reopened.confirm(draft, for: id))
        XCTAssertFalse(try reopened.confirm(LibraryCallContext(), for: id))
        try reopened.saveVocabulary(LibraryVocabulary(terms: "Later"))
        XCTAssertEqual(try reopened.recognitionContext(for: id)?.common.terms, "Shared")
        try finish(reopened, expected: .prepare)
        try finish(reopened, expected: .diarize)
        try finish(reopened, expected: .words, result: SpeechResult(words: [
            SpeechWord(source: .mic, start: 1, end: 2, text: "done")
        ]))
        try finish(reopened, expected: .echo)
        try finish(reopened, expected: .voices)
        XCTAssertEqual(try CallLibrary(root: library.root).transcript(for: id)?.words.map(\.text), ["finished"])
        XCTAssertNil(try reopened.claimNextStep())
    }

    func testOlderDraftDoesNotBlockConfirmedCall() throws {
        let (library, draft) = try newCall()
        let next = try library.makeCapture()
        try library.saveStopped(next, startedAt: Date().addingTimeInterval(60), audio: AudioTimes())
        try library.confirm(LibraryCallContext(), for: next.id)
        XCTAssertEqual(try library.claimNextStep()?.call, next.id)
        XCTAssertEqual(try library.pipeline(for: draft)?.steps, [])
    }

    func testSkipClearsLegacyDraftResultsAndRejectsLateDiarization() throws {
        let (library, id) = try newCall()
        try library.confirm(LibraryCallContext(), for: id)
        try finish(library, expected: .prepare)
        let job = try XCTUnwrap(library.claimNextStep())
        // Older builds started diarization while the call was still a draft.
        try library.database.execute("UPDATE call_processing SET decision = 'draft', confirmed = NULL")
        try library.resumeInterruptedJobs()
        XCTAssertNil(try library.claimNextStep())
        try library.skip(id)
        let restarted = try CallLibrary(root: library.root)
        try restarted.resumeInterruptedJobs()
        XCTAssertFalse(try restarted.finish(job, result: SpeechResult(), model: "test", revision: "1"))
        XCTAssertNil(try restarted.claimNextStep())
        XCTAssertEqual(try restarted.pipeline(for: id)?.decision, .skipped)
        XCTAssertEqual(try restarted.pipeline(for: id)?.steps, [])
        XCTAssertNil(try restarted.transcript(for: id))
        XCTAssertEqual(try restarted.calls().map(\.id), [id])
    }

    func testRestartAndPartialTextRetryReusesWords() throws {
        let (library, id) = try newCall()
        try library.confirm(LibraryCallContext(), for: id)
        try finish(library, expected: .prepare)
        let stale = try XCTUnwrap(library.claimNextStep())
        let reopened = try CallLibrary(root: library.root)
        try reopened.resumeInterruptedJobs()
        let diarize = try XCTUnwrap(reopened.claimNextStep())
        XCTAssertEqual(diarize.step, .diarize)
        XCTAssertNotEqual(diarize.lease, stale.lease)
        XCTAssertFalse(try reopened.finish(stale, result: SpeechResult(), model: "test", revision: "1"))
        try reopened.finish(diarize, result: nil, model: nil, revision: nil, failure: "Decode failed")
        let raw = SpeechResult(words: [.init(source: .system, start: 2.25, end: 2.51, text: "да")])
        try finish(reopened, expected: .words, result: raw)
        try finish(reopened, expected: .echo)
        XCTAssertEqual(try reopened.transcript(for: id)?.partial, true)
        XCTAssertEqual(try reopened.transcript(for: id)?.words.first?.speaker, nil)
        try reopened.retry(.diarize, for: id)
        try finish(reopened, expected: .diarize, result: SpeechResult(intervals: [
            .init(source: .system, start: 2.1, end: 2.7, label: "B")
        ]))
        let updated = try XCTUnwrap(reopened.transcript(for: id))
        XCTAssertEqual(updated.words.first?.speaker, updated.speakers.first)
        XCTAssertNotNil(updated.words.first?.speaker)
        XCTAssertEqual(try reopened.stageResult(.words, for: id), raw)
        try finish(reopened, expected: .voices)
        XCTAssertNil(try reopened.claimNextStep())
    }

    func testAlignmentAndWordAttributionPrecedeUtteranceGrouping() throws {
        let raw = SpeechResult(words: [
            .init(source: .system, start: 0.02, end: 0.3, text: "Я"),
            .init(source: .system, start: 0.33, end: 0.55, text: "закончил"),
            .init(source: .system, start: 0.61, end: 0.8, text: "да"),
            .init(source: .mic, start: 1, end: 1.2, text: "да"),
        ], intervals: [
            .init(source: .system, start: 0, end: 0.55, label: "A"),
            .init(source: .system, start: 0.61, end: 0.83, label: "B"),
        ])
        let aligned = try raw.aligned(offsets: [.system: 1.25, .mic: 0])
        let view = LibraryTranscript(raw: aligned.words, intervals: aligned.intervals,
                                     replacements: [.init(from: "да", to: "ок")], partial: false)
        XCTAssertEqual(view.utterances.map { $0.speaker }, ["me", "A", "B"])
        XCTAssertEqual(view.words.map(\.text), ["ок", "Я", "закончил", "ок"])
        XCTAssertEqual(view.activeWords(at: 1.65), [1])
        XCTAssertEqual(view.activeWords(at: 1.85), [])
        XCTAssertEqual(view.activeWords(at: 1.90), [2])
        let broken = SpeechResult(words: [.init(source: .mic, start: 0.2, end: 0.1, text: "да")])
        XCTAssertThrowsError(try broken.aligned(offsets: [.mic: 0.1]))
        XCTAssertThrowsError(try raw.aligned(offsets: [.mic: 0.1]))
    }
}
