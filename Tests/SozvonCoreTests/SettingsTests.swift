import Foundation
import XCTest
@testable import SozvonCore

@MainActor
final class SettingsTests: TempDirTestCase {
    func testSilenceAlertsDefaultOnAndFollowTheKey() throws {
        let suite = "sozvon.tests.silence.\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        XCTAssertTrue(SilenceAlerts.isEnabled(in: d), "on by default")
        d.set(false, forKey: SilenceAlerts.key)
        XCTAssertFalse(SilenceAlerts.isEnabled(in: d), "off when the key says so")
        d.set(true, forKey: SilenceAlerts.key)
        XCTAssertTrue(SilenceAlerts.isEnabled(in: d))
    }
}
