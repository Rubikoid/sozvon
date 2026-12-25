import AVFoundation
import Foundation
import SozvonCore

@MainActor
final class LibraryPipelineController {
    private let library: CallLibrary
    private var active: LibraryStepJob?
    private var process: RunningProcess?
    private var preparation: Task<Void, Never>?
    private(set) var reembeddingVoice: UUID?
    private var stopping = false
    var onChange: () -> Void = {}
    var onError: (Error) -> Void = { _ in }
    var waitsForModelInstall: () -> Bool = { false }
    var isBusy: Bool { active != nil || process != nil || preparation != nil }

    init(_ library: CallLibrary) { self.library = library }

    func resume() {
        do {
            let root = library.root.appendingPathComponent("work", isDirectory: true)
            if FileManager.default.fileExists(atPath: root.path) {
                for dir in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                where UUID(uuidString: dir.lastPathComponent) != nil {
                    do { try FileManager.default.removeItem(at: dir) }
                    catch { AppLog.append("Inference cleanup: \(error)\n", to: Paths.logs.appendingPathComponent("pipeline.log")) }
                }
            }
            try library.resumeInterruptedJobs()
            pump()
        } catch {
            onError(error)
        }
    }

    func skip(_ id: UUID) throws {
        guard try library.skip(id) else { return }
        onChange()
    }

    func shutdown() {
        stopping = true
        process?.terminate()
        preparation?.cancel()
    }

    func pump() {
        guard active == nil, process == nil, !stopping, !waitsForModelInstall() else { return }
        do {
            guard let job = try library.claimNextStep() else { return }
            active = job
            onChange()
            do {
                try run(job)
            } catch {
                finish(job, failure: error.localizedDescription)
            }
        } catch {
            onError(error)
        }
    }

    private func run(_ job: LibraryStepJob) throws {
        let original = try library.tracks(for: job.call).filter { $0.captureIssue == nil }
        let tracks = original.filter(\.available)
        if job.step != .diarize || original.contains(where: { $0.source == .system }) {
            let needed = job.step == .diarize ? original.filter { $0.source == .system } : original
            guard needed.allSatisfy(\.available) else {
                throw WorkerFailure(message: L("Не все исходные дорожки доступны."))
            }
        }
        if job.step == .prepare {
            preparation = Task { [weak self] in
                var usable: [AudioSource] = []
                for track in tracks {
                    let asset = AVURLAsset(url: track.url)
                    if let stream = try? await asset.loadTracks(withMediaType: .audio).first,
                       let duration = try? await stream.load(.timeRange).duration, duration.seconds > 0 {
                        usable.append(track.source)
                    }
                }
                let complete = !usable.isEmpty && usable.count == tracks.count
                self?.finish(job, response: complete ? Response(
                    model: "AVFoundation", revision: ProcessInfo.processInfo.operatingSystemVersionString,
                    result: SpeechResult(preparedSources: usable)) : nil,
                    failure: complete ? nil : L("Запись недоступна: звуковые дорожки не читаются."))
            }
            return
        }
        let sources = try library.stageResult(.prepare, for: job.call)?.preparedSources ?? []
        let prepared = tracks.filter { sources.contains($0.source) }
        guard !prepared.isEmpty else { throw WorkerFailure(message: L("Запись недоступна: звуковые дорожки не читаются.")) }
        let context = job.step == .words ? try library.recognitionContext(for: job.call) : nil
        let echoWindows = job.step == .echo ? LibraryTranscript.echoWindows(
            for: try library.stageResult(.words, for: job.call)?.words ?? []) : nil
        let transcript = job.step == .voices ? try library.transcript(for: job.call) : nil
        let voiceSpans = transcript.map { transcript in
            Dictionary(uniqueKeysWithValues: transcript.speakers.map { ($0, transcript.sampleSpans(for: $0)) })
        }
        let request = Request(step: job.step.rawValue,
                              tracks: prepared.map { Track(source: $0.source, path: $0.url.path, offset: $0.offset) },
                              context: context, echoWindows: echoWindows, voiceSpans: voiceSpans)
        let offsets = Dictionary(uniqueKeysWithValues: prepared.map { ($0.source, $0.offset) })
        try invoke(request, lease: job.lease) { [weak self] response, problem in
            guard let self else { return }
            var response = response
            do {
                let aligned = try response?.result?.aligned(offsets: offsets)
                response?.result = aligned
            } catch {
                self.finish(job, failure: error.localizedDescription)
                return
            }
            if let transcript, let voiceSpans, let prints = response?.result?.fingerprints, problem == nil {
                self.preparation = Task { [weak self] in
                    guard let self else { return }
                    var samples: [String: [LibraryVoiceClip]] = [:]
                    do {
                        for (speaker, print) in prints where (try self.library.needsAutomaticSample(print, for: speaker, in: job.call)) {
                            guard let spans = voiceSpans[speaker], !spans.isEmpty else { continue }
                            samples[speaker] = try await LibraryVoiceExporter.clips(spans, tracks: prepared, library: self.library)
                        }
                        self.finish(job, response: response, voiceRevision: transcript.revision, samples: samples)
                        self.discardUnused(samples.values.flatMap { $0 })
                    } catch {
                        self.finish(job, failure: error.localizedDescription)
                        self.discardUnused(samples.values.flatMap { $0 })
                    }
                }
            } else {
                self.finish(job, response: response, failure: problem)
            }
        }
    }

