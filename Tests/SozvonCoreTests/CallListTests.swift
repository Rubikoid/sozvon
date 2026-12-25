import XCTest
@testable import SozvonCore


final class CallListTests: XCTestCase {
    func testDayGroupsKeepOrderAcrossMidnight() throws {
        let cal = Calendar(identifier: .gregorian)
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 11, day: 5, minute: 1)))
        let dates: [Date?] = [now, now.addingTimeInterval(-120), now.addingTimeInterval(-30), nil]
        let labels = CallDays.Labels(today: "T", yesterday: "Y", undated: "U") { _ in "D" }
        let groups = CallDays.group(dates, date: { $0 }, now: now, calendar: cal, labels: labels)
        XCTAssertEqual(groups.map(\.0), ["T", "Y", "U"])
        XCTAssertEqual(groups.first?.1, [dates[0], dates[2]])
    }
}
