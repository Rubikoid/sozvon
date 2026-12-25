// The hosted test executable uses the app's real delegate, windows and event loop.
// Only this target seeds fixtures and links XCTest. It must never open the user's library.
import AppKit
import SozvonCore
import XCTest

#if SOZVON_BACKGROUND_TESTS
/// Keep the window attached for SwiftUI layout, local events and cacheDisplay.
/// Make it transparent and click-through *before* AppKit orders it, including sheets.
@MainActor
final class BackgroundTestWindow: NSWindow {
    private static func prepare(_ window: NSWindow) {
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
    }

    static func present(_ window: NSWindow) {
        prepare(window)
        window.orderBack(nil)
    }

    override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        Self.prepare(sheetWindow)
        super.beginSheet(sheetWindow, completionHandler: handler)
    }
}
#endif

func seedLibrary(at root: URL) throws {
    let library = try CallLibrary(root: root)
    var project = LibraryProject()
    project.title = "Demo"
    try library.saveProject(project)
    for (index, title) in ["Standalone", "Test call A", "Test call B"].enumerated() {
        let capture = try library.makeCapture()
        let date = Date(timeIntervalSince1970: 1_700_000_000 + Double(index * 60))
        try library.saveStopped(capture, startedAt: date, audio: AudioTimes())
        var draft = LibraryCallContext()
        draft.topic = title
        draft.project = index == 0 ? nil : project.id
        try library.saveDraft(draft, for: capture.id)
    }
}

// In Seatbelt, xcodebuild can build the TEST_HOST but can't contact testmanagerd.
// Run the very same embedded test class, not a second implementation of the scenarios.
private func runHostedSuite() -> Never {
    do {
        guard let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent("SozvonHosted.xctest"),
              let bundle = Bundle(url: url) else { throw CocoaError(.fileNoSuchFile) }
        try bundle.loadAndReturnError()
        guard let tests = NSClassFromString("SozvonHosted.HostedUITests") as? XCTestCase.Type else {
            fputs("Missing HostedUITests in SozvonHosted.xctest\n", stderr)
            exit(1)
        }
        let suite = XCTestSuite(forTestCaseClass: tests)
        suite.run()
        guard let run = suite.testRun, run.hasSucceeded, run.executionCount > 0,
              run.executionCount == suite.testCaseCount, run.skipCount == 0 else { exit(1) }
        exit(0)
    } catch {
        fputs("Cannot load hosted tests: \(error)\n", stderr)
        exit(1)
    }
}

MainActor.assumeIsolated {
    guard Bundle.main.bundleIdentifier == "io.github.rubikoid.sozvon.hosted",
          let root = Paths.explicitLibraryRoot, !FileManager.default.fileExists(atPath: root.path) else {
        fputs("Expected a fresh library from tools/uitest.sh\n", stderr)
        exit(64)
    }
    do {
        try seedLibrary(at: root)
    } catch {
        fputs("Cannot prepare hosted fixtures: \(error)\n", stderr)
        exit(1)
    }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    #if SOZVON_BACKGROUND_TESTS
    // Checking only at the end of a test would miss a momentary focus steal.
    _ = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: app, queue: .main) { _ in
        fputs("Background UI test host became active\n", stderr)
        exit(1)
    }
    #endif
    // Use the app's default sizes, not a previous run's saved window positions.
    NSWindow.removeFrame(usingName: "SozvonLibraryCalls")
    NSWindow.removeFrame(usingName: "SozvonPanel2")
    app.appearance = NSAppearance(named: .aqua)
    app.applicationIconImage = NSImage(named: "AppIcon")
    if CommandLine.arguments.contains("--run-hosted-tests") {
        // XCTest needs to drive a nested run loop; don't invoke it from a main-queue block.
        Timer.scheduledTimer(withTimeInterval: 0, repeats: false) { _ in runHostedSuite() }
    }
    app.run()
}