    func addSample(for speaker: String, voice: UUID, call: UUID, revision: UUID,
                   completion: @escaping @MainActor (Result<Void, Error>) -> Void) throws {
        guard !isBusy, !stopping else { throw WorkerFailure(message: L("Дождитесь окончания обработки.")) }
        let transcript = try library.checkVoiceSampleTarget(voice, for: speaker, in: call, at: revision)
        let spans = transcript.sampleSpans(for: speaker)
        guard spans.reduce(0, { $0 + $1.end - $1.start }) >= 2 else {
            throw WorkerFailure(message: L("Недостаточно чистого звука для эталона."))
        }
        let tracks = try library.tracks(for: call)
        let request = Request(step: "voices", tracks: tracks.filter(\.available).map {
            Track(source: $0.source, path: $0.url.path, offset: $0.offset)
        }, context: nil, echoWindows: nil, voiceSpans: [speaker: spans])
        try invoke(request, lease: UUID()) { [weak self] response, problem in
            guard let self else { return }
            self.preparation = Task { [weak self] in
                guard let self else { return }
                var clips: [LibraryVoiceClip] = []
                defer {
                    self.process = nil
                    self.preparation = nil
                    self.onChange()
                    self.pump()
                }
                do {
                    guard let print = response?.result?.fingerprints?[speaker], problem == nil else {
                        throw WorkerFailure(message: problem ?? L("Недостаточно чистого звука для эталона."))
                    }
                    clips = try await LibraryVoiceExporter.clips(spans, tracks: tracks, library: self.library)
                    guard !self.stopping else { throw CancellationError() }
                    let sample = LibraryVoiceSample(voice: voice, call: call, clips: clips, fingerprint: print)
                    try self.library.addVoiceSample(sample, for: speaker, at: revision)
                    self.reconsiderHistory()
                    completion(.success(()))
                } catch {
                    self.discardUnused(clips)
                    completion(.failure(error))
                }
            }
        }
    }

    func reconsiderHistory() {
        Task { [weak self] in
            guard let self else { return }
            do {
                for entry in try self.library.fingerprints() {
                    await Task.yield()
                    guard !self.stopping else { return }
                    try self.library.reconsiderVoice(entry.print, for: entry.speaker, in: entry.call)
                }
                self.onChange()
            } catch {
                self.onError(error)
            }
        }
    }

    func reembed(_ sample: LibraryVoiceSample) throws {
        guard active == nil, process == nil, !stopping else { throw WorkerFailure(message: L("Дождитесь окончания обработки.")) }
        let request = Request(step: "sample", tracks: [], context: nil, echoWindows: nil, voiceSpans: nil,
                              clips: sample.clips.map { $0.file.path })
        try invoke(request, lease: UUID()) { [weak self] response, problem in
            guard let self else { return }
            self.process = nil
            self.reembeddingVoice = nil
            defer { self.onChange(); self.pump() }
            guard !self.stopping else { return }
            do {
                guard let print = response?.result?.fingerprints?["sample"], problem == nil else {
                    throw WorkerFailure(message: problem ?? L("Недостаточно чистого звука для эталона."))
                }
                try self.library.updateSample(sample, fingerprint: print)
                self.reconsiderHistory()
            } catch {
                self.onError(error)
            }
        }
        reembeddingVoice = sample.voice
    }

    private func discardUnused(_ clips: [LibraryVoiceClip]) {
        guard !clips.isEmpty else { return }
        do {
            let used = Set(try library.voiceSamples().flatMap(\.clips).map { $0.file.deletingLastPathComponent() })
            let dirs = Set(clips.map { $0.file.deletingLastPathComponent() })
            for dir in dirs.subtracting(used) { LibraryVoiceExporter.discard(dir) }
        } catch {
            onError(error)
        }
    }

