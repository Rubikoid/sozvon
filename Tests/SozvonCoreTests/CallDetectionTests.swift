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
        XCTAssertTrue(CallApps.contains(zoom))
        XCTAssertTrue(CallApps.contains(chromeHelper))
        // The WebKit GPU process is shared by every WebKit app: Safari only while Safari runs.
        let gpu = MicClient(pid: 1, bundleID: "com.apple.WebKit.GPU")
        XCTAssertTrue(CallApps.contains(gpu, safariRunning: true))
        XCTAssertFalse(CallApps.contains(gpu, safariRunning: false))
        XCTAssertFalse(CallApps.contains(gpu))
        XCTAssertTrue(CallApps.contains(MicClient(pid: 1, bundleID: "ru.keepcoder.Telegram")))
        XCTAssertTrue(CallApps.contains(MicClient(pid: 1, bundleID: "ru.trueconf.client")))
        XCTAssertTrue(CallApps.contains(faceTimeDaemon))
        XCTAssertFalse(CallApps.contains(siri))
        XCTAssertFalse(CallApps.contains(dictation))
        XCTAssertFalse(CallApps.contains(MicClient(pid: 1, bundleID: "us.zoomer")), "a prefix must end at a dot")
    }
}
