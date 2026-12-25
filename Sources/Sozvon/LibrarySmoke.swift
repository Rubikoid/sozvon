import AppKit
import CryptoKit
import Foundation
import SozvonCore

/// A synthetic driver for the real local-library worker and AVPlayer.
/// No Accessibility, Screen Recording, microphone permission or test data in the personal library.
@MainActor
enum LibrarySmoke {
    #if !DEBUG
    static func releaseScoreRoot(_ args: [String]) throws -> URL {
        let manager = FileManager.default
        let temp = [manager.temporaryDirectory, URL(fileURLWithPath: "/private/tmp", isDirectory: true)]
            .map { $0.resolvingSymlinksInPath().path }
        guard args.count >= 5, args[2] == "score",
              ProcessInfo.processInfo.environment["SOZVON_LIBRARY_HEADLESS"] == "1",
              let explicit = Paths.explicitLibraryRoot else {
            throw Failure("Release scoring requires headless score and an explicit empty SOZVON_LIBRARY_DIR.")
        }
        let root = explicit.resolvingSymlinksInPath()
        guard temp.contains(where: { root.path.hasPrefix($0 + "/") }),
              (try? manager.contentsOfDirectory(atPath: root.path))?.isEmpty == true else {
            throw Failure("Release scoring requires an existing empty directory under the system temporary directory.")
        }
        let fixture = URL(fileURLWithPath: args[3], isDirectory: true).resolvingSymlinksInPath()
        guard fixture.path == root.deletingLastPathComponent().appendingPathComponent("call", isDirectory: true).path,
              let manifest = Bundle.main.url(forResource: "library-score-fixtures", withExtension: "sha256") else {
            throw Failure("Release scoring requires a bundled synthetic fixture copied next to the scratch library.")
        }
        let fingerprints = try ["call.json", "mic.m4a", "system.m4a"].map { name in
            let file = fixture.appendingPathComponent(name)
            let flags = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard flags.isRegularFile == true, flags.isSymbolicLink == false, (flags.fileSize ?? Int.max) <= 1_048_576 else {
                throw Failure("Release scoring requires unmodified regular fixture files.")
            }
            return SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
        }
        guard try String(contentsOf: manifest, encoding: .utf8).split(whereSeparator: \.isNewline)
            .contains(Substring(fingerprints.joined(separator: " "))) else {
            throw Failure("Release scoring refuses audio other than the bundled synthetic fixture fingerprints.")
        }
        return root
    }
    #endif

