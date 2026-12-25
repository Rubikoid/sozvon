import XCTest
@testable import SozvonCore

final class LibraryLifecycleTests: XCTestCase {
    private func temporaryLibrary(clock: @escaping () -> Date = Date.init) throws -> CallLibrary {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let library = try CallLibrary(root: root, clock: clock)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return library
    }

    private func start(_ library: CallLibrary, context: LibraryCallContext = LibraryCallContext(),
                       captureIncomplete: Bool = false) throws -> CallLibrary.Capture {
        let capture = try library.makeCapture()
        for track in AudioSource.allCases {
            try Data([12, 23, 32]).write(to: capture.directory.appendingPathComponent(track.fileName))
        }
        try library.saveStopped(capture, startedAt: Date(timeIntervalSince1970: 0),
                                audio: AudioTimes(micStart: 0, systemStart: 0, micSeconds: 12, systemSeconds: 12),
                                captureIncomplete: captureIncomplete)
        XCTAssertTrue(try library.confirm(context, for: capture.id))
        return capture
    }

    private func complete(_ library: CallLibrary, _ step: LibraryStep, output: SpeechResult = SpeechResult(),
                          issue: String? = nil) throws {
        let job = try XCTUnwrap(library.claimNextStep())
        XCTAssertEqual(step, job.step)
        XCTAssertTrue(try library.finish(job, result: issue == nil ? output : nil, model: "fixture", revision: "test", failure: issue))
    }

    private func readyCall(_ library: CallLibrary, topic: String = "", askSummary: Bool = false,
                           project: UUID? = nil, captureIncomplete: Bool = false) throws -> CallLibrary.Capture {
        var input = LibraryCallContext()
        input.topic = topic
        input.summarize = askSummary
        input.project = project
        let call = try start(library, context: input, captureIncomplete: captureIncomplete)
        try complete(library, .prepare)
        try complete(library, .diarize, output: SpeechResult(intervals: [
            .init(source: .system, start: 1, end: 3, label: "A")
        ]))
        try complete(library, .words, output: SpeechResult(words: [
            .init(source: .system, start: 1, end: 1.5, text: "yes"),
            .init(source: .system, start: 1.55, end: 2, text: "yes")
        ]))
        try complete(library, .echo)
        try complete(library, .voices)
        return call
    }

    private func primarySpeaker(_ library: CallLibrary, call: UUID) throws -> String {
        try XCTUnwrap(library.transcript(for: call)?.speakers.first)
    }

    func testReprocessAndFailedASRLeaveOldVersionThenCarryUniqueCorrection() throws {
        let library = try temporaryLibrary()
        let call = try readyCall(library, topic: "Demo")
        let old = try XCTUnwrap(library.transcript(for: call.id))
        let oldVersion = try XCTUnwrap(library.versions(of: call.id).first)
        try library.revise(.text("really"), words: [1], at: old.revision, of: call.id)
        let edited = try XCTUnwrap(library.transcript(for: call.id))
        XCTAssertEqual(edited.words.map(\.text), ["yes", "really"])
        XCTAssertThrowsError(try library.revise(.text("stale"), words: [0], at: old.revision, of: call.id))
        XCTAssertEqual(try library.search("really").map(\.id), [call.id])
        XCTAssertEqual(try library.stageResult(.words, for: call.id)?.words.map(\.text), ["yes", "yes"])

        var input = LibraryCallContext()
        input.model = WhisperModel.gigaamV4.rawValue
        XCTAssertTrue(try library.reprocess(input, for: call.id))
        try complete(library, .words, issue: "Model unavailable")
        XCTAssertEqual(try library.transcript(for: call.id), edited)
        try library.retry(.words, for: call.id)
        try complete(library, .words, output: SpeechResult(words: [
            .init(source: .system, start: 1, end: 1.50, text: "yes"),
            .init(source: .system, start: 1.54, end: 2.01, text: "YES!")
        ]))
        try complete(library, .echo)
        try complete(library, .voices)
        XCTAssertEqual(try library.versions(of: call.id).count, 2)
        XCTAssertEqual(try library.transcript(for: call.id)?.words.map(\.text), ["yes", "really"])
        try library.useVersion(oldVersion.id, of: call.id)
        XCTAssertEqual(try library.transcript(for: call.id), edited)
    }

    func testOverlapAndAmbiguousWordDoNotInventThirdSpeaker() {
        let intervals: [SpeakerInterval] = [
            .init(source: .system, start: 0, end: 1.0, label: "A"),
            .init(source: .system, start: 0.7, end: 1.2, label: "B")
        ]
        let words: [SpeechWord] = [
            .init(source: .system, start: 0.3, end: 0.65, text: "first"),
            .init(source: .system, start: 0.8, end: 0.9, text: "yes"),
            .init(source: .system, start: 0.94, end: 1.19, text: "last")
        ]
        let view = LibraryTranscript(raw: words, intervals: intervals, replacements: [], partial: false,
                                     embeddings: ["A": [1, 0], "B": [1, 0]])
        XCTAssertEqual(view.speakers, ["A", "B"], "simultaneous groups cannot be joined by similarity")
        XCTAssertEqual(view.words[1].candidates, ["A", "B"])
        XCTAssertEqual(view.activeWords(at: 0.88), [1])
        XCTAssertEqual(view.review.filter { $0.reason == .speaker }.count, 1)
    }

    func testIndependentEdgesRejoinOneFrameFragmentAndKeepOverlapUncertain() {
        let raw: [SpeechWord] = [
            .init(source: .system, start: 8.4, end: 8.6, text: "edge"),
            .init(source: .system, start: 9.3, end: 9.4, text: "mixed"),
            .init(source: .system, start: 10.1, end: 10.3, text: "edge")
        ]
        func result(collision: Double, vectors: [[Double]]) -> LibraryTranscript {
            let turns: [SpeakerInterval] = [
                .init(source: .system, start: 0, end: 2, label: "A"),
                .init(source: .system, start: 3, end: 5, label: "B"),
                .init(source: .system, start: 8, end: 11, label: "fragment"),
                .init(source: .system, start: 9 - collision, end: 9, label: "A"),
                .init(source: .system, start: 9, end: 10, label: "B")
            ]
            return LibraryTranscript(raw: raw, intervals: turns, replacements: [], partial: false,
                                     embeddings: ["A": [1, 0], "B": [0, 1]], replies: ["fragment": vectors])
        }
        let agreed = result(collision: 0.017, vectors: [[0.9, 0.1], [0.8, 0.15]])
        XCTAssertEqual(agreed.words.map(\.speaker), ["A", nil, "A"])
        XCTAssertEqual(agreed.words[1].candidates, ["A", "B"])
        XCTAssertEqual(result(collision: 0.04, vectors: [[0.9, 0.1], [0.8, 0.15]]).words[0].speaker, "fragment")
        XCTAssertEqual(result(collision: 0.017, vectors: [[0.9, 0.1], [0.15, 0.8]]).words[0].speaker, "fragment")
        XCTAssertEqual(result(collision: 0.017, vectors: [[0.9, 0.1]]).words[0].speaker, "fragment")
    }

    func testVoiceIDsRenameAliasUndoAndHistoricalManualChoice() throws {
        let library = try temporaryLibrary()
        var firstProject = LibraryProject()
        firstProject.title = "First"
        var secondProject = LibraryProject()
        secondProject.title = "Second"
        try library.saveProject(firstProject)
        try library.saveProject(secondProject)
        let first = try readyCall(library, project: firstProject.id)
        let second = try readyCall(library, project: secondProject.id)
        let firstSpeaker = try primarySpeaker(library, call: first.id)
        let secondSpeaker = try primarySpeaker(library, call: second.id)
        let x = try library.createVoice(name: "Namesake")
        let y = try library.createVoice(name: "Namesake")
        let clipFile = library.root.appendingPathComponent("reference.m4a")
        try Data([1, 2, 3]).write(to: clipFile)
        let clip = LibraryVoiceClip(source: .system, start: 1, end: 3, file: clipFile)
        let sample = LibraryVoicePrint(model: "speaker@1", values: [1, 0, 0], seconds: 2)
        try library.addVoiceSample(LibraryVoiceSample(voice: x, call: first.id, clips: [clip], fingerprint: sample))
        try library.setVoice(x, for: firstSpeaker, in: first.id)
        try library.saveFingerprint(sample, for: secondSpeaker, in: second.id)
        try library.reconsiderVoice(sample, for: secondSpeaker, in: second.id)
        XCTAssertEqual(try library.voiceLinks(in: second.id).first?.voice, x, "project-independent match")
        let automatic = try library.speakerIdentity(for: secondSpeaker, in: second.id)
        XCTAssertEqual(automatic.voice, x)
        XCTAssertFalse(automatic.confirmed, "preselect the automatic link without confirming it")
        XCTAssertEqual(try library.voiceSamples(for: x).count, 1)
        try library.setVoice(y, for: secondSpeaker, in: second.id)
        try library.reconsiderVoice(sample, for: secondSpeaker, in: second.id)
        XCTAssertEqual(try library.voiceLinks(in: second.id).first?.voice, y)
        try library.renameVoice(x, name: "Different")
        XCTAssertEqual(try library.voiceNames(in: first.id)[firstSpeaker], "Different")
        XCTAssertEqual(try library.voiceNames(in: second.id)[secondSpeaker], "Namesake")
        try library.mergeVoice(x, into: y)
        let reopened = try CallLibrary(root: library.root)
        XCTAssertEqual(try reopened.voiceNames(in: first.id)[firstSpeaker], "Namesake")
        XCTAssertEqual(try reopened.voiceSamples(for: y).count, 1)
        try reopened.undoVoiceMerge(x)
        XCTAssertEqual(try reopened.voiceNames(in: first.id)[firstSpeaker], "Different")
        XCTAssertEqual(try reopened.voiceSamples(for: y).count, 0)
        XCTAssertEqual(try reopened.voiceSamples(for: x).first?.clips.first?.file, clipFile)
    }