    private func invoke(_ request: Request, lease: UUID, done: @escaping @MainActor (Response?, String?) -> Void) throws {
        let dir = library.root.appendingPathComponent("work").appendingPathComponent(lease.uuidString)
        let input = dir.appendingPathComponent("request.json")
        let output = dir.appendingPathComponent("response.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try PrivateFile.write(JSONEncoder().encode(request), to: input)
        let override = ProcessInfo.processInfo.environment["SOZVON_LIBRARY_PYTHON"].map { URL(fileURLWithPath: $0) }
        let python = override ?? Paths.libraryPython(in: library.root)
        let bundled = Paths.bundledEngine?.appendingPathComponent("bin/call_inference.py")
        #if !DEBUG
        guard let script = bundled else { throw CocoaError(.fileNoSuchFile) }
        #else
        let localScript = Paths.engineScript("call_inference.py")
        let script = FileManager.default.fileExists(atPath: localScript.path) ? localScript : bundled ?? localScript
        #endif
        let engine = Paths.libraryEngine(in: library.root)
        var environment = Engine.environment(
            base: ProcessInfo.processInfo.environment.filter { ["HOME", "TMPDIR", "LANG", "LC_ALL"].contains($0.key) },
            data: engine, mcpToken: nil, pyannoteTar: nil)
        if let model = request.context.flatMap({ WhisperModel(rawValue: $0.call.model) }) {
            environment["SOZVON_LIBRARY_MODEL_DATA"] = Paths.libraryModelData(model, in: library.root).path
        }
        let localCache = engine.appendingPathComponent("hf-cache")
        let localDiarization = localCache.appendingPathComponent("models--pyannote--speaker-diarization-3.1")
        let localReady = FileManager.default.fileExists(atPath: localDiarization.path)
            && !FileManager.default.fileExists(atPath: engine.appendingPathComponent(".no-diarization").path)
        let modelCache = localReady ? localCache : Paths.data.appendingPathComponent("hf-cache")
        environment["SOZVON_LIBRARY_HF_CACHE"] = modelCache.path
        environment["HF_HUB_CACHE"] = modelCache.path
        environment["HF_HUB_OFFLINE"] = "1"
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        environment["XDG_CACHE_HOME"] = library.root.appendingPathComponent("cache").path
        environment["MPLCONFIGDIR"] = library.root.appendingPathComponent("matplotlib").path
        environment["PATH"] = python.deletingLastPathComponent().path + ":" + (environment["PATH"] ?? "")
        process = ProcessRunner.run(python, [script.path, input.path, output.path], environment: environment,
                                    currentDirectory: dir) { exit in
            defer {
                // The directory is per attempt, holds no database state and cannot be shared with a retry.
                do { try FileManager.default.removeItem(at: dir) }
                catch { AppLog.append("Inference cleanup: \(error)\n", to: Paths.logs.appendingPathComponent("pipeline.log")) }
            }
            do {
                let response = try JSONDecoder().decode(Response.self, from: Data(contentsOf: output))
                let problem = response.failure ?? (exit == 0 ? nil : L("Движок завершился с кодом %@.", exit))
                done(response, problem)
            } catch {
                done(nil, exit != 0 ? L("Движок завершился с кодом %@.", exit) : error.localizedDescription)
            }
        }
    }

    private func finish(_ job: LibraryStepJob, response: Response? = nil, failure: String? = nil,
                        voiceRevision: UUID? = nil, samples: [String: [LibraryVoiceClip]] = [:]) {
        guard active == job else { return }
        active = nil
        process = nil
        preparation = nil
        guard !stopping else { return }
        do {
            var issue = failure ?? (response?.result == nil ? L("Движок не вернул результат.") : nil)
            if issue == nil, job.step != .diarize, try !library.hasAudioForReprocess(job.call) {
                issue = L("Не все исходные дорожки доступны.")
            }
            try library.finish(job, result: issue == nil ? response?.result : nil,
                               model: response?.model, revision: response?.revision, failure: issue,
                               voiceRevision: voiceRevision, samples: samples)
        } catch {
            onError(error)
            return
        }
        onChange()
        pump()
    }

    private struct WorkerFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private struct Track: Encodable {
        let source: AudioSource
        let path: String
        let offset: Double
    }

    private struct Request: Encodable {
        let step: String
        let tracks: [Track]
        let context: LibraryRecognitionContext?
        let echoWindows: [EchoWindow]?
        let voiceSpans: [String: [VoiceSpeechSpan]]?
        var clips: [String]? = nil
    }

    private struct Response: Decodable {
        var model: String?
        var revision: String?
        var result: SpeechResult?
        var failure: String? = nil
    }
}
