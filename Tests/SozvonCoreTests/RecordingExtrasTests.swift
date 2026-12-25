// Marks, audio retention, silence recovery, calendar prefill.

import Foundation
import XCTest
@testable import SozvonCore

final class CallMarksTests: XCTestCase {
    func testOffsetsFromEarliestTrackDedupedAndClamped() {
        let audio = AudioTimes(micStart: 1000.5, systemStart: 1000.0)
        XCTAssertEqual(CallMarks.offsets([999, 1060.04, 1062, 1200], audio: audio), [0, 60, 200])
        XCTAssertEqual(CallMarks.offsets([1010], audio: AudioTimes()), [], "no audio: no timeline")
    }

}

final class SilenceWatchTests: XCTestCase {
    func testRestartOnceThenGiveUpThenResetOnSound() {
        var w = SilenceWatch()
        XCTAssertEqual(w.update(silent: 60), .none)
        XCTAssertEqual(w.update(silent: 120), .restart)
        XCTAssertEqual(w.update(silent: 130), .none)
        XCTAssertEqual(w.update(silent: 149), .none)
        XCTAssertTrue(w.warns(silent: 150))
        XCTAssertEqual(w.update(silent: 150), .tell)
        XCTAssertEqual(w.update(silent: 400), .none, "says it once")
        XCTAssertEqual(w.update(silent: 0), .none)
        XCTAssertEqual(w.update(silent: 121), .restart, "a new silence starts over")
    }

    func testOtherSideNeverHeardIsToldAtTwoAndAHalfMinutes() {
        var w = SilenceWatch(patient: true)
        _ = w.update(silent: 0, sound: true)  // a chime: not enough to count as heard
        XCTAssertFalse(w.heard)
        XCTAssertEqual(w.update(silent: 120), .restart)
        XCTAssertEqual(w.update(silent: 150), .tell)
    }

    func testOtherSideHeardBeforeIsToldOnlyAfterFiveMinutes() {
        var w = SilenceWatch(patient: true)
        for _ in 0..<SilenceWatch.heardAfterUpdates { _ = w.update(silent: 0, sound: true) }
        XCTAssertTrue(w.heard)
        XCTAssertEqual(w.update(silent: 120), .restart, "the quiet recapture still runs")
        XCTAssertEqual(w.update(silent: 150), .none, "they are most likely listening")
        XCTAssertFalse(w.warns(silent: 299))
        XCTAssertEqual(w.update(silent: 300), .tell)
        XCTAssertEqual(w.update(silent: 0), .none)
        XCTAssertTrue(w.heard, "heard stays for the whole recording")
    }

    func testMicIsNotPatient() {
        var w = SilenceWatch()
        for _ in 0..<100 { _ = w.update(silent: 0, sound: true) }
        _ = w.update(silent: 120)
        XCTAssertEqual(w.update(silent: 150), .tell, "digital zeros from the mic are a fault, whatever came before")
    }

    func testMicDigitalSilenceCounts() {
        var m = SignalMonitor()
        let t0 = Date()
        _ = m.update(now: t0, mic: (0.3, t0), system: (0.3, t0), micZero: true)
        let r = m.update(now: t0.addingTimeInterval(130), mic: (0, t0.addingTimeInterval(130)),
                         system: (0.3, t0.addingTimeInterval(130)), micZero: true)
        XCTAssertEqual(r.micSilent, 130)
        XCTAssertEqual(r.micMissing, 0, "packets keep coming")
        let back = m.update(now: t0.addingTimeInterval(131), mic: (0.2, t0.addingTimeInterval(131)),
                            system: (0.3, t0.addingTimeInterval(131)))
        XCTAssertEqual(back.micSilent, 0)
    }

    func testMissingPacketsAreNotDigitalZerosOrQuietSignal() {
        var monitor = SignalMonitor()
        var zero = ZeroWatch()
        let start = Date(timeIntervalSince1970: 1_000)
        let quiet = Levels.meter(0.0003)
        var reading = monitor.update(now: start, mic: (quiet, start), system: (0, start))
        XCTAssertEqual(reading.micSilent, 0)
        XCTAssertEqual(reading.systemMissing, 0)
        XCTAssertEqual(zero.update(now: start, zero: true), .none)
        let later = start + 9
        reading = monitor.update(now: later, mic: (quiet, later), system: (0, later))
        XCTAssertEqual(reading.systemMissing, 0, "digital-zero packets still arrive")
        XCTAssertEqual(reading.systemSilent, 9)
        XCTAssertEqual(zero.update(now: later, zero: true), .newTap)
        _ = monitor.update(now: later + 2, mic: (quiet, later + 2), system: (0, later))
        reading = monitor.update(now: later + 10, mic: (quiet, later + 10), system: (0, later))
        XCTAssertEqual(reading.systemMissing, SignalMonitor.missingWarningAfter)
        XCTAssertEqual(reading.micMissing, 0)
        XCTAssertEqual(zero.update(now: later + 10, zero: nil), .none)
        reading = monitor.update(now: later + 11, mic: (quiet, later + 11), system: (quiet, later + 11))
        XCTAssertEqual(reading.systemMissing, 0, "quiet signal is still live PCM")
    }
}

