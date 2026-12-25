import XCTest
@testable import Sozvon
@testable import SozvonCore

final class LibraryVoiceAssignmentTests: XCTestCase {
    func testModesKeepIndependentDraftsAndNeverApplyCalendarResultsAutomatically() {
        let first = LibraryVoice(id: UUID(), name: nil, mergedInto: nil)
        let second = LibraryVoice(id: UUID(), name: nil, mergedInto: nil)
        let named = LibraryVoice(id: UUID(), name: "Saved", mergedInto: nil)
        let voices = [first, second, named]
        var draft = LibraryVoiceAssignmentDraft()
        XCTAssertFalse(draft.wantsSample)
        draft.mode = .new
        draft.names[.new] = " \n "
        XCTAssertNil(draft.choice(in: voices))
        draft.names[.new] = " Typed name "
        draft.includeSample = true
        XCTAssertEqual(draft.choice(in: voices), .new("Typed name"))

        draft.mode = .existing
        draft.selectedVoice = first.id
        XCTAssertTrue(draft.hasDiscardedNames(in: voices))
        XCTAssertEqual(draft.choice(in: voices), .existing(first.id, name: nil))
        draft.names[.unnamed(first.id)] = "First"
        draft.selectedVoice = second.id
        draft.names[.unnamed(second.id)] = "Second"
        draft.offerCalendarNames([
            .init(name: "Myself", isMe: true), .init(name: "  Attendee "),
            .init(name: "Attendee"), .init(name: "  ")
        ])
        XCTAssertEqual(draft.calendarNames, ["Attendee"])
        XCTAssertEqual(draft.choice(in: voices), .existing(second.id, name: "Second"))
        draft.selectedVoice = first.id
        XCTAssertEqual(draft.choice(in: voices), .existing(first.id, name: "First"))

        draft.selectedVoice = named.id
        XCTAssertNil(draft.nameField(in: voices))
        XCTAssertEqual(draft.choice(in: voices), .existing(named.id, name: nil))
        draft.mode = .unknown
        XCTAssertEqual(draft.choice(in: voices), .unknown)
        XCTAssertFalse(draft.wantsSample)
        XCTAssertTrue(draft.hasDiscardedNames(in: voices))
        draft.mode = .new
        XCTAssertEqual(draft.choice(in: voices), .new("Typed name"))
    }

    @MainActor
    func testIdentityFailureAndSampleOptOutDoNotStartTheWorker() async {
        let submission = LibraryVoiceAssignmentSubmission()
        let voice = UUID()
        var closed = false
        submission.save(.new("Ada"), includeSample: true) { _ in
            throw Failure.identity
        } addSample: { _, _ in
            XCTFail("Sample started after identity failure")
        } close: { closed = true }
        XCTAssertEqual(submission.phase, .editing)
        XCTAssertEqual(submission.error, "identity failed")
        XCTAssertFalse(closed)

        submission.save(.existing(voice, name: nil), includeSample: false) { _ in voice } addSample: { _, _ in
            XCTFail("An unchecked box must not start a worker")
        } close: { closed = true }
        XCTAssertEqual(submission.phase, .finished)
        XCTAssertTrue(closed)

        let remove = LibraryVoiceAssignmentSubmission()
        remove.save(.unknown, includeSample: true) { _ in nil } addSample: { _, _ in
            XCTFail("There is no person to attach a sample to")
        } close: {}
        XCTAssertEqual(remove.phase, .finished)
    }

    @MainActor
    func testSynchronousAndAsynchronousSampleErrorsRetryOnlyTheSavedIdentity() async throws {
        let submission = LibraryVoiceAssignmentSubmission()
        let savedVoice = UUID()
        var writes = 0
        var requests: [UUID] = []
        var closed = false
        var pending: LibraryVoiceAssignmentSubmission.SampleCompletion?
        func submit() {
            submission.save(.new("Ada"), includeSample: true) { _ in
                writes += 1
                return savedVoice
            } addSample: { voice, complete in
                requests.append(voice)
                if requests.count == 1 { throw Failure.sample }
                pending = complete
            } close: { closed = true }
        }

        submit()
        XCTAssertEqual(submission.phase, .sampleFailed(savedVoice))
        XCTAssertEqual(submission.error, "sample failed")
        XCTAssertFalse(closed)
        submit()
        submit()
        XCTAssertEqual(submission.phase, .addingSample(savedVoice))
        XCTAssertEqual(requests, [savedVoice, savedVoice], "no double submission")
        try XCTUnwrap(pending)(.failure(Failure.sample))
        XCTAssertEqual(submission.phase, .sampleFailed(savedVoice))
        XCTAssertFalse(closed)
        submit()
        try XCTUnwrap(pending)(.success(()))
        XCTAssertEqual(writes, 1, "retry must not re-create or re-link the person")
        XCTAssertEqual(requests, [savedVoice, savedVoice, savedVoice])
        XCTAssertEqual(submission.phase, .finished)
        XCTAssertTrue(closed)
    }

    private enum Failure: LocalizedError {
        case identity, sample
        var errorDescription: String? { self == .identity ? "identity failed" : "sample failed" }
    }
}