    func testDeleteVoicePreservesHistoryTasksAndOtherCandidates() throws {
        let library = try temporaryLibrary()
        let a = try library.createVoice(name: "Ada")
        let b = try library.createVoice(name: "Ada")
        let first = try readyCall(library)
        let second = try readyCall(library)
        let third = try readyCall(library)
        let speaker = try primarySpeaker(library, call: first.id)
        let other = try primarySpeaker(library, call: second.id)
        let undecided = try primarySpeaker(library, call: third.id)
        let x = LibraryVoicePrint(model: "fixture", values: [1, 0], seconds: 12)
        let y = LibraryVoicePrint(model: "fixture", values: [0, 1], seconds: 12)
        let original = first.directory.appendingPathComponent("system.m4a")
        let clip = LibraryVoiceClip(source: .system, start: 0, end: 1, file: original)
        try library.addVoiceSample(.init(voice: a, call: first.id, clips: [clip], fingerprint: x))
        try library.addVoiceSample(.init(voice: b, call: first.id, clips: [clip], fingerprint: y))
        try library.setVoice(a, for: speaker, in: first.id)
        try library.reconsiderVoice(x, for: other, in: second.id)
        try library.reconsiderVoice(.init(model: "fixture", values: [1, 1], seconds: 10), for: undecided, in: third.id)
        XCTAssertEqual(Set(try library.suggestedVoices(for: undecided, in: third.id)), [a, b])
        let transcript = try XCTUnwrap(library.transcript(for: first.id))
        let request = try XCTUnwrap(library.beginSummary(for: first.id))
        let tasks: [LibrarySummaryPayload.Action] = [
            .init(text: "Call", citations: [0], due: nil, status: .open, owner: .init(kind: .speaker, speaker: speaker, name: nil)),
            .init(text: "Send", citations: [0], due: nil, status: .open, owner: .init(kind: .mentioned, speaker: nil, name: "Ada"))
        ]
        try library.saveSummary(.init(overview: "Test", decisions: [], tasks: tasks, questions: []), for: request)
        let summary = try XCTUnwrap(library.summary(for: first.id))
        try library.identifyMention(task: 1, in: summary, as: a)
        try library.changeTaskStatus(.done, task: 1, in: summary)
        XCTAssertEqual(try library.commitments(voice: a).count, 2)
        try library.updateAudioReadiness()
        XCTAssertNotNil(try library.retention(for: second.id)?.readySince)

        let deletion = try library.voiceDeletion(for: XCTUnwrap(library.voices().first { $0.id == a }))
        XCTAssertEqual(deletion.callCount, 2)
        XCTAssertEqual(deletion.sampleCount, 1)
        try library.deleteVoice(deletion)
        let reopened = try CallLibrary(root: library.root)
        XCTAssertTrue(try reopened.voiceLinks().isEmpty)
        XCTAssertEqual(try reopened.voices().map(\.id), [b])
        XCTAssertEqual(try reopened.voiceSamples().map(\.voice), [b])
        XCTAssertEqual(try reopened.suggestedVoices(for: undecided, in: third.id), [b])
        XCTAssertEqual(try reopened.transcript(for: first.id), transcript)
        XCTAssertEqual(try reopened.summary(for: first.id), summary)
        XCTAssertEqual(try reopened.commitments().map(\.status), [.open, .done])
        XCTAssertEqual(try reopened.commitments().map(\.voice), [nil, nil])
        XCTAssertNil(try reopened.retention(for: second.id)?.readySince)
        XCTAssertFalse(try reopened.needsAutomaticSample(x, for: other, in: second.id))
        try reopened.reconsiderVoice(y, for: other, in: second.id)
        XCTAssertTrue(try reopened.voiceLinks().isEmpty)
        try reopened.setVoice(b, for: other, in: second.id)
        XCTAssertEqual(try reopened.voiceLinks().first?.voice, b)
        try reopened.deleteVoice(reopened.voiceDeletion(for: XCTUnwrap(reopened.voices().first)))
        XCTAssertTrue(try reopened.transcriptVoices(in: third.id).suggested.isEmpty)
        XCTAssertTrue(try reopened.tracks(for: first.id).allSatisfy(\.available))
        XCTAssertTrue(try reopened.database.rows("PRAGMA foreign_key_check") { _ in true }.isEmpty)
    }

    func testDeleteVoiceRejectsMergedAndStaleProfiles() throws {
        let library = try temporaryLibrary()
        let a = try library.createVoice()
        let b = try library.createVoice()
        let c = try library.createVoice()
        let voice = try XCTUnwrap(library.voices().first { $0.id == a })
        let original = try library.voiceDeletion(for: voice)
        try library.mergeVoice(a, into: b)
        try library.mergeVoice(b, into: c)
        XCTAssertThrowsError(try library.deleteVoice(original))
        for item in try library.voices() { XCTAssertThrowsError(try library.voiceDeletion(for: item)) }
        XCTAssertEqual(try library.canonicalVoice(a), c)
        try library.undoVoiceMerge(a)
        let call = try readyCall(library)
        try library.setVoice(a, for: primarySpeaker(library, call: call.id), in: call.id)
        XCTAssertThrowsError(try library.deleteVoice(original))
        let linked = try library.voiceDeletion(for: voice)
        try library.renameVoice(a, name: "Changed")
        XCTAssertThrowsError(try library.deleteVoice(linked))
        XCTAssertEqual(try library.voiceLinks().first?.voice, a)
        XCTAssertEqual(try library.voices().count, 3)
    }

    func testDeleteVoiceCleansOnlyUnsharedExportedClipsAfterCommit() throws {
        let library = try temporaryLibrary()
        let a = try library.createVoice()
        let b = try library.createVoice()
        let call = try readyCall(library)
        let speaker = try primarySpeaker(library, call: call.id)
        try library.setVoice(a, for: speaker, in: call.id)
        let directory = library.root.appendingPathComponent("voice-samples").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let clips = try ["0.m4a", "1.m4a", "unrelated.m4a"].map { name in
            let file = directory.appendingPathComponent(name)
            try Data([1]).write(to: file)
            return LibraryVoiceClip(source: .system, start: 0, end: 1, file: file)
        }
        let print = LibraryVoicePrint(model: "fixture", values: [1, 0], seconds: 1)
        try library.addVoiceSample(.init(voice: a, call: call.id, clips: clips, fingerprint: print))
        try library.addVoiceSample(.init(voice: b, call: call.id, clips: [clips[1]], fingerprint: print))
        let deletion = try library.voiceDeletion(for: XCTUnwrap(library.voices().first { $0.id == a }))
        try library.database.execute("""
            CREATE TRIGGER fail_delete BEFORE DELETE ON voice_ids BEGIN SELECT RAISE(FAIL, 'fail'); END
            """)
        XCTAssertThrowsError(try library.deleteVoice(deletion))
        XCTAssertEqual(try library.voiceDeletion(for: deletion.voice), deletion)
        XCTAssertTrue(clips.allSatisfy { FileManager.default.fileExists(atPath: $0.file.path) })
        try library.database.execute("DROP TRIGGER fail_delete")
        try library.deleteVoice(deletion)
        XCTAssertEqual(clips.map { FileManager.default.fileExists(atPath: $0.file.path) }, [false, true, true])
    }