final class ZeroWatchTests: XCTestCase {
    func testReopeningTapWithoutPacketsDoesNotResetBackoff() {
        var watch = ZeroWatch()
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(watch.update(now: start, zero: true), .none)
        XCTAssertEqual(watch.update(now: start + 8, zero: true), .newTap)
        XCTAssertEqual(watch.update(now: start + 8.1, zero: nil), .none)
        XCTAssertEqual(watch.update(now: start + 16.2, zero: true), .none, "do not restart every eight seconds")
        XCTAssertEqual(watch.update(now: start + 23, zero: true), .newTap)
        XCTAssertEqual(watch.update(now: start + 23.1, zero: nil), .none)
        XCTAssertEqual(watch.update(now: start + 52, zero: nil), .none)
        XCTAssertEqual(watch.update(now: start + 52.9, zero: true), .none)
        XCTAssertEqual(watch.update(now: start + 53, zero: true), .newTap)
    }

    func testNewTapAfterEightSecondsThenAgainWithGrowingPauses() {
        var w = ZeroWatch()
        let t0 = Date(timeIntervalSince1970: 1000)
        func at(_ s: Double, zero: Bool = true) -> ZeroWatch.Action { w.update(now: t0.addingTimeInterval(s), zero: zero) }
        XCTAssertEqual(at(0), .none)
        XCTAssertEqual(at(7.9), .none)
        XCTAssertEqual(at(8), .newTap)
        XCTAssertEqual(at(22), .none)
        XCTAssertEqual(at(23), .newTap, "15 s later")
        XCTAssertEqual(at(52), .none)
        XCTAssertEqual(at(53), .newTap, "then 30 s")
        XCTAssertEqual(at(112), .none)
        XCTAssertEqual(at(113), .newTap, "then 60 s")
        var t = 113.0
        for _ in 0..<10 { t += 400; XCTAssertEqual(at(t), .newTap, "zeros alone never leave the tap") }
        XCTAssertEqual(at(t + ZeroWatch.maxPause - 1), .none, "never more often than maxPause once grown")
    }

    func testSoundStartsOver() {
        var w = ZeroWatch()
        let t0 = Date(timeIntervalSince1970: 1000)
        _ = w.update(now: t0, zero: true)
        XCTAssertEqual(w.update(now: t0.addingTimeInterval(8), zero: true), .newTap)
        XCTAssertEqual(w.update(now: t0.addingTimeInterval(9), zero: false), .none)
        XCTAssertEqual(w.update(now: t0.addingTimeInterval(10), zero: true), .none)
        XCTAssertEqual(w.update(now: t0.addingTimeInterval(18), zero: true), .newTap, "a new episode: a new tap first")
    }
}

final class LevelsTests: XCTestCase {
    func testScales() {
        XCTAssertEqual(Levels.meter(1), 1)
        XCTAssertEqual(Levels.meter(0.01), 0.2, accuracy: 0.001, "-40 dB: QuietMicWatch.loud")
        XCTAssertEqual(Levels.meter(0.001), 0, accuracy: 0.001, "-60 dB is below the meter")
        XCTAssertEqual(Levels.display(0.001), 0.3, accuracy: 0.001, "the waveform still shows -60 dB")
        XCTAssertEqual(Levels.display(0.1), 1, "-20 dB is the top of the waveform")
        XCTAssertTrue(Levels.isDigitalSilence(0))
        XCTAssertFalse(Levels.isDigitalSilence(0.0003), "a quiet room, about -70 dB")
    }
}

final class CalendarMatchTests: XCTestCase {
    let t = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ title: String, from: Double, to: Double, link: Bool = false, people: [CalendarEvent.Attendee] = [],
                       allDay: Bool = false) -> CalendarEvent {
        CalendarEvent(title: title, start: t.addingTimeInterval(from * 60), end: t.addingTimeInterval(to * 60),
                      isAllDay: allDay, attendees: people, hasCallLink: link)
    }

    func testPicksCallWithLinkOverLunchAndAllDay() {
        let lunch = event("Обед", from: -10, to: 50)
        let call = event("Созвон по релизу", from: 5, to: 35, link: true)
        let vacation = event("Отпуск", from: -600, to: 600, allDay: true)
        XCTAssertEqual(CalendarMatch.best([lunch, vacation, call], recordingStart: t), call)
        XCTAssertNil(CalendarMatch.best([event("Позже", from: 30, to: 60)], recordingStart: t), "starts in 30 minutes")
        XCTAssertNotNil(CalendarMatch.best([event("Затянулся", from: -70, to: -5)], recordingStart: t), "ended 5 minutes ago")
    }

}

final class QuietMicWatchTests: XCTestCase {
    func testTellsOnceWhenNeverLoud() {
        var w = QuietMicWatch()
        XCTAssertFalse(w.update(level: 0.1, seconds: 60))
        XCTAssertTrue(w.update(level: 0.1, seconds: 180))
        XCTAssertFalse(w.update(level: 0.1, seconds: 400), "once")
        var ok = QuietMicWatch()
        _ = ok.update(level: 0.6, seconds: 10)
        XCTAssertFalse(ok.update(level: 0, seconds: 500), "a normal voice was heard: silence is just listening")
    }
}
