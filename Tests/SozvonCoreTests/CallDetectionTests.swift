import Foundation
import XCTest
@testable import SozvonCore

private let zoom = MicClient(pid: 100, bundleID: "us.zoom.xos")
private let chromeHelper = MicClient(pid: 200, bundleID: "com.google.Chrome.helper")
private let siri = MicClient(pid: 300, bundleID: "com.apple.SiriNCService")
private let dictation = MicClient(pid: 301, bundleID: "com.apple.SpeechRecognitionCore.speechrecognitiond")
private let faceTimeDaemon = MicClient(pid: 400, bundleID: "", processName: "avconferenced")

final class CallDetectorTests: XCTestCase {
    func testKnownAppsAndHelpers() {
        XCTAssertEqual(CallApps.app(for: zoom)?.name, "Zoom")
        XCTAssertEqual(CallApps.app(for: chromeHelper)?.name, "Chrome")
        // The WebKit GPU process is shared by every WebKit app: Safari only while Safari runs.
        let gpu = MicClient(pid: 1, bundleID: "com.apple.WebKit.GPU")
        XCTAssertEqual(CallApps.app(for: gpu, safariRunning: true)?.name, "Safari")
        XCTAssertNil(CallApps.app(for: gpu, safariRunning: false))
        XCTAssertNil(CallApps.app(for: gpu))
        XCTAssertEqual(CallApps.app(for: MicClient(pid: 1, bundleID: "ru.keepcoder.Telegram"))?.name, "Telegram")
        XCTAssertEqual(CallApps.app(for: MicClient(pid: 1, bundleID: "ru.trueconf.client"))?.name, "TrueConf")
        XCTAssertEqual(CallApps.app(for: faceTimeDaemon)?.name, "FaceTime")
        XCTAssertNil(CallApps.app(for: siri))
        XCTAssertNil(CallApps.app(for: dictation))
        XCTAssertNil(CallApps.app(for: MicClient(pid: 1, bundleID: "us.zoomer")), "a prefix must end at a dot")
    }
}