    static func start(_ model: LibraryCallsModel, show: @escaping (UUID) -> Void,
                      done: @escaping () -> Void = { NSApp.terminate(nil) }) {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.first == "--library-smoke" else { return }
        Task {
            do {
                if args.count >= 3, args[1] == "codex" {
                    var settings = LibraryCodexSettings()
                    settings.enabled = true
                    settings.home = args[2]
                    settings.environment = args.count >= 4 ? args[3] : ""
                    if args.count >= 5 {
                        let choices = try await LibraryCodex.models(settings, workingIn: model.library.root)
                        guard choices.contains(args[4]) else { throw Failure("Expected model missing from Codex picker") }
                        settings.model = args[4]
                    }
                    try await LibraryCodex.check(settings, workingIn: model.library.root)
                    print("SMOKE CODEX OK")
                    fflush(stdout)
                    done()
                    return
                }
                if args.count >= 3, args[1] == "mcp-setup", let id = UUID(uuidString: args[2]) {
                    try seedMCP(model.library, call: id)
                    done()
                    return
                }
                if args.count >= 2, args[1] == "sample-reembed" {
                    let library = model.library
                    guard let sample = try library.voiceSamples().first else { throw Failure("No stored reference clip") }
                    try model.pipeline.reembed(sample)
                    try await wait { !model.pipeline.isBusy }
                    guard model.error == nil, let checked = try library.voiceSamples().first,
                          checked.id == sample.id, checked.clips == sample.clips else {
                        throw Failure(model.error ?? "Stored sample changed")
                    }
                    print("SMOKE SAMPLE \(sample.id.uuidString) clips=\(checked.clips.count)")
                    fflush(stdout)
                    done()
                    return
                }
                if args.count >= 4, args[1] == "switch", let id = UUID(uuidString: args[2]) {
                    let library = model.library
                    guard var context = try library.pipeline(for: id)?.context else { throw Failure("Unknown call") }
                    let old = try library.versions(of: id)
                    let priorDiarization = try library.stageResult(.diarize, for: id)
                    context.model = args[3]
                    guard try library.reprocess(context, for: id) else { throw Failure("Could not start reprocessing") }
                    guard try library.versions(of: id) == old else { throw Failure("Old version changed before ASR") }
                    model.pipeline.pump()
                    try await wait {
                        let stages = try library.pipeline(for: id)?.steps ?? []
                        if let failed = stages.first(where: { $0.status == .failed }) {
                            throw Failure(failed.failure ?? "Stage failed")
                        }
                        return try !stages.contains(where: { $0.status == .running }) && library.versions(of: id).count > old.count
                    }
                    guard try library.stageResult(.diarize, for: id) == priorDiarization else {
                        throw Failure("Reprocessing changed diarization")
                    }
                    let active = try library.versions(of: id).first(where: \.active)
                    guard active?.context.model == args[3] else { throw Failure("Wrong active model") }
                    print("SMOKE SWITCH \(id.uuidString) model=\(args[3]) reused diarization")
                    fflush(stdout)
                    done()
                    return
                }
                let saved: LibraryCall
                if args.count >= 3, args[1] == "reopen", let id = UUID(uuidString: args[2]) {
                    guard let call = try model.library.calls().first(where: { $0.id == id }) else {
                        throw Failure("Call not found after reopen")
                    }
                    saved = call
                } else if args.count >= 4, ["record", "score", "voice-repeat"].contains(args[1]) {
                    let source = URL(fileURLWithPath: args[2], isDirectory: true)
                    let library = model.library
                    let prior = try library.calls()
                    let oldSamples = try library.voiceSamples()
                    let repeating = args[1] == "voice-repeat"
                    guard repeating ? prior.count == 1 && oldSamples.count == 1 : prior.isEmpty else {
                        throw Failure("Smoke runs need an empty library, or a single test reference for voice-repeat")
                    }
                    let capture = try library.makeCapture()
                    for track in AudioSource.allCases {
                        try FileManager.default.copyItem(at: source.appendingPathComponent(track.fileName),
                                                         to: capture.directory.appendingPathComponent(track.fileName))
                    }
                    let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: source.appendingPathComponent("call.json")))
                        as? [String: Any]
                    var times = AudioTimes(fixture?["audio"] as? [String: Any] ?? [:])
                    if args[1] == "record" { times.micStart = (times.systemStart ?? 0) + 0.2 }
                    try library.saveStopped(capture, startedAt: Date(), audio: times)
                    model.reload()
                    model.pipeline.pump()
                    guard let draft = try library.pipeline(for: capture.id), draft.decision == .draft,
                          draft.steps.isEmpty, !model.pipeline.isBusy, model.form == nil else {
                        throw Failure("Draft opened a form or started processing before confirmation")
                    }
                    print("SMOKE PRE-CONFIRMATION: idle draft")
                    var context = LibraryCallContext()
                    context.model = args[3]
                    if repeating, let first = prior.first {
                        var before = LibraryProject()
                        before.title = "Synthetic project one"
                        try library.saveProject(before)
                        try library.changeProject(before.id, for: first.id)
                        var after = LibraryProject()
                        after.title = "Synthetic project two"
                        try library.saveProject(after)
                        context.project = after.id
                    }
                    try library.confirm(context, for: capture.id)
                    model.pipeline.pump()
                    try await wait {
                        let stages = try library.pipeline(for: capture.id)?.steps ?? []
                        if let failed = stages.first(where: { $0.status == .failed }) {
                            throw Failure(failed.failure ?? "Stage failed")
                        }
                        return try !stages.contains(where: { $0.status == .running }) && library.transcript(for: capture.id) != nil
                    }
                    if repeating {
                        let linked = try library.voiceLinks(in: capture.id)
                        guard let expected = oldSamples.first?.voice, linked.count == 1, linked[0].voice == expected,
                              !linked[0].confirmed, try library.voiceSamples().count == 1 else {
                            throw Failure("Voice did not match across projects without enrolling a second sample")
                        }
                        print("SMOKE VOICE \(expected.uuidString) matched across projects, 1 reference sample")
                        fflush(stdout)
                        done()
                        return
                    }
                    if args[1] == "score" {
                        let transcript = try library.transcript(for: capture.id)
                        let json = try JSONEncoder().encode(transcript)
                        try json.write(to: library.root.appendingPathComponent("candidate.json"))
                        print("SMOKE SCORE \(capture.id.uuidString)")
                        fflush(stdout)
                        done()
                        return
                    }
                    guard let call = try library.calls().first(where: { $0.id == capture.id }) else {
                        throw Failure("No catalogue entry after stop")
                    }
                    saved = call
                } else {
                    throw Failure("Usage: --library-smoke record <speaker-turns> <model> | --library-smoke reopen <UUID>")
                }

                show(saved.id)
                for section in [LibraryWindowSection.projects, .commitments, .voices] {
                    model.section = section
                    model.reload()
                    guard model.section == section, model.selection == saved.id else {
                        throw Failure("Switching sections lost the selected call")
                    }
                    model.openCall(saved.id)
                    guard model.section == .calls, model.selection == saved.id else {
                        throw Failure("Opening a call did not return to the Calls section")
                    }
                }
                let tracks = try model.library.tracks(for: saved.id)
                let transcript = try model.library.transcript(for: saved.id)
                guard tracks.count == 2, tracks.allSatisfy(\.available),
                      let word = transcript?.words.first(where: {
                          $0.speech.source == .system && 13.4...14.3 ~= $0.speech.start &&
                          $0.text.lowercased().trimmingCharacters(in: .punctuationCharacters) == "да" // l10n-ignore
                      }) else { throw Failure("No playable two-track fixture or short reply") }
                let index = try LibraryCallList(library: model.library, includeText: true)
                let project = try model.library.pipeline(for: saved.id)?.context.project
                let matching = word.text.trimmingCharacters(in: .punctuationCharacters)
                let missing = "absent-\(saved.id)"
                let otherProject = UUID()
                for (query, filter, clearQuery, clearProject) in [
                    (matching, project, false, false), (matching, otherProject, false, true),
                    (missing, project, true, false), (missing, otherProject, true, true)
                ] {
                    let result = resolveLibraryCall(saved.id, in: index, query: query, project: filter)
                    guard result.rows.contains(where: { $0.id == saved.id }), result.clearQuery == clearQuery,
                          result.clearProject == clearProject else {
                        throw Failure("Opening a call did not clear exactly the conflicting filters")
                    }
                }
                let player = CallPlayer(tracks: tracks)
                player.prepare()
                try await wait { player.ready || player.failed }
                guard player.ready, player.unreadableTracks.isEmpty,
                      abs(player.duration - 25.2) < 0.1 else {
                    throw Failure("Player did not compose both original tracks at their offsets")
                }
                player.play(from: word.speech.start)
                player.pause()
                guard abs(player.time - word.speech.start) < 0.002 else { throw Failure("Wrong seek position") }
                for source in [CallPlayer.AudioSelection.mic, .system, .mix] {
                    player.selectAudio(source)
                    try await wait { player.ready || player.failed }
                    guard player.ready, player.audioSelection == source, !player.isPlaying,
                          abs(player.time - word.speech.start) < 0.002 else {
                        throw Failure("Changing the track did not preserve the paused position")
                    }
                }
                player.stop()
                print("SMOKE OK \(saved.id.uuidString) words=\(transcript?.words.count ?? 0) short-reply=\(word.speech.start) speaker=\(word.speaker ?? "unresolved")")
                fflush(stdout)
                done()
            } catch {
                fputs("SMOKE ERROR: \(error.localizedDescription) \(model.error ?? "")\n", stderr)
                exit(1)
            }
        }
    }

    private static func seedMCP(_ library: CallLibrary, call: UUID) throws {
        guard let speech = try library.transcript(for: call)?.utterances.first(where: {
            $0.speaker != nil && $0.speaker != "me"
        }), let speaker = speech.speaker else { throw Failure("Fixture has no remote speech") }
        var project = LibraryProject()
        project.title = "Synthetic test project"
        try library.saveProject(project)
        try library.changeProject(project.id, for: call)
        let voice = try library.createVoice(name: "Synthetic speaker")
        try library.setVoice(voice, for: speaker, in: call)
        guard let input = try library.beginSummary(for: call) else { throw Failure("Fixture has no summary source") }
        let object: [String: Any] = [
            "overview": "Synthetic test summary",
            "decisions": [],
            "tasks": [["text": "Check the plans", "citations": [speech.id], "status": "open",
                       "owner": ["kind": "mentioned", "name": "Synthetic speaker"]]],
            "questions": []
        ]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        try library.saveSummary(LibrarySummaryPayload.validated(json, for: input), for: input)
        guard let summary = try library.summary(for: call) else { throw Failure("Fixture has no saved summary") }
        try library.identifyMention(task: 0, in: summary, as: voice)
        try library.changeTaskStatus(.done, task: 0, in: summary)
        try library.addNote("Local test note", to: call)
        print("SMOKE MCP \(call.uuidString) \(voice.uuidString) \(project.id.uuidString)")
        fflush(stdout)
    }

    private static func wait(until ready: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(90)
        while try !ready() {
            guard ContinuousClock.now < deadline else { throw Failure("Timed out waiting for the library") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private struct Failure: LocalizedError {
        let description: String
        var errorDescription: String? { description }

        init(_ description: String) { self.description = description }
    }
}