    func testDeleteVoiceDoesNotFollowReplacedClipIntoRecording() throws {
        let library = try temporaryLibrary()
        let id = try library.createVoice()
        let call = try readyCall(library)
        let directory = library.root.appendingPathComponent("voice-samples").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("0.m4a")
        try Data([1]).write(to: file)
        let clip = LibraryVoiceClip(source: .system, start: 0, end: 1, file: file)
        try library.addVoiceSample(.init(voice: id, call: call.id, clips: [clip],
                                        fingerprint: .init(model: "fixture", values: [1, 0], seconds: 1)))
        let deletion = try library.voiceDeletion(for: XCTUnwrap(library.voices().first))
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: call.directory.appendingPathComponent("system.m4a"))
        XCTAssertThrowsError(try library.deleteVoice(deletion)) { error in
            XCTAssertTrue(error.localizedDescription.contains(file.path))
        }
        XCTAssertTrue(try library.voices().isEmpty, "cleanup reports its failure after the transaction")
        XCTAssertTrue(try library.tracks(for: call.id).allSatisfy(\.available))
    }

    func testIdentifySpeakerUsesStableVoiceAndLeavesOtherLinksInPlace() throws {
        let library = try temporaryLibrary()
        let first = try readyCall(library)
        let second = try readyCall(library)
        let speaker = try primarySpeaker(library, call: first.id)
        let other = try primarySpeaker(library, call: second.id)
        let named = try library.createVoice(name: "Ada")
        let unnamed = try library.createVoice()
        try library.setVoice(unnamed, for: other, in: second.id)

        var identity = try library.speakerIdentity(for: speaker, in: first.id)
        XCTAssertEqual(try library.identifySpeaker(.existing(named, name: nil), from: identity), named)
        identity = try library.speakerIdentity(for: speaker, in: first.id)
        XCTAssertTrue(identity.confirmed)
        XCTAssertEqual(identity.voice, named)
        XCTAssertThrowsError(try library.identifySpeaker(.existing(named, name: "Rename"), from: identity))
        XCTAssertEqual(try library.voiceNames(in: first.id)[speaker], "Ada")

        XCTAssertEqual(try library.identifySpeaker(.existing(unnamed, name: "  Bea  "), from: identity), unnamed)
        XCTAssertEqual(try library.voiceNames(in: first.id)[speaker], "Bea")
        XCTAssertEqual(try library.voiceNames(in: second.id)[other], "Bea")
        XCTAssertEqual(try library.voices().count, 2)
        XCTAssertTrue(try library.voiceSamples().isEmpty)

        let current = try library.speakerIdentity(for: speaker, in: first.id)
        XCTAssertNil(try library.identifySpeaker(.unknown, from: current))
        XCTAssertTrue(try library.voiceLinks(in: first.id).isEmpty)
        XCTAssertEqual(try library.voiceLinks(in: second.id).first?.voice, unnamed)
    }

    func testIdentityRollsBackNameAndNewVoiceOnLinkFailureAndRejectsStaleDraft() throws {
        let library = try temporaryLibrary()
        let call = try readyCall(library)
        let speaker = try primarySpeaker(library, call: call.id)
        let unnamed = try library.createVoice()
        let original = try library.speakerIdentity(for: speaker, in: call.id)
        try library.database.execute("""
            CREATE TRIGGER fault_before_voice_link BEFORE INSERT ON voice_links
            BEGIN SELECT RAISE(FAIL, 'fault before link'); END
            """)
        XCTAssertThrowsError(try library.identifySpeaker(.new("New"), from: original))
        XCTAssertThrowsError(try library.identifySpeaker(.existing(unnamed, name: "Given name"), from: original))
        XCTAssertEqual(try library.voices().map(\.id), [unnamed])
        XCTAssertNil(try library.voices().first?.name)
        XCTAssertTrue(try library.voiceLinks(in: call.id).isEmpty)
        try library.database.execute("DROP TRIGGER fault_before_voice_link")

        XCTAssertThrowsError(try library.identifySpeaker(.new("   \n"), from: original))
        let saved = try XCTUnwrap(library.identifySpeaker(.new(" New "), from: original))
        XCTAssertEqual(try library.voiceNames(in: call.id)[speaker], "New")
        XCTAssertThrowsError(try library.identifySpeaker(.new("Stale"), from: original))
        XCTAssertEqual(try library.voiceLinks(in: call.id).first?.voice, saved)
        XCTAssertEqual(try library.voices().count, 2)
        let current = try library.speakerIdentity(for: speaker, in: call.id)
        try library.renameVoice(unnamed, name: "Named elsewhere")
        XCTAssertThrowsError(try library.identifySpeaker(.existing(unnamed, name: "Stale name"), from: current))
        XCTAssertEqual(try library.voices().first(where: { $0.id == unnamed })?.name, "Named elsewhere")
        XCTAssertEqual(try library.voiceLinks(in: call.id).first?.voice, saved)
    }

    func testManualSampleChecksActiveSpeakerRevisionAndConfirmedIdentityAtCommit() throws {
        let library = try temporaryLibrary()
        let call = try readyCall(library)
        let speaker = try primarySpeaker(library, call: call.id)
        let identity = try library.speakerIdentity(for: speaker, in: call.id)
        let voice = try XCTUnwrap(library.identifySpeaker(.new("Ada"), from: identity))
        let file = library.root.appendingPathComponent("reference.m4a")
        let clip = LibraryVoiceClip(source: .system, start: 1, end: 3, file: file)
        let print = LibraryVoicePrint(model: "fixture", values: [1, 0], seconds: 2)
        let sample = LibraryVoiceSample(voice: voice, call: call.id, clips: [clip], fingerprint: print)
        XCTAssertThrowsError(try library.addVoiceSample(sample, for: speaker, at: identity.revision), "missing clip")
        XCTAssertEqual(try library.voiceLinks(in: call.id).first?.voice, voice)
        XCTAssertTrue(try library.voiceSamples().isEmpty)

        try Data([1]).write(to: file)
        try library.revise(.text("still yes"), words: [0], at: identity.revision, of: call.id)
        XCTAssertThrowsError(try library.addVoiceSample(sample, for: speaker, at: identity.revision), "old text")
        XCTAssertThrowsError(try library.identifySpeaker(.unknown, from: identity))
        let updated = try library.speakerIdentity(for: speaker, in: call.id)
        _ = try library.identifySpeaker(.unknown, from: updated)
        XCTAssertThrowsError(try library.addVoiceSample(sample, for: speaker, at: updated.revision), "unlinked while exporting")
        let unlinked = try library.speakerIdentity(for: speaker, in: call.id)
        _ = try library.identifySpeaker(.existing(voice, name: nil), from: unlinked)
        try library.addVoiceSample(sample, for: speaker, at: updated.revision)
        XCTAssertEqual(try library.voiceSamples().map(\.id), [sample.id])
        let different = try library.createVoice(name: "Different person")
        try library.mergeVoice(voice, into: different)
        let afterMerge = try library.speakerIdentity(for: speaker, in: call.id)
        XCTAssertEqual(afterMerge.voice, different, "preselect the canonical ID of a link")
        XCTAssertThrowsError(try library.checkVoiceSampleTarget(voice, for: speaker, in: call.id, at: updated.revision))
        _ = try library.identifySpeaker(.unknown, from: afterMerge)
        try library.reconsiderVoice(print, for: speaker, in: call.id)
        XCTAssertTrue(try library.voiceLinks(in: call.id).isEmpty, "respect the explicit removal")
    }

    func testValidationAndLateSummaryKeepHistoricalCitation() throws {
        let library = try temporaryLibrary()
        let call = try readyCall(library, askSummary: true)
        let before = try XCTUnwrap(library.beginSummary(for: call.id))
        let project = LibraryProject()
        try library.saveProject(project)
        try library.changeProject(project.id, for: call.id)
        let after = try XCTUnwrap(library.beginSummary(for: call.id))
        let speaker = try primarySpeaker(library, call: call.id)
        let answer = #"{"overview":"New","decisions":[{"text":"Decide","citations":[0]}],"tasks":[{"text":"Do it","citations":[0],"due":"2026-12-18","status":"open","owner":{"kind":"speaker","speaker":"\#(speaker)"}}],"questions":[]}"#
        let latest = try LibrarySummaryPayload.validated(answer, for: after)
        XCTAssertThrowsError(try LibrarySummaryPayload.validated(answer.replacingOccurrences(of: "[0]", with: "[900]"), for: after))
        XCTAssertThrowsError(try LibrarySummaryPayload.validated(answer.replacingOccurrences(of: "\"\(speaker)\"", with: "\"other\""), for: after))
        XCTAssertThrowsError(try LibrarySummaryPayload.validated("Not JSON", for: after))
        try library.saveSummary(latest, for: after)
        try library.saveSummary(try LibrarySummaryPayload.validated(answer.replacingOccurrences(of: "New", with: "Old"), for: before), for: before)
        XCTAssertEqual(try library.summary(for: call.id)?.payload.overview, "New")
        let original = try XCTUnwrap(library.transcript(for: call.id))
        try library.revise(.text("updated"), words: [0], at: original.revision, of: call.id)
        XCTAssertEqual(try library.summary(for: call.id)?.stale, true)
        XCTAssertEqual(try library.historicalTranscript(for: after), original)
        try library.changeProject(nil, for: call.id)
        XCTAssertEqual(try library.summary(for: call.id)?.stale, true)
        let voice = try library.createVoice()
        try library.setVoice(voice, for: speaker, in: call.id)
        XCTAssertEqual(try library.commitments(voice: voice).count, 0)
        XCTAssertEqual(try library.commitments(voice: voice, includeStale: true).count, 1)
    }

    func testLateSummaryUsesItsOwnInputsInEitherAnswerOrder() throws {
        for answerOldFirst in [true, false] {
            let library = try temporaryLibrary()
            let call = try readyCall(library)
            let older = try XCTUnwrap(library.beginSummary(for: call.id))
            let project = LibraryProject()
            try library.saveProject(project)
            try library.changeProject(project.id, for: call.id)
            let newer = try XCTUnwrap(library.beginSummary(for: call.id))
            for input in answerOldFirst ? [older, newer] : [newer, older] {
                try library.saveSummary(.init(overview: input.id.uuidString, decisions: [], tasks: [], questions: []), for: input)
            }
            XCTAssertEqual(try library.summary(for: call.id)?.input, newer)
            try library.changeProject(nil, for: call.id)
            let original = try XCTUnwrap(library.summary(for: call.id))
            XCTAssertEqual(original.input, older)
            XCTAssertFalse(original.stale)
            let retry = try XCTUnwrap(library.beginSummary(for: call.id))
            try library.failSummary(retry, reason: "network failed")
            XCTAssertEqual(try library.summary(for: call.id), original)
            let text = try XCTUnwrap(library.transcript(for: call.id))
            try library.revise(.text("edited"), words: [0], at: text.revision, of: call.id)
            try FileManager.default.removeItem(at: call.directory)
            XCTAssertEqual(try library.historicalTranscript(for: older), text)
            XCTAssertEqual(try library.summary(for: call.id)?.stale, true)
        }
    }

    func testAutomaticSummarySurvivesExitBeforeRequestAndReportsDisabledCodex() throws {
        let library = try temporaryLibrary()
        let call = try readyCall(library, askSummary: true)
        let reopened = try CallLibrary(root: library.root)
        XCTAssertEqual(try reopened.pendingAutomaticSummaries(), [call.id])
        XCTAssertNil(try reopened.summaryState(for: call.id))
        XCTAssertNotNil(try reopened.beginSummary(for: call.id, unavailableReason: "Codex disabled"))
        let again = try CallLibrary(root: library.root)
        XCTAssertTrue(try again.pendingAutomaticSummaries().isEmpty)
        XCTAssertEqual(try again.summaryState(for: call.id), .init(running: false, failure: "Codex disabled"))
        XCTAssertEqual(try again.transcript(for: call.id)?.words.map(\.text), ["yes", "yes"])
        let retry = try XCTUnwrap(again.beginSummary(for: call.id))
        try again.interruptSummaries()
        try again.saveSummary(.init(overview: "Late", decisions: [], tasks: [], questions: []), for: retry)
        XCTAssertNil(try again.summary(for: call.id))
        XCTAssertEqual(try again.summaryState(for: call.id)?.running, false)
    }

    func testSummaryRetriesOnlyOneResponseValidationError() async throws {
        let input = LibrarySummaryInput(id: UUID(), call: UUID(), version: UUID(), revision: UUID(), project: nil,
                                        projectTitle: nil, projectContext: nil, topic: "", language: "auto",
                                        speakers: ["A"], utterances: [
                                            .init(id: 0, speaker: nil, candidates: ["A", "B"], attribution: "disputed", text: "will do"),
                                            .init(id: 1, speaker: "A", candidates: [], attribution: "possible_echo", text: "will do"),
                                            .init(id: 2, speaker: "A", candidates: [], attribution: "speaker", text: "by tomorrow"),
                                        ])
        let valid = #"{"overview":"Call","decisions":[],"tasks":[{"text":"do it","citations":[0,2],"due":"2026-12-18","status":"open","owner":{"kind":"speaker","speaker":"A"}}],"questions":[]}"#
        XCTAssertThrowsError(try LibrarySummaryPayload.validated(valid.replacingOccurrences(of: "[0,2]", with: "[1]"), for: input))
        XCTAssertThrowsError(try LibrarySummaryPayload.validated(valid.replacingOccurrences(of: "[0,2]", with: "[0]"), for: input))
        XCTAssertThrowsError(try LibrarySummaryPayload.validated(valid.replacingOccurrences(of: "2026-12-18", with: "2026-02-30"), for: input))
        var prompts: [String] = []
        let result = try await LibrarySummaryPayload.generate(for: input) { prompt in
            prompts.append(prompt)
            return prompts.count == 1 ? "not JSON" : valid
        }
        XCTAssertEqual(result.tasks.first?.citations, [0, 2])
        XCTAssertEqual(prompts.count, 2)
        XCTAssertTrue(prompts[0].contains("\"attribution\":\"disputed\""))
        XCTAssertTrue(prompts[0].contains("\"attribution\":\"possible_echo\""))
        XCTAssertTrue(prompts[1].contains("Correct the response validation error"))
        var attempts = 0
        do {
            _ = try await LibrarySummaryPayload.generate(for: input) { _ in attempts += 1; return "bad" }
            XCTFail("A second invalid response must fail")
        } catch is LibrarySummaryPayload.Validation {
            XCTAssertEqual(attempts, 2)
        }
        attempts = 0
        do {
            _ = try await LibrarySummaryPayload.generate(for: input) { _ in attempts += 1; throw URLError(.notConnectedToInternet) }
            XCTFail("Transport failure must propagate")
        } catch is URLError {
            XCTAssertEqual(attempts, 1)
        }
    }

    func testNotesAndSearchTargetsFollowTheSelectedTextAndVoice() throws {
        let library = try temporaryLibrary()
        var project = LibraryProject()
        project.title = "Project Orchid"
        try library.saveProject(project)
        let call = try readyCall(library, topic: "Standup", project: project.id)
        let local = try library.addNote("personal reminder", to: call.id)
        let added = try XCTUnwrap(LibraryMCP.call("add_note", arguments: ["call_id": call.id.uuidString, "text": "remote note"],
                                                 library: library) as? [String: String])
        XCTAssertEqual(added["author"], "mcp")
        let remote = try XCTUnwrap(added["id"].flatMap(UUID.init(uuidString:)))
        let reopened = try CallLibrary(root: library.root)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: try reopened.notes(in: call.id).map { ($0.id, $0.author) }),
                       [local.id: .local, remote: .mcp])
        let requested = try XCTUnwrap(library.beginSummary(for: call.id))
        try library.saveSummary(.init(overview: "agreed schedule", decisions: [], tasks: [], questions: []), for: requested)

        let original = try library.searchIndex()
        XCTAssertEqual(original.search("Orchid").first?.projectTitle, project.title)
        XCTAssertEqual(original.search("Orchid").first?.target, .catalogue)
        XCTAssertEqual(original.search("yes").first?.target, .speech(1))
        XCTAssertEqual(original.search("remote").first?.target, .note(remote))
        XCTAssertEqual(original.search("agreed").first?.target, .summary)
        XCTAssertTrue(try library.searchIndex(includeText: false).search("yes").isEmpty)
        let speaker = try primarySpeaker(library, call: call.id)
        let voice = try library.createVoice(name: "Ada")
        try library.setVoice(voice, for: speaker, in: call.id)
        XCTAssertEqual(try library.search("Ada").first?.target, .speech(1))
        try library.renameVoice(voice, name: "Bea")
        XCTAssertTrue(try library.search("Ada").isEmpty)
        XCTAssertEqual(try library.search("Bea").first?.target, .speech(1))
        let text = try XCTUnwrap(library.transcript(for: call.id))
        try library.revise(.text("distinct phrase"), words: [0], at: text.revision, of: call.id)
        XCTAssertEqual(try library.search("distinct").first?.target, .speech(1))
        XCTAssertEqual(try library.search("agreed").first?.staleSummary, true)
        XCTAssertEqual(original.search("distinct").count, 0)

        let unanswered = try library.makeCapture()
        try library.saveStopped(unanswered, startedAt: Date(timeIntervalSince1970: 86_400), audio: AudioTimes())
        let sidebar = try LibraryCallList(library: library, includeText: true)
        XCTAssertEqual(sidebar.rows(query: "", project: nil).map(\.status), [.draft, .transcript])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let labels = CallDays.Labels(today: "today", yesterday: "yesterday", undated: "undated") { _ in "older" }
        let days = CallDays.group(sidebar.rows(query: "", project: nil), date: { $0.call.startedAt },
                                  now: Date(timeIntervalSince1970: 86_400), calendar: calendar, labels: labels)
        XCTAssertEqual(days.map(\.0), ["today", "yesterday"])
        XCTAssertEqual(days.map { $0.1.map(\.id) }, [[unanswered.id], [call.id]])
        let row = try XCTUnwrap(sidebar.rows(query: "", project: project.id).first)
        XCTAssertEqual(row.id, call.id)
        XCTAssertEqual(row.title, "Standup")
        XCTAssertEqual(row.projectTitle, project.title)
        XCTAssertTrue(row.staleSummary)
        XCTAssertEqual(sidebar.rows(query: "distinct", project: project.id).first?.target, .speech(1))
        XCTAssertEqual(sidebar.rows(query: "remote", project: project.id).first?.target, .note(remote))
        XCTAssertTrue(sidebar.rows(query: "distinct", project: UUID()).isEmpty)
    }

    func testSummaryMarkdownAndCallExportShareSectionsAndEditedTaskStatus() throws {
        let library = try temporaryLibrary()
        let call = try readyCall(library, topic: "Standup")
        let input = try XCTUnwrap(library.beginSummary(for: call.id))
        let owner = LibrarySummaryPayload.Action.Owner(kind: .unknown, speaker: nil, name: nil)
        try library.saveSummary(.init(
            overview: "Release plan",
            decisions: [.init(text: "Ship Friday", citations: [0])],
            tasks: [
                .init(text: "Prepare build", citations: [0], due: nil, status: .open, owner: owner),
                .init(text: "Run checks", citations: [0], due: nil, status: .open, owner: owner)
            ],
            questions: ["Who deploys?", "When?"]
        ), for: input)
        let summary = try XCTUnwrap(library.summary(for: call.id))
        try library.changeTaskStatus(.done, task: 0, in: summary)

        let copied = try library.markdown(for: summary)
        XCTAssertEqual(copied, """
            ## \(L("Саммари"))

            Release plan

            ### \(L("Решения"))

            - Ship Friday

            ### \(L("Задачи"))

            - [x] Prepare build
            - [ ] Run checks

            ### \(L("Открытые вопросы"))

            - Who deploys?
            - When?
            """)
        let exported = try library.markdown(for: call.id)
        XCTAssertTrue(exported.hasPrefix("# Standup\n\n\(copied)\n\n## \(L("Расшифровка"))\n"))
    }

    func testSummaryMarkdownOmitsEmptySections() throws {
        let library = try temporaryLibrary()
        let call = try readyCall(library)
        let input = try XCTUnwrap(library.beginSummary(for: call.id))
        try library.saveSummary(.init(overview: "Brief", decisions: [], tasks: [], questions: []), for: input)
        let summary = try XCTUnwrap(library.summary(for: call.id))
        XCTAssertEqual(try library.markdown(for: summary), "## \(L("Саммари"))\n\nBrief")
        XCTAssertFalse(try library.markdown(for: call.id).contains(L("Открытые вопросы")))
    }

    func testMentionDoesNotAutoLinkAndEditsMatchBothMCPViews() throws {
        let library = try temporaryLibrary()
        let call = try readyCall(library)
        let voice = try library.createVoice(name: "Ada")
        let input = try XCTUnwrap(library.beginSummary(for: call.id))
        let answer = #"{"overview":"Plan","decisions":[],"tasks":[{"text":"Follow up","citations":[0],"status":"open","owner":{"kind":"mentioned","name":"Ada"}}],"questions":[]}"#
        try library.saveSummary(try LibrarySummaryPayload.validated(answer, for: input), for: input)
        let summary = try XCTUnwrap(library.summary(for: call.id))
        XCTAssertNil(try library.commitments(in: summary).first?.voice)
        try library.identifyMention(task: 0, in: summary, as: voice)
        try library.changeTaskStatus(.done, task: 0, in: summary)
        XCTAssertEqual(try library.commitments(in: summary).first?.voice, voice)
        XCTAssertEqual(try library.commitments(in: summary).first?.status, .done)
        let callArgs = ["call_id": call.id.uuidString, "part": "both"]
        let taskArgs: [String: Any] = ["person": voice.uuidString, "include_done": true]
        func mcp(_ method: String, _ args: [String: Any]) throws -> [String: Any] {
            try XCTUnwrap(LibraryMCP.call(method, arguments: args, library: library) as? [String: Any])
        }
        func tasks(_ call: [String: Any]) throws -> [[String: Any]] {
            try XCTUnwrap((call["summary"] as? [String: Any])?["tasks"] as? [[String: Any]])
        }
        let get = try mcp("get_call", callArgs)
        let taskRow = try XCTUnwrap(tasks(get).first)
        XCTAssertEqual(taskRow["status"] as? String, "done")
        XCTAssertEqual(taskRow["voice_id"] as? String, voice.uuidString)
        XCTAssertEqual(taskRow["owner_kind"] as? String, "mentioned")
        let rows = try XCTUnwrap(try mcp("get_commitments", taskArgs)["current"] as? [[String: Any]])
        XCTAssertEqual(rows.map(NSDictionary.init), [NSDictionary(dictionary: taskRow)])
        let text = try XCTUnwrap(library.transcript(for: call.id))
        try library.revise(.text("changed"), words: [0], at: text.revision, of: call.id)
        let stale = try mcp("get_call", callArgs)
        XCTAssertEqual(try tasks(stale).first?["needs_review"] as? Bool, true)
        XCTAssertEqual(stale["summary_revision"] as? String, text.revision.uuidString)
        XCTAssertEqual((stale["summary_citation_times"] as? [String: Double])?["0"], 1)
        let staleRows = try XCTUnwrap(try mcp("get_commitments", taskArgs)["needs_review"] as? [[String: Any]])
        XCTAssertEqual(staleRows.map(NSDictionary.init), try tasks(stale).map(NSDictionary.init))
    }

    func testVoiceMergeRollsBackAndAmbiguousOrConcurrentGroupsStayUnlinked() throws {
        let library = try temporaryLibrary()
        let first = try readyCall(library)
        let a = try library.createVoice(name: "A")
        let b = try library.createVoice(name: "B")
        let file = library.root.appendingPathComponent("sample.m4a")
        try Data([1]).write(to: file)
        let clip = LibraryVoiceClip(source: .system, start: 1, end: 3, file: file)
        let fingerprint = LibraryVoicePrint(model: "v1", values: [1, 0], seconds: 2)
        for voice in [a, b] {
            try library.addVoiceSample(.init(voice: voice, call: first.id, clips: [clip], fingerprint: fingerprint))
        }
        let firstSpeaker = try primarySpeaker(library, call: first.id)
        try library.setVoice(a, for: firstSpeaker, in: first.id)
        try library.database.execute("""
            CREATE TRIGGER fault_after_merge AFTER UPDATE OF merged_into ON voice_ids
            WHEN NEW.merged_into IS NOT NULL BEGIN SELECT RAISE(FAIL, 'fault after redirect'); END
            """)
        XCTAssertThrowsError(try library.mergeVoice(a, into: b))
        XCTAssertEqual(try library.canonicalVoice(a), a)
        XCTAssertEqual(try library.voiceLinks(in: first.id).first?.voice, a)
        XCTAssertEqual(try library.voiceSamples(for: a).count, 1)
        try library.database.execute("DROP TRIGGER fault_after_merge")

        let ambiguous = try readyCall(library)
        let speaker = try primarySpeaker(library, call: ambiguous.id)
        try library.reconsiderVoice(fingerprint, for: speaker, in: ambiguous.id)
        XCTAssertTrue(try library.voiceLinks(in: ambiguous.id).isEmpty)
        XCTAssertEqual(Set(try library.suggestedVoices(for: speaker, in: ambiguous.id)), [a, b])
        let suggestion = try library.speakerIdentity(for: speaker, in: ambiguous.id)
        XCTAssertNil(suggestion.voice)
        XCTAssertFalse(suggestion.confirmed)
        XCTAssertEqual(Set(suggestion.suggestions), [a, b])
        try library.setVoice(b, for: speaker, in: ambiguous.id)
        try library.mergeVoice(b, into: a)
        try library.reconsiderVoice(fingerprint, for: speaker, in: ambiguous.id)
        XCTAssertEqual(try library.voiceLinks(in: ambiguous.id).first?.voice, b)
        XCTAssertEqual(try library.voiceLinks(in: ambiguous.id).first?.confirmed, true)

        let concurrent = try start(library)
        try complete(library, .prepare)
        try complete(library, .diarize, output: SpeechResult(intervals: [
            .init(source: .system, start: 0.5, end: 2, label: "A"), .init(source: .system, start: 1.5, end: 3, label: "B"),
        ]))
        try complete(library, .words, output: SpeechResult(words: [
            .init(source: .system, start: 1, end: 1.25, text: "first"),
            .init(source: .system, start: 2, end: 2.25, text: "second"),
        ]))
        try complete(library, .echo)
        try complete(library, .voices)
        let groups = try XCTUnwrap(library.transcript(for: concurrent.id)).speakers
        XCTAssertEqual(groups.count, 2)
        try library.database.transaction {
            try library.registerVoices(Dictionary(uniqueKeysWithValues: groups.map { ($0, fingerprint) }), clips: [:], in: concurrent.id)
        }
        let linked = try library.voiceLinks(in: concurrent.id)
        XCTAssertEqual(linked.map(\.voice), [a])
        let notLinked = try XCTUnwrap(groups.first { $0 != linked.first?.speaker })
        XCTAssertEqual(try library.suggestedVoices(for: notLinked, in: concurrent.id), [a])
    }

    func testDisconnectedAudioLeavesTextAndRetentionWaitsFromLastResolution() throws {
        let ready = Date(timeIntervalSince1970: 3_000_000)
        let library = try temporaryLibrary { ready }
        let call = try readyCall(library)
        try library.setRetentionDays(7)
        try library.updateAudioReadiness(now: ready - 10)
        XCTAssertNil(try library.retention(for: call.id)?.readySince)
        try library.setVoice(library.createVoice(), for: primarySpeaker(library, call: call.id), in: call.id)

        let mount = library.root.appendingPathComponent("other-volume")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try library.setAudioStorage(AudioStorageLocation(directory: mount))
        let transfer = try XCTUnwrap(library.makeTransfer(for: call.id))
        let copied = try transfer.copyTracks()
        try library.commitTransfer(transfer, copies: copied)
        for entry in copied {
            XCTAssertTrue(try CallLibrary.removeTransferredOriginal(entry))
            try library.markOriginalRemoved(entry, for: call.id)
        }
        try library.updateAudioReadiness(now: ready)
        XCTAssertEqual(try library.retention(for: call.id)?.readySince, ready)

        let now = ready + 7 * 86_400
        XCTAssertFalse(try library.removeExpiredAudio(for: call.id, now: now - 1))
        XCTAssertFalse(try library.removeExpiredAudio(for: call.id, now: now, busy: true))
        let elsewhere = mount.appendingPathExtension("offline")
        try FileManager.default.moveItem(at: mount, to: elsewhere)
        XCTAssertFalse(try library.removeExpiredAudio(for: call.id, now: now))
        XCTAssertNotNil(try library.retention(for: call.id)?.failure)
        XCTAssertNotNil(try library.transcript(for: call.id))
        try FileManager.default.moveItem(at: elsewhere, to: mount)
        XCTAssertTrue(try library.removeExpiredAudio(for: call.id, now: now))
        XCTAssertEqual(try library.retention(for: call.id)?.removedAt, now)
        XCTAssertTrue(try library.tracks(for: call.id).allSatisfy { !$0.available })
        XCTAssertNotNil(try library.transcript(for: call.id))
    }

    func testIncompleteCaptureKeepsPlayableAudioAfterConfirmationAndReopen() throws {
        let ready = Date(timeIntervalSince1970: 3_000_000)
        let library = try temporaryLibrary { ready }
        let complete = try readyCall(library)
        let partial = try readyCall(library, captureIncomplete: true)
        for call in [complete, partial] {
            try library.setVoice(library.createVoice(), for: primarySpeaker(library, call: call.id), in: call.id)
        }
        try library.setRetentionDays(7)
        let reopened = try CallLibrary(root: library.root)
        try reopened.updateAudioReadiness(now: ready)
        XCTAssertEqual(try reopened.retention(for: complete.id)?.readySince, ready)
        XCTAssertNil(try reopened.retention(for: partial.id)?.readySince)
        XCTAssertTrue(try reopened.removeExpiredAudio(for: complete.id, now: ready + 7 * 86_400))
        XCTAssertFalse(try reopened.removeExpiredAudio(for: partial.id, now: ready + 7 * 86_400))
        XCTAssertTrue(try reopened.tracks(for: partial.id).allSatisfy(\.available))
    }

    func testRetentionRetryNeverUnlinksSubstitutedObjectAndLeavesReferenceClip() throws {
        let now = Date(timeIntervalSince1970: 3_000_000)
        let library = try temporaryLibrary { now }
        let call = try readyCall(library)
        try library.setRetentionDays(7)
        let deadline = now + 7 * 86_400
        XCTAssertFalse(try library.removeExpiredAudio(for: call.id, now: deadline), "unlinked speaker blocks deletion")
        let voice = try library.createVoice()
        try library.setVoice(voice, for: primarySpeaker(library, call: call.id), in: call.id)
        let ref = library.root.appendingPathComponent("independent.m4a")
        try Data([1]).write(to: ref)
        try library.addVoiceSample(LibraryVoiceSample(voice: voice, call: call.id,
            clips: [.init(source: .system, start: 1, end: 3, file: ref)],
            fingerprint: .init(model: "test", values: [1], seconds: 2)))
        let system = call.directory.appendingPathComponent("system.m4a")
        let saved = call.directory.appendingPathComponent("hidden-original")
        try FileManager.default.moveItem(at: system, to: saved)
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: false)
        let stranger = system.appendingPathComponent("do not delete")
        try Data([8]).write(to: stranger)
        XCTAssertFalse(try library.removeExpiredAudio(for: call.id, now: deadline))
        XCTAssertNotNil(try library.retention(for: call.id)?.failure)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stranger.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: ref.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: call.directory.appendingPathComponent("mic.m4a").path))
        try FileManager.default.moveItem(at: system, to: call.directory.appendingPathComponent("substitute"))
        try FileManager.default.moveItem(at: saved, to: system)
        let reopened = try CallLibrary(root: library.root, clock: { deadline })
        XCTAssertTrue(try reopened.removeExpiredAudio(for: call.id, now: deadline))
        XCTAssertEqual(try reopened.retention(for: call.id)?.removedAt, deadline)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ref.path))
        XCTAssertEqual(try reopened.voiceSamples(for: voice).count, 1)
    }

    func testRetentionResetsInTheEditTransactionAndIgnoresLateSummary() throws {
        var now = Date(timeIntervalSince1970: 3_000_000)
        let library = try temporaryLibrary { now }
        let call = try readyCall(library, askSummary: true)
        try library.setVoice(library.createVoice(), for: primarySpeaker(library, call: call.id), in: call.id)
        let input = try XCTUnwrap(library.beginSummary(for: call.id))
        let text = #"{"overview":"Summary","decisions":[],"tasks":[],"questions":[]}"#
        try library.saveSummary(LibrarySummaryPayload.validated(text, for: input), for: input)
        XCTAssertEqual(try library.retention(for: call.id)?.readySince, now)
        now += 2 * 86_400
        let stale = try XCTUnwrap(library.beginSummary(for: call.id))
        let before = try XCTUnwrap(library.transcript(for: call.id))
        try library.revise(.text("Changed"), words: [0], at: before.revision, of: call.id)
        try library.saveSummary(LibrarySummaryPayload.validated(text, for: stale), for: stale)
        XCTAssertNil(try library.retention(for: call.id)?.readySince)
        XCTAssertEqual(try library.summary(for: call.id)?.stale, true)
        let corrected = try XCTUnwrap(library.beginSummary(for: call.id))
        now += 86_400
        try library.saveSummary(LibrarySummaryPayload.validated(text, for: corrected), for: corrected)
        XCTAssertEqual(try library.retention(for: call.id)?.readySince, now)
    }

    func testVocabularyMultiwordReplacementRetainsOriginalTimesAndWholeWordSafety() {
        let raw: [SpeechWord] = [
            .init(source: .mic, start: 0, end: 0.4, text: "new"),
            .init(source: .mic, start: 0.4, end: 0.8, text: "term,"),
            .init(source: .mic, start: 0.82, end: 1, text: "terminal")
        ]
        let view = LibraryTranscript(raw: raw, intervals: [], replacements: [
            .init(from: "new term", to: "actual"), .init(from: "term", to: "wrong")
        ], partial: false)
        XCTAssertEqual(view.words.map(\.text), ["actual,", "", "terminal"])
        XCTAssertEqual(view.words.map(\.speech), raw)
        XCTAssertEqual(view.activeWords(at: 0.6), [0])
    }

    func testAutomaticVoiceCreatesOneSampleThenReusesIdentityAndHonorsManualUnlink() throws {
        let library = try temporaryLibrary()
        let first = try readyCall(library)
        let second = try readyCall(library)
        let firstSpeaker = try primarySpeaker(library, call: first.id)
        let secondSpeaker = try primarySpeaker(library, call: second.id)
        let clipFile = library.root.appendingPathComponent("voice-sample.m4a")
        try Data([2, 4, 6]).write(to: clipFile)
        let clip = LibraryVoiceClip(source: .system, start: 0, end: 12, file: clipFile)
        let fingerprint = LibraryVoicePrint(model: "v1", values: [1, 0], seconds: 12)
        try library.database.transaction {
            try library.registerVoices([firstSpeaker: fingerprint], clips: [firstSpeaker: [clip]], in: first.id)
        }
        let voice = try XCTUnwrap(library.voiceLinks(in: first.id).first?.voice)
        XCTAssertNil(try library.voices().first?.name)
        try library.database.transaction {
            try library.registerVoices([secondSpeaker: fingerprint], clips: [secondSpeaker: [clip]], in: second.id)
            try library.registerVoices([secondSpeaker: fingerprint], clips: [secondSpeaker: [clip]], in: second.id)
        }
        XCTAssertEqual(try library.voiceLinks(in: second.id).first?.voice, voice)
        XCTAssertEqual(try library.voiceLinks(in: second.id).count, 1)
        XCTAssertEqual(try library.voiceSamples(for: voice).count, 1)
        try library.setVoice(nil, for: secondSpeaker, in: second.id)
        let reopened = try CallLibrary(root: library.root)
        try reopened.reconsiderVoice(fingerprint, for: secondSpeaker, in: second.id)
        XCTAssertTrue(try reopened.voiceLinks(in: second.id).isEmpty)
        XCTAssertTrue(try reopened.matchFingerprint(.init(model: "v2", values: [1, 0], seconds: 12)).plausible.isEmpty)
    }

    func testReassessmentSuggestsTheBetterVoiceWithoutReplacingAnExistingAutomaticLink() throws {
        let library = try temporaryLibrary()
        let firstProject = LibraryProject()
        let secondProject = LibraryProject()
        try library.saveProject(firstProject)
        try library.saveProject(secondProject)
        let references = try readyCall(library, project: firstProject.id)
        let oldCall = try readyCall(library, project: secondProject.id)
        let speaker = try primarySpeaker(library, call: oldCall.id)
        let current = try library.createVoice()
        let close = try library.createVoice()
        let better = try library.createVoice()
        let incompatible = try library.createVoice()
        let file = library.root.appendingPathComponent("independent-reference.m4a")
        try Data([1]).write(to: file)
        let clip = LibraryVoiceClip(source: .system, start: 0, end: 12, file: file)
        let observed = LibraryVoicePrint(model: "compatible", values: [1, 0], seconds: 12)
        let original = LibraryVoicePrint(model: "compatible", values: [0.7, 0.7], seconds: 12)
        try library.addVoiceSample(.init(voice: current, call: references.id, clips: [clip], fingerprint: original))
        try library.saveFingerprint(observed, for: speaker, in: oldCall.id)
        try library.reconsiderVoice(observed, for: speaker, in: oldCall.id)
        let linked = try library.voiceLinks(in: oldCall.id)
        XCTAssertEqual(linked.map(\.voice), [current])
        XCTAssertEqual(linked.map(\.confirmed), [false])

        let closePrint = LibraryVoicePrint(model: "compatible", values: [0.75, 0.66], seconds: 12)
        let otherModel = LibraryVoicePrint(model: "incompatible", values: observed.values, seconds: 12)
        try library.addVoiceSample(.init(voice: close, call: references.id, clips: [clip], fingerprint: closePrint))
        try library.addVoiceSample(.init(voice: incompatible, call: references.id, clips: [clip], fingerprint: otherModel))
        try library.reconsiderVoice(observed, for: speaker, in: oldCall.id)
        XCTAssertTrue(try library.suggestedVoices(for: speaker, in: oldCall.id).isEmpty)
        try library.addVoiceSample(.init(voice: better, call: references.id, clips: [clip], fingerprint: observed))
        try FileManager.default.moveItem(at: oldCall.directory, to: oldCall.directory.appendingPathExtension("offline"))

        let reopened = try CallLibrary(root: library.root)
        XCTAssertTrue(try reopened.tracks(for: oldCall.id).allSatisfy { !$0.available })
        let saved = try XCTUnwrap(reopened.fingerprints().first { $0.call == oldCall.id })
        for _ in 0..<2 {
            try reopened.reconsiderVoice(saved.print, for: saved.speaker, in: saved.call)
        }
        XCTAssertEqual(try reopened.suggestedVoices(for: speaker, in: oldCall.id), [better])
        XCTAssertEqual(try reopened.voiceLinks(in: oldCall.id), linked)
        XCTAssertEqual(try reopened.voiceSamples().count, 4)
    }

    func testVoiceWorkerResultCannotReplaceOrEnrolAfterManualChoice() throws {
        let library = try temporaryLibrary()
        let call = try start(library)
        try complete(library, .prepare)
        try complete(library, .diarize, output: SpeechResult(intervals: [
            .init(source: .system, start: 0, end: 12, label: "A")
        ]))
        try complete(library, .words, output: SpeechResult(words: [
            .init(source: .system, start: 1, end: 2, text: "test")
        ]))
        try complete(library, .echo)
        let job = try XCTUnwrap(library.claimNextStep())
        XCTAssertEqual(job.step, .voices)
        let text = try XCTUnwrap(library.transcript(for: call.id))
        let speaker = try XCTUnwrap(text.speakers.first)
        let fingerprint = LibraryVoicePrint(model: "fixture", values: [1, 0], seconds: 12)
        XCTAssertTrue(try library.needsAutomaticSample(fingerprint, for: speaker, in: call.id))
        var result = SpeechResult()
        result.fingerprints = [speaker: fingerprint]
        let file = library.root.appendingPathComponent("prepared-sample.m4a")
        try Data([2]).write(to: file)
        let samples = [speaker: [LibraryVoiceClip(source: .system, start: 0, end: 12, file: file)]]

        let manual = try library.createVoice(name: "Manual")
        try library.setVoice(manual, for: speaker, in: call.id)
        XCTAssertTrue(try library.finish(job, result: result, model: "fixture", revision: "1", voiceRevision: text.revision, samples: samples))
        XCTAssertFalse(try library.finish(job, result: result, model: "fixture", revision: "1", voiceRevision: text.revision, samples: samples))
        let links = try library.voiceLinks(in: call.id)
        XCTAssertEqual(links.map(\.voice), [manual])
        XCTAssertEqual(links.map(\.confirmed), [true])
        XCTAssertTrue(try library.voiceSamples().isEmpty)
        XCTAssertTrue(try library.fingerprints().isEmpty)
    }

    func testReferenceSpansExcludeMaskedAndDisputedEdgesButNotTheOtherTrack() {
        var text = LibraryTranscript(raw: [
            .init(source: .system, start: 1.5, end: 2.5, text: "disputed edge"),
            .init(source: .mic, start: 6, end: 7, text: "separate source"),
        ], intervals: [
            .init(source: .system, start: 0, end: 10, label: "A"),
            .init(source: .system, start: 2, end: 3, label: "B"),
        ], replacements: [], partial: false)
        text.words[0].speaker = nil
        text.words[0].candidates = ["A", "B"]

        let spans = text.sampleSpans(for: "A").sorted { $0.start < $1.start }
        XCTAssertEqual(spans, [
            VoiceSpeechSpan(source: .system, start: 0, end: 1.5),
            VoiceSpeechSpan(source: .system, start: 3, end: 10),
        ])
        XCTAssertTrue(text.sampleSpans(for: "B").isEmpty)
    }

    func testCarryDoesNotGiveJoinedNeighbouringWordsTheCorrectedSpeaker() throws {
        let library = try temporaryLibrary()
        let capture = try readyCall(library)
        let active = try XCTUnwrap(library.transcript(for: capture.id))
        try library.revise(.split, words: [1], at: active.revision, of: capture.id)
        XCTAssertTrue(try library.reprocess(LibraryCallContext(), for: capture.id))
        try complete(library, .words, output: SpeechResult(words: [
            .init(source: .system, start: 1, end: 2.05, text: "combined")
        ]))
        try complete(library, .echo)
        try complete(library, .voices)
        let replacement = try XCTUnwrap(library.transcript(for: capture.id))
        XCTAssertEqual(replacement.words.map(\.speaker), [active.speakers[0]])
        let pending = try XCTUnwrap(replacement.pendingCorrections.first)
        XCTAssertEqual(pending.correction.anchors.first?.speech.start, 1.55)
        try library.discardPendingCorrection(pending.id, at: replacement.revision, in: capture.id)
        XCTAssertEqual(try library.transcript(for: capture.id)?.pendingCorrections, [])
    }

    func testCarrySplitWordAuthorAndKeepMissingReplyPendingOnItsOwnTrack() throws {
        let library = try temporaryLibrary()
        let call = try start(library)
        try complete(library, .prepare)
        try complete(library, .diarize, output: SpeechResult(intervals: [
            .init(source: .system, start: 0, end: 4, label: "A"),
            .init(source: .system, start: 6, end: 8, label: "B"),
        ]))
        let firstReply = SpeechWord(source: .system, start: 2, end: 2.3, text: "да")
        let secondReply = SpeechWord(source: .system, start: 2.5, end: 2.8, text: "да")
        let micReply = SpeechWord(source: .mic, start: 2.5, end: 2.8, text: "да")
        let secondSpeaker = SpeechWord(source: .system, start: 6.2, end: 6.5, text: "другой")
        var echo = SpeechResult()
        echo.echoEvidence = [EchoMeasure(start: 2.5, end: 2.8, coherence: 0.1, delay: 0)]
        try complete(library, .words, output: SpeechResult(words: [
            .init(source: .system, start: 1, end: 1.6, text: "пожалуйста"),
            firstReply, secondReply, micReply, secondSpeaker,
        ]))
        try complete(library, .echo, output: echo)
        try complete(library, .voices)
        let original = try XCTUnwrap(library.transcript(for: call.id))
        let correctSpeaker = try XCTUnwrap(original.words.last?.speaker)
        let corrections: [(Int, SpeechCorrection)] = [
            (0, .speaker(correctSpeaker)), (2, .text("второй ответ")), (3, .text("микрофон")),
        ]
        for (id, correction) in corrections {
            let current = try XCTUnwrap(library.transcript(for: call.id))
            try library.revise(correction, words: [id], at: current.revision, of: call.id)
        }

        XCTAssertTrue(try library.reprocess(LibraryCallContext(), for: call.id))
        try complete(library, .words, output: SpeechResult(words: [
            .init(source: .system, start: 1.01, end: 1.25, text: "пожа"),
            .init(source: .system, start: 1.26, end: 1.59, text: "луйста"),
            firstReply, micReply, secondSpeaker,
        ]))
        try complete(library, .echo, output: echo)
        try complete(library, .voices)
        let active = try XCTUnwrap(library.transcript(for: call.id))
        XCTAssertEqual(active.words.map(\.text), ["пожа", "луйста", "да", "микрофон", "другой"])
        XCTAssertEqual(active.words.map(\.speaker),
                       [correctSpeaker, correctSpeaker, original.words[1].speaker, "me", correctSpeaker])
        let pending = try XCTUnwrap(active.pendingCorrections.first)
        XCTAssertEqual(active.pendingCorrections.count, 1)
        XCTAssertEqual(pending.correction.change, .text("второй ответ"))
        XCTAssertEqual(pending.correction.anchors.map(\.speech), [secondReply])
    }

    func testTransferRetriesASecondTrackConflictAndRecoversCleanupAfterCommit() throws {
        let library = try temporaryLibrary()
        let capture = try readyCall(library)
        let target = library.root.appendingPathComponent("other")
        let collision = target.appendingPathComponent(capture.id.uuidString).appendingPathComponent("system.m4a")
        let copiedMic = collision.deletingLastPathComponent().appendingPathComponent("mic.m4a")
        let originals = try library.tracks(for: capture.id)
        try FileManager.default.createDirectory(at: collision.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([99]).write(to: collision)
        try library.setAudioStorage(AudioStorageLocation(directory: target))
        let transfer = try XCTUnwrap(library.makeTransfer(for: capture.id))
        XCTAssertThrowsError(try transfer.copyTracks()) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteFileExists)
        }
        XCTAssertEqual(try library.tracks(for: capture.id).map { $0.url.deletingLastPathComponent() },
                       [capture.directory, capture.directory])
        XCTAssertEqual(try Data(contentsOf: collision), Data([99]))
        XCTAssertTrue(try library.tracks(for: capture.id).allSatisfy(\.available))
        XCTAssertEqual(try Data(contentsOf: copiedMic), Data([12, 23, 32]), "the first track copied before the second failed")
        let firstIdentity = LibraryAudioIdentity(copiedMic)
        XCTAssertNotNil(firstIdentity)

        try FileManager.default.moveItem(at: collision, to: collision.appendingPathExtension("interrupted"))
        let retry = try XCTUnwrap(library.makeTransfer(for: capture.id))
        let copies = try retry.copyTracks()
        XCTAssertEqual(LibraryAudioIdentity(copiedMic), firstIdentity, "retry reuses the complete first copy")
        try library.commitTransfer(retry, copies: copies)

        let reopened = try CallLibrary(root: library.root)
        XCTAssertEqual(try reopened.calls().map(\.id), [capture.id])
        XCTAssertNil(try reopened.makeTransfer(for: capture.id))
        let receipts = try reopened.pendingOriginals(for: capture.id)
        XCTAssertEqual(receipts.sorted { $0.original.path < $1.original.path },
                       copies.sorted { $0.original.path < $1.original.path })
        XCTAssertTrue(originals.allSatisfy(\.available), "originals still exist after the database commit")
        XCTAssertTrue(try CallLibrary.removeTransferredOriginal(copies[0]))
        // Simulate exit after unlinking an original but before clearing its receipt.
        let recovered = try CallLibrary(root: library.root)
        for copy in try recovered.pendingOriginals(for: capture.id) {
            XCTAssertTrue(try CallLibrary.removeTransferredOriginal(copy))
            try recovered.markOriginalRemoved(copy, for: capture.id)
        }
        XCTAssertTrue(try recovered.pendingOriginals(for: capture.id).isEmpty)
        XCTAssertEqual(try recovered.calls().map(\.id), [capture.id])
        XCTAssertTrue(try recovered.tracks(for: capture.id).allSatisfy(\.available))
        XCTAssertTrue(originals.allSatisfy { !$0.available })
    }

    func testTransferWaitsForTheConfiguredFolderRatherThanUsingAReplacement() throws {
        let library = try temporaryLibrary()
        let call = try readyCall(library)
        let mount = library.root.appendingPathComponent("recording-disk")
        let away = library.root.appendingPathComponent("offline-original")
        let stranger = library.root.appendingPathComponent("other-disk")
        for directory in [mount, stranger] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        let destination = try AudioStorageLocation(directory: mount)
        try library.setAudioStorage(destination)
        try FileManager.default.moveItem(at: mount, to: away)
        try FileManager.default.moveItem(at: stranger, to: mount)
        XCTAssertFalse(try XCTUnwrap(library.audioStorage()).available)
        XCTAssertNil(try library.makeTransfer(for: call.id))
        XCTAssertTrue(try library.tracks(for: call.id).allSatisfy(\.available))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: mount.path).isEmpty)

        try FileManager.default.moveItem(at: mount, to: stranger)
        try FileManager.default.moveItem(at: away, to: mount)
        let transfer = try XCTUnwrap(library.makeTransfer(for: call.id))
        let copied = try transfer.copyTracks()
        let reopened = try CallLibrary(root: library.root)
        try reopened.commitTransfer(transfer, copies: copied)
        XCTAssertEqual(try reopened.calls().map(\.id), [call.id])
        XCTAssertEqual(try reopened.pendingOriginals(for: call.id).count, 2)
    }

    func testRediarizationFailureAndRenumberingKeepWordsAndManualVoice() throws {
        let library = try temporaryLibrary()
        let call = try readyCall(library)
        let original = try XCTUnwrap(library.versions(of: call.id).first)
        let speaker = try primarySpeaker(library, call: call.id)
        let voice = try library.createVoice(name: "Known")
        try library.setVoice(voice, for: speaker, in: call.id)
        XCTAssertTrue(try library.rediarize(call.id))
        try complete(library, .diarize, issue: "Failed")
        XCTAssertEqual(try library.versions(of: call.id), [original])
        try library.retry(.diarize, for: call.id)
        try complete(library, .diarize, output: SpeechResult(intervals: [
            .init(source: .system, start: 1, end: 3.04, label: "New number"),
            .init(source: .system, start: 4, end: 6, label: "A")
        ]))
        let selected = try XCTUnwrap(library.versions(of: call.id).first(where: \.active))
        XCTAssertEqual(selected.words, original.words)
        XCTAssertNotEqual(selected.diarization?.run, original.diarization?.run)
        let text = try XCTUnwrap(library.transcript(for: call.id))
        XCTAssertEqual(text.words.map(\.speaker), [speaker, speaker])
        XCTAssertEqual(try library.voiceNames(in: call.id)[speaker], "Known")
        XCTAssertNotEqual(text.speakers[1], speaker)
        XCTAssertNil(try library.voiceNames(in: call.id)[text.speakers[1]])
        try complete(library, .voices)
    }

    func testRediarizeUsesSelectedVersionInputsNotTheMostRecentASR() throws {
        let library = try temporaryLibrary()
        let call = try readyCall(library)
        let old = try XCTUnwrap(library.versions(of: call.id).first)
        var newContext = LibraryCallContext()
        newContext.model = WhisperModel.gigaamV4.rawValue
        XCTAssertTrue(try library.reprocess(newContext, for: call.id))
        try complete(library, .words, output: SpeechResult(words: [
            .init(source: .system, start: 1, end: 2, text: "new ASR")
        ]))
        try complete(library, .echo)
        try complete(library, .voices)
        let recent = try XCTUnwrap(library.versions(of: call.id).first(where: \.active))
        XCTAssertNotEqual(recent.echoRun, old.echoRun)
        try library.useVersion(old.id, of: call.id)
        XCTAssertTrue(try library.rediarize(call.id))
        try complete(library, .diarize, output: SpeechResult(intervals: [
            .init(source: .system, start: 1, end: 3, label: "A")
        ]))
        try complete(library, .voices)
        let active = try XCTUnwrap(library.versions(of: call.id).first(where: \.active))
        XCTAssertEqual(active.words, old.words)
        XCTAssertEqual(active.echoRun, old.echoRun)
        XCTAssertEqual(active.context.model, old.context.model)
        XCTAssertEqual(try library.transcript(for: call.id)?.words.map(\.text), ["yes", "yes"])
    }

    func testTrackLostWhileRerunningEchoDoesNotReplaceFullVersion() throws {
        let library = try temporaryLibrary()
        let call = try readyCall(library)
        let original = try XCTUnwrap(library.versions(of: call.id).first)
        XCTAssertTrue(try library.reprocess(LibraryCallContext(), for: call.id))
        try complete(library, .words, output: SpeechResult(words: [
            .init(source: .system, start: 1, end: 2, text: "new")
        ]))
        let echo = try XCTUnwrap(library.claimNextStep())
        XCTAssertEqual(echo.step, .echo)
        try FileManager.default.removeItem(at: call.directory.appendingPathComponent("mic.m4a"))
        XCTAssertTrue(try library.finish(echo, result: SpeechResult(), model: "echo", revision: "2"))
        XCTAssertEqual(try library.versions(of: call.id), [original])
        XCTAssertNil(try library.claimNextStep())
        XCTAssertFalse(try library.rediarize(call.id))
    }

    func testChangingProjectOrEditingDuringRunLeavesLateResultInHistoryOnly() throws {
        let library = try temporaryLibrary()
        let call = try readyCall(library)
        let old = try XCTUnwrap(library.versions(of: call.id).first)
        XCTAssertTrue(try library.rediarize(call.id))
        let job = try XCTUnwrap(library.claimNextStep())
        let project = LibraryProject()
        try library.saveProject(project)
        try library.changeProject(project.id, for: call.id)
        let transcript = try XCTUnwrap(library.transcript(for: call.id))
        try library.revise(.text("new manual edit"), words: [0], at: transcript.revision, of: call.id)
        let result = SpeechResult(intervals: [.init(source: .system, start: 1, end: 3, label: "changed")])
        XCTAssertTrue(try library.finish(job, result: result, model: "fixture", revision: "2"))
        XCTAssertNil(try library.claimNextStep(), "stale candidate must not register voices")
        XCTAssertEqual(try library.versions(of: call.id).count, 2)
        XCTAssertEqual(try library.versions(of: call.id).first(where: \.active)?.id, old.id)
        XCTAssertEqual(try library.pipeline(for: call.id)?.context.project, project.id)
        XCTAssertEqual(try library.transcript(for: call.id)?.words.first?.text, "new manual edit")
    }

    func testIncompatibleTextCorrectionStaysPendingAndEchoFailureKeepsFullVersion() throws {
        let library = try temporaryLibrary()
        let call = try readyCall(library)
        let previous = try XCTUnwrap(library.transcript(for: call.id))
        try library.revise(.text("Manual"), words: [1], at: previous.revision, of: call.id)
        let edited = try XCTUnwrap(library.transcript(for: call.id))
        XCTAssertTrue(try library.reprocess(LibraryCallContext(), for: call.id))
        try complete(library, .words, output: SpeechResult(words: [
            .init(source: .system, start: 1, end: 1.5, text: "yes"),
            .init(source: .system, start: 1.55, end: 2, text: "other")
        ]))
        try complete(library, .echo, issue: "Echo worker failed")
        XCTAssertEqual(try library.transcript(for: call.id), edited)
        try library.retry(.echo, for: call.id)
        try complete(library, .echo)
        XCTAssertEqual(try library.transcript(for: call.id)?.words.map(\.text), ["yes", "other"])
        XCTAssertEqual(try library.transcript(for: call.id)?.pendingCorrections.first?.correction.change, .text("Manual"))
    }

    func testLegacyPairCopiesOnlyAudioAndItsOffsets() throws {
        let library = try temporaryLibrary()
        let previous = library.root.appendingPathComponent("old-pair")
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        let start = Date(timeIntervalSince1970: 42)
        let audio = AudioTimes(micStart: 90.6, systemStart: 90, micSeconds: 8, systemSeconds: 10)
        let metadata: [String: Any] = ["created_at": ISO8601DateFormatter().string(from: start),
                                       "audio": audio.dictionary, "topic": "Legacy metadata"]
        try JSONSerialization.data(withJSONObject: metadata).write(to: previous.appendingPathComponent("call.json"))
        let legacyText = previous.appendingPathComponent("transcript.txt")
        try Data("Existing legacy text".utf8).write(to: legacyText)
        for source in AudioSource.allCases {
            try Data(repeating: source == .mic ? 1 : 2, count: 2048).write(to: previous.appendingPathComponent(source.fileName))
        }
        let new = try library.importCompatibleAudio(from: previous)
        XCTAssertEqual(try library.calls().first?.startedAt, start)
        XCTAssertEqual(try library.tracks(for: new).first?.offset ?? -1, 0.6, accuracy: 0.001)
        XCTAssertEqual(try library.pipeline(for: new)?.context.topic, "")
        XCTAssertNil(try library.transcript(for: new))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyText.path))
        XCTAssertEqual(try String(contentsOf: legacyText, encoding: .utf8), "Existing legacy text")
        XCTAssertTrue(try library.tracks(for: new).allSatisfy { $0.url.deletingLastPathComponent() != previous })
        try FileManager.default.removeItem(at: previous.appendingPathComponent("mic.m4a"))
        XCTAssertThrowsError(try library.importCompatibleAudio(from: previous))
        XCTAssertEqual(try library.calls().count, 1)
    }
}
