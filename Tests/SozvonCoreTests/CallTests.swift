import Foundation
import XCTest
@testable import SozvonCore

final class CallFormatTests: XCTestCase {
    func testCallsCount() {
        XCTAssertEqual(Call.callsCount(1, language: "ru"), "1 звонок")
        XCTAssertEqual(Call.callsCount(3, language: "ru"), "3 звонка")
        XCTAssertEqual(Call.callsCount(12, language: "ru"), "12 звонков")
        XCTAssertEqual(Call.callsCount(21, language: "ru"), "21 звонок")
        XCTAssertEqual(Call.callsCount(111, language: "ru"), "111 звонков")
        XCTAssertEqual(Call.callsCount(1, language: "en"), "1 call")
        XCTAssertEqual(Call.callsCount(12, language: "en"), "12 calls")
    }

    func testClock() {
        XCTAssertEqual(Call.clock(0), "")
        XCTAssertEqual(Call.clock(0, empty: "0:00"), "0:00")
        XCTAssertEqual(Call.clock(754), "12:34")
        XCTAssertEqual(Call.clock(3723), "1:02:03")
    }
}
