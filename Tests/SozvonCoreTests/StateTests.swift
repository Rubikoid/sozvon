import Foundation
import XCTest
@testable import SozvonCore

final class RecordingMachineTests: XCTestCase {
    let dir = URL(fileURLWithPath: "/calls/2026-11-04 15-01")
    let other = URL(fileURLWithPath: "/calls/2026-11-04 16-00")

    private func session(_ d: URL? = nil) -> RecordingSession {
        RecordingSession(capture: .init(id: UUID(), directory: d ?? dir), startedAt: Date(timeIntervalSince1970: 0))
    }

    func testHappyPath() async {
        var m = RecordingMachine()
        XCTAssertEqual(m.state.name, "idle")
        XCTAssertTrue(m.begin(dir))
        XCTAssertEqual(m.state.name, "starting")
        XCTAssertEqual(m.state.dir, dir)
        XCTAssertTrue(m.started(session()))
        XCTAssertTrue(m.state.isRecording)
        let task = Task<Void, Never> {}
        XCTAssertEqual(m.stop(finalize: task)?.dir, dir)
        XCTAssertTrue(m.state.isStopping)
        XCTAssertTrue(m.state.isCapturing)
        XCTAssertNotNil(m.state.finalizeTask, "the finishing task can be awaited (quit, failure)")
        await m.state.finalizeTask?.value
        XCTAssertTrue(m.finalized())
        XCTAssertEqual(m.state.name, "saved")
        XCTAssertTrue(m.dismissSaved(dir))
        XCTAssertEqual(m.state.name, "idle")
    }

    func testDoubleStartRejected() {
        var m = RecordingMachine()
        XCTAssertTrue(m.begin(dir))
        XCTAssertFalse(m.begin(other), "a double click does not start two recordings")
        XCTAssertTrue(m.started(session()))
        XCTAssertFalse(m.begin(other), "no new recording starts during a recording")
    }

    func testFailedCatalogueWriteReturnsToIdleWithoutAnnouncingSaved() {
        var machine = RecordingMachine()
        XCTAssertTrue(machine.begin(dir))
        XCTAssertTrue(machine.started(session()))
        XCTAssertNotNil(machine.stop(finalize: Task {}))
        XCTAssertTrue(machine.finalized(saved: false))
        XCTAssertEqual(machine.state.name, "idle")
        XCTAssertFalse(machine.dismissSaved(dir))
        XCTAssertTrue(machine.begin(other))
    }

    func testStartFailed() {
        var m = RecordingMachine()
        XCTAssertFalse(m.startFailed())
        m.begin(dir)
        XCTAssertTrue(m.startFailed())
        XCTAssertEqual(m.state.name, "idle")
    }

    func testStartedForWrongDirRejected() {
        var m = RecordingMachine()
        m.begin(dir)
        XCTAssertFalse(m.started(session(other)))
        XCTAssertTrue(m.state.isStarting)
    }

    func testInvalidTransitions() {
        var m = RecordingMachine()
        XCTAssertNil(m.stop(finalize: Task {}), "nothing to stop")
        XCTAssertFalse(m.finalized())
        XCTAssertFalse(m.dismissSaved(dir))
        m.begin(dir)
        XCTAssertNil(m.stop(finalize: Task {}), "the start has not finished yet")
        m.started(session())
        m.stop(finalize: Task {})
        XCTAssertNil(m.stop(finalize: Task {}), "a second stop while stopping")
    }

    func testNewRecordingWhileSavedQuestionOpen() {
        var m = RecordingMachine()
        m.begin(dir)
        m.started(session())
        m.stop(finalize: Task {})
        m.finalized()
        XCTAssertTrue(m.begin(other), "a new recording can start while the call question is pending")
        XCTAssertFalse(m.dismissSaved(dir), "an answer to the old question does not reset the new recording")
        XCTAssertTrue(m.state.isStarting)
    }

    func testElapsed() {
        let s = session()
        XCTAssertEqual(s.elapsed(at: Date(timeIntervalSince1970: 754)), "12:34")
        XCTAssertEqual(s.elapsed(at: Date(timeIntervalSince1970: 0)), "0:00")
    }
}

final class AudioMathTests: XCTestCase {
    func testGapFiller() {
        XCTAssertEqual(GapFiller.framesToPacket(firstPTS: 10, framesWritten: 48000, sampleRate: 48000, pts: 11), 0, "no gap")
        XCTAssertEqual(GapFiller.framesToPacket(firstPTS: 10, framesWritten: 48000, sampleRate: 48000, pts: 11.01), 480,
                       "a single missing packet is padded")
        XCTAssertEqual(GapFiller.framesToPacket(firstPTS: 10, framesWritten: 48000, sampleRate: 48000, pts: 13.5), 120_000,
                       "2.5 s of silence")
        XCTAssertEqual(GapFiller.framesToPacket(firstPTS: 10, framesWritten: 48000, sampleRate: 48000, pts: 10.5), -24000,
                       "a packet from the past overlaps what was written")
        XCTAssertNil(GapFiller.framesToPacket(firstPTS: 0, framesWritten: 0, sampleRate: 0, pts: 5))
        XCTAssertNil(GapFiller.framesToPacket(firstPTS: 0, framesWritten: 0, sampleRate: 48000, pts: .infinity))
        XCTAssertEqual(GapFiller.chunks(120_000, maxChunk: 48000), [48000, 48000, 24000])
        XCTAssertEqual(GapFiller.chunks(0, maxChunk: 48000), [])
    }

    func testSignalMonitor() {
        var m = SignalMonitor()
        let t0 = Date(timeIntervalSince1970: 1000)
        var r = m.update(now: t0, mic: (0.5, t0), system: (0.4, t0))
        XCTAssertEqual(r, .init(mic: 0.5, system: 0.4, systemSilent: 0, micMissing: 0))
        r = m.update(now: t0.addingTimeInterval(1), mic: (0.5, t0.addingTimeInterval(1)), system: (0.001, t0.addingTimeInterval(1)))
        XCTAssertEqual(r.systemSilent, 0, "the silence has only just begun")
        r = m.update(now: t0.addingTimeInterval(21), mic: (0.5, t0.addingTimeInterval(21)), system: (0.001, t0.addingTimeInterval(21)))
        XCTAssertEqual(r.systemSilent, 20)
        r = m.update(now: t0.addingTimeInterval(22), mic: (0.5, t0), system: (0.3, t0.addingTimeInterval(22)))
        XCTAssertEqual(r.mic, 0, "an old microphone packet: level 0")
        XCTAssertEqual(r.systemSilent, 0, "the sound is back")
        r = m.update(now: t0.addingTimeInterval(31), mic: (0.5, t0), system: (0.3, t0.addingTimeInterval(31)))
        XCTAssertEqual(r.micMissing, 9)
    }
}
