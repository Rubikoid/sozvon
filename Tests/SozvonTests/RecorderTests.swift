import AVFoundation
import os
import SozvonCore
import XCTest
@testable import Sozvon

final class RecorderTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sozvon-recorder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        UserDefaults.standard.setVolatileDomain(["logsDir": root.path], forName: UserDefaults.argumentDomain)
    }

    override func tearDownWithError() throws {
        UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        try FileManager.default.removeItem(at: root)
    }

    @MainActor
    func testTwoTracksSavedToLibraryAndLatePacketsCannotWrite() async throws {
        let harness = Devices()
        let recorder = harness.recorder()
        let library = try CallLibrary(root: root.appendingPathComponent("library"))
        let capture = try library.makeCapture()
        let dir = capture.directory
        try await recorder.start(into: dir)
        let mic = try XCTUnwrap(harness.input(.mic))
        let system = try XCTUnwrap(harness.input(.system))
        mic.append(try packet(at: 100.15, rate: 44_100))
        system.append(try packet(at: 100, rate: 48_000))
        let result = await recorder.stop()
        let stoppedAgain = await recorder.stop()
        XCTAssertEqual(stoppedAgain.audio, AudioTimes())
        XCTAssertTrue(result.failures.isEmpty)
        let audio = result.audio
        XCTAssertEqual(TrackOffsets(audio).mic, 0.15, accuracy: 1 / 48_000)
        let micURL = dir.appendingPathComponent("mic.m4a")
        let length = try AVAudioFile(forReading: micURL).length
        XCTAssertGreaterThan(length, 0)
        mic.append(try packet(at: 101, rate: 44_100))
        mic.sink.queue.sync {}
        XCTAssertEqual(try AVAudioFile(forReading: micURL).length, length)
        try library.saveStopped(capture, startedAt: Date(), audio: audio, marks: CallMarks.offsets([100.1], audio: audio))
        let reopened = try CallLibrary(root: library.root)
        XCTAssertEqual(try reopened.calls().map(\.id), [capture.id])
        XCTAssertEqual(try reopened.tracks(for: capture.id).map(\.available), [true, true])
        XCTAssertEqual(try reopened.marks(for: capture.id), [0.1])
    }

    @MainActor
    func testEitherOpenErrorUnwindsAndCanStartAgain() async throws {
        for source in AudioSource.allCases {
            let harness = Devices()
            harness.state.withLock { $0.failure = source }
            let recorder = harness.recorder()
            do {
                try await recorder.start(into: root)
                XCTFail("opened \(source) even though its device failed")
            } catch Recorder.Failure.open(let failing, let underlying) {
                XCTAssertEqual(failing, source)
                if source == .system {
                    let details = "aggregate (OSStatus -42)"
                    XCTAssertTrue(Recorder.Failure.open(failing, underlying).localizedDescription.contains(details))
                    let log = try String(contentsOf: root.appendingPathComponent("recorder.log"), encoding: .utf8)
                    XCTAssertTrue(log.contains(details))
                }
            }
            let stoppedAgain = await recorder.stop()
            XCTAssertEqual(stoppedAgain.audio, AudioTimes())
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("mic.m4a").path))
            harness.state.withLock { $0.failure = nil }
            try await recorder.start(into: root)
            if source == .system { XCTAssertTrue(harness.state.withLock { $0.closed.contains(.mic) }) }
            _ = await recorder.stop()
        }
    }

    @MainActor
    func testExplicitDenialsDoNotOpenEitherDevice() async throws {
        let harness = Devices()
        let scenarios: [(Bool, SystemAudioPermission.Status, AudioSource)] = [
            (false, .granted, .mic), (true, .denied, .system),
        ]
        for (micAllowed, status, source) in scenarios {
            let recorder = harness.recorder(micAllowed: micAllowed, status: { status })
            do {
                try await recorder.start(into: root)
                XCTFail("started without \(source) permission")
            } catch Recorder.Failure.permission(let denied) {
                XCTAssertEqual(denied, source)
            }
            XCTAssertTrue(harness.state.withLock { $0.inputs.isEmpty })
        }
    }

    @MainActor
    func testUnknownCanPromptAndIsRecheckedAfterOpeningTap() async throws {
        let harness = Devices()
        let recorder = harness.recorder(status: {
            harness.input(.system) == nil ? .unknown : .denied
        })
        do {
            try await recorder.start(into: root)
            XCTFail("system audio denial was not rechecked")
        } catch Recorder.Failure.permission(.system) {}
        XCTAssertNotNil(harness.input(.system))

        let stillUnknown = harness.recorder(status: { .unknown })
        try await stillUnknown.start(into: root)
        _ = await stillUnknown.stop()
    }

    @MainActor
    func testStopDuringNativeOpenDiscardsStartAndReleasesLateDevice() async throws {
        let harness = Devices()
        let gate = DispatchSemaphore(value: 0)
        harness.state.withLock { $0.tapGate = gate }
        let recorder = harness.recorder()
        let task = Task { try await recorder.start(into: root) }
        try await eventually { harness.input(.system) != nil }
        let (firstStop, secondStop) = await (recorder.stop(), recorder.stop())
        XCTAssertEqual(firstStop.audio, AudioTimes())
        XCTAssertEqual(secondStop.audio, AudioTimes())
        do {
            try await task.value
            XCTFail("cancelled start reported success")
        } catch is CancellationError {}
        harness.state.withLock { $0.tapGate = nil }
        gate.signal()
        try await eventually { harness.state.withLock { $0.closed.contains(.system) } }
        try await recorder.start(into: root)
        _ = await recorder.stop()
    }

    @MainActor
    func testWriteFailureDoesNotDropTheOtherTrack() async throws {
        let harness = Devices()
        let recorder = harness.recorder()
        let blocked = root.appendingPathComponent("system.m4a")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        try await recorder.start(into: root)
        try XCTUnwrap(harness.input(.mic)).append(packet(at: 100, rate: 44_100))
        try XCTUnwrap(harness.input(.system)).append(packet(at: 100, rate: 48_000))
        let result = await recorder.stop()
        XCTAssertTrue(result.incomplete)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(try XCTUnwrap(result.failures.first).hasPrefix("system.m4a:"))
        XCTAssertEqual(result.failureDetails(excluding: [.system]), result.failures, "do not hide a new write error")
        XCTAssertGreaterThan(result.audio.micSeconds, 0)
        XCTAssertEqual(result.audio.systemSeconds, 0)
        XCTAssertGreaterThan(try AVAudioFile(forReading: root.appendingPathComponent("mic.m4a")).length, 0)
    }

    @MainActor
    func testStopReportsAnUnwrittenSideOnceEvenAfterRejectedPackets() async throws {
        let harness = Devices()
        let recorder = harness.recorder()
        try await recorder.start(into: root)
        try XCTUnwrap(harness.input(.mic)).append(packet(at: 100, rate: 48_000))
        try XCTUnwrap(harness.input(.system)).rejectPacket()
        let result = await recorder.stop()
        XCTAssertTrue(result.incomplete)
        XCTAssertEqual(result.unwritten, [.system])
        let details = result.failureDetails(excluding: [])
        XCTAssertEqual(details.count, 1)
        XCTAssertTrue(try XCTUnwrap(details.first).contains(AudioSource.system.title))
        XCTAssertTrue(result.failureDetails(excluding: [.system]).isEmpty)
    }

    @MainActor
    func testRouteChangeReopensOnlyThatDeviceAndRealignsChangedSampleRate() async throws {
        let harness = Devices()
        let routes = Routes()
        let recorder = harness.recorder(routes: routes)
        try await recorder.start(into: root)
        let oldMic = try XCTUnwrap(harness.input(.mic))
        let system = try XCTUnwrap(harness.input(.system))
        oldMic.append(try packet(at: 100, rate: 44_100))
        system.append(try packet(at: 100, rate: 48_000))
        routes.callbacks[.mic]?()
        try await eventually { harness.state.withLock { $0.closed.contains(.mic) } }
        XCTAssertEqual(harness.input(.system)?.id, system.id)
        oldMic.append(try packet(at: 103, rate: 44_100))
        let mic = try XCTUnwrap(harness.input(.mic))
        XCTAssertNotEqual(mic.id, oldMic.id)
        mic.append(try packet(at: 100.4, rate: 48_000))
        mic.append(try packet(at: 100.5, rate: 48_000))
        mic.append(try packet(at: 100.7, rate: 48_000))
        system.append(try packet(at: 100.1, rate: 48_000))
        let result = await recorder.stop()
        XCTAssertTrue(routes.callbacks.isEmpty)
        XCTAssertFalse(result.incomplete)
        XCTAssertEqual(result.audio.micSeconds, 0.8, accuracy: 1.0 / 44_100)
        XCTAssertEqual(result.audio.systemSeconds, 0.2, accuracy: 1.0 / 48_000)
        XCTAssertEqual(CallMarks.offsets([100.46], audio: result.audio), [0.5])
        let file = try AVAudioFile(forReading: root.appendingPathComponent("mic.m4a"))
        XCTAssertEqual(file.processingFormat.sampleRate, 44_100)
        XCTAssertLessThan(try rms(in: file, at: 0.25), 0.001, "the missing interval is silence")
        XCTAssertGreaterThan(try rms(in: file, at: 0.45), 0.01, "the new input is heard at the bookmark")
        XCTAssertGreaterThan(try rms(in: file, at: 0.57), 0.01, "the conversion's pending frames were written")
        XCTAssertLessThan(try rms(in: file, at: 0.65), 0.001, "a gap at the new sample rate stays silent")
    }

    @MainActor
    func testDeviceAndTimerEventsWhileRecoveringDoNotRaceStopOrNextSession() async throws {
        let harness = Devices()
        let routes = Routes()
        let recorder = harness.recorder(routes: routes)
        try await recorder.start(into: root)
        let oldSystem = try XCTUnwrap(harness.input(.system))
        let staleRoute = try XCTUnwrap(routes.callbacks[.system])
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        harness.state.withLock { $0.tapGate = gate }
        staleRoute()
        try await eventually { harness.input(.system)?.id != oldSystem.id }
        let recoveringSystem = harness.input(.system)?.id
        routes.callbacks[.mic]?()
        try await eventually { harness.state.withLock { $0.closed.contains(.mic) } }
        let timerDuplicate = await recorder.recapture(.system)
        let routeDuplicate = await recorder.recapture(.system, reason: .routeChange)
        XCTAssertFalse(timerDuplicate)
        XCTAssertFalse(routeDuplicate)
        XCTAssertEqual(harness.input(.system)?.id, recoveringSystem)
        _ = await recorder.stop()
        XCTAssertTrue(routes.callbacks.isEmpty)
        harness.state.withLock { $0.tapGate = nil }
        gate.signal()
        let next = root.appendingPathComponent("next")
        try FileManager.default.createDirectory(at: next, withIntermediateDirectories: false)
        try await recorder.start(into: next)
        let nextSystem = harness.input(.system)?.id
        staleRoute()
        await Task.yield()
        XCTAssertEqual(harness.input(.system)?.id, nextSystem)
        _ = await recorder.stop()
    }

    @MainActor
    func testMissingPacketsCanRetryAFailedRouteAndClearItsWarning() async throws {
        let harness = Devices()
        let recorder = harness.recorder()
        try await recorder.start(into: root)
        let system = harness.input(.system)?.id
        let previousMic = harness.input(.mic)?.id
        harness.state.withLock { $0.failure = .mic }
        let routed = await recorder.recapture(.mic, reason: .routeChange)
        XCTAssertFalse(routed)
        XCTAssertEqual(recorder.unavailable, [.mic])

        harness.state.withLock { $0.failure = nil }
        recorder.scheduleRecovery(.mic, reason: .missingPackets)
        try await eventually { !recorder.unavailable.contains(.mic) }
        XCTAssertNotEqual(harness.input(.mic)?.id, previousMic)
        XCTAssertEqual(harness.input(.system)?.id, system)
        _ = await recorder.stop()
    }

    @MainActor
    func testMissingPacketRetryIsNotLostWhileTheRouteIsStillOpening() async throws {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let recorder = Recorder(openDevice: { source, _ in
            if source == .system {
                let attempt = attempts.withLock { $0 += 1; return $0 }
                if attempt == 2 {
                    guard gate.wait(timeout: .now() + 3) == .success else { throw Devices.TestError.timedOut }
                    throw SystemTap.Failure(step: "aggregate", status: -42)
                }
            }
            return Devices.Device {}
        }, microphoneAccess: { true }, systemStatus: { .granted }, watchRoute: { _, _ in nil })
        try await recorder.start(into: root)
        let route = Task { await recorder.recapture(.system, reason: .routeChange) }
        try await eventually { attempts.withLock { $0 == 2 } }
        recorder.scheduleRecovery(.system, reason: .missingPackets)
        await Task.yield()
        gate.signal()
        let changed = await route.value
        XCTAssertFalse(changed)
        try await eventually { attempts.withLock { $0 == 3 } && !recorder.unavailable.contains(.system) }
        _ = await recorder.stop()
    }

    @MainActor
    func testDenialAfterUnknownStartPreservesBothAvailableFilesAndKeepsMicRunning() async throws {
        let harness = Devices()
        var access = SystemAudioPermission.Status.unknown
        let recorder = harness.recorder(status: { access })
        var issues: [AudioSource] = []
        recorder.onSourceIssue = { source, _ in issues.append(source) }
        try await recorder.start(into: root)
        let mic = try XCTUnwrap(harness.input(.mic)), system = try XCTUnwrap(harness.input(.system))
        mic.append(try packet(at: 100, rate: 48_000))
        system.append(try packet(at: 100, rate: 48_000))
        access = .denied
        recorder.refreshSystemPermission(force: true)
        recorder.refreshSystemPermission(force: true)
        XCTAssertEqual(issues, [.system])
        XCTAssertEqual(recorder.unavailable, [.system])
        let retried = await recorder.recapture(.system, reason: .missingPackets)
        XCTAssertFalse(retried, "missing packets cannot reopen a denied tap")
        mic.append(try packet(at: 100.1, rate: 48_000))
        system.append(try packet(at: 100.1, rate: 48_000))
        let result = await recorder.stop()
        XCTAssertTrue(result.incomplete)
        XCTAssertEqual(result.audio.micSeconds, 0.2, accuracy: 1.0 / 48_000)
        XCTAssertEqual(result.audio.systemSeconds, 0.1, accuracy: 1.0 / 48_000)
        let library = try CallLibrary(root: root.appendingPathComponent("library"))
        let capture = try library.makeCapture()
        for source in AudioSource.allCases {
            try FileManager.default.copyItem(at: root.appendingPathComponent(source.fileName),
                                             to: capture.directory.appendingPathComponent(source.fileName))
        }
        try library.saveStopped(capture, startedAt: Date(), audio: result.audio, captureIncomplete: result.incomplete)
        XCTAssertTrue(try library.tracks(for: capture.id).allSatisfy(\.available))
    }

    func testSpeakerTurnsBookmarkSurvivesReopenAndMapsToReplyInOffsetTrack() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/speaker-turns")
        let library = try CallLibrary(root: root)
        let capture = try library.makeCapture()
        for source in AudioSource.allCases {
            try FileManager.default.copyItem(at: fixture.appendingPathComponent(source.fileName),
                                             to: capture.directory.appendingPathComponent(source.fileName))
        }
        var audio = TrackOffsets.times(of: fixture)
        // The fixture starts both tracks at zero; exercise saving a later system track without changing it.
        audio.micStart = 100
        audio.systemStart = 100.35
        try library.saveStopped(capture, startedAt: Date(), audio: audio,
                                marks: CallMarks.offsets([100.35 + 13.75], audio: audio))
        let reopened = try CallLibrary(root: root)
        let mark = try XCTUnwrap(reopened.marks(for: capture.id).first)
        let system = try XCTUnwrap(reopened.tracks(for: capture.id).first { $0.source == .system })
        XCTAssertEqual(mark, 14.1)
        XCTAssertEqual(system.offset, 0.35, accuracy: 0.000_01)
        let trackTime = mark - system.offset
        XCTAssertEqual(trackTime, 13.75, accuracy: 0.000_01)
        XCTAssertGreaterThan(try rms(in: AVAudioFile(forReading: system.url), at: trackTime), 0.001)
    }

    private func packet(at pts: Double, rate: Double) throws -> MicrophonePacket {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
        pcm.frameLength = 4800
        let samples = try XCTUnwrap(pcm.floatChannelData?[0])
        for i in 0..<Int(pcm.frameLength) { samples[i] = Float(0.125 * sin(2 * .pi * 800 * Double(i) / rate)) }
        return try XCTUnwrap(MicrophonePacket(buffer: pcm, at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: pts))))
    }

    private func rms(in file: AVAudioFile, at seconds: Double) throws -> Float {
        file.framePosition = AVAudioFramePosition(seconds * file.processingFormat.sampleRate)
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 960))
        try file.read(into: pcm)
        return TrackWriter.rawRMS(pcm)
    }

    @MainActor private func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Devices.TestError.timedOut }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor private final class Routes {
        var callbacks: [AudioSource: @MainActor @Sendable () -> Void] = [:]

        func watch(_ source: AudioSource, _ callback: @escaping @MainActor @Sendable () -> Void) -> () -> Void {
            callbacks[source] = callback
            return { self.callbacks[source] = nil }
        }
    }

    private final class Devices: Sendable {
        enum TestError: Error { case open, timedOut }

        struct State: Sendable {
            var inputs: [AudioSource: AudioSink.Input] = [:]
            var closed: [AudioSource] = []
            var failure: AudioSource?
            var tapGate: DispatchSemaphore?
        }

        final class Device: CaptureDevice {
            let onStop: @Sendable () -> Void
            init(onStop: @escaping @Sendable () -> Void) { self.onStop = onStop }
            func stop() { onStop() }
        }

        let state = OSAllocatedUnfairLock(initialState: State())

        func input(_ source: AudioSource) -> AudioSink.Input? { state.withLock { $0.inputs[source] } }

        @MainActor
        func recorder(micAllowed: Bool = true, routes: Routes? = nil,
                      status: @escaping @MainActor () -> SystemAudioPermission.Status = { .granted }) -> Recorder {
            let routes = routes ?? Routes()
            return Recorder(openDevice: { source, input in
                let gate = try self.state.withLock { state in
                    if state.failure == source {
                        if source == .system { throw SystemTap.Failure(step: "aggregate", status: -42) }
                        throw TestError.open
                    }
                    state.inputs[source] = input
                    return source == .system ? state.tapGate : nil
                }
                if let gate, gate.wait(timeout: .now() + 3) != .success { throw TestError.timedOut }
                return Device { self.state.withLock { $0.closed.append(source) } }
            }, microphoneAccess: { micAllowed }, systemStatus: status,
               watchRoute: { routes.watch($0, $1) })
        }
    }
}
