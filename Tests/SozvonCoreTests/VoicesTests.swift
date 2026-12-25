import Foundation
import XCTest
@testable import SozvonCore

final class VoicesTests: TempDirTestCase {
    func testGenericLabels() {
        for n in ["Собеседник", "Собеседник 2", "собеседник 12", "Speaker", "Speaker 3", "Speaker N", "SPEAKER_00",
                  "Спикер 1", "Спикер ?", "Я", "Me", "me", "Я + собеседники", "Аня + others", "", "  "] {
            XCTAssertTrue(Voices.isGenericLabel(n), n)
        }
        XCTAssertTrue(Voices.isGenericLabel("аня", me: "Аня"), "the user's own name")
        for n in ["Олег", "Speaker Smith", "Собеседница Анна", "Mei", "Яна"] {
            XCTAssertFalse(Voices.isGenericLabel(n, me: "Аня"), n)
        }
        XCTAssertTrue(Voices.isGenericLabel("Борис", me: "Boris"))
        XCTAssertTrue(Voices.sameName("Борис", " boris "))
        XCTAssertFalse(Voices.sameName("", ""))
        XCTAssertFalse(Voices.sameName("Борис", "Влад"))
    }

}
