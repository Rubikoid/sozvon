import AppKit
import SozvonCore
import SwiftUI
import XCTest
@testable import Sozvon

final class HostedUITests: XCTestCase {
    @MainActor
    private func speakerWindow(_ name: String) throws -> (NSWindow, NSHostingController<LibraryCallsView>, UUID) {
        // Don't change the three drafts (or the selected row) used by the navigation tests.
        let root = try XCTUnwrap(Paths.explicitLibraryRoot).deletingLastPathComponent()
        let library = try CallLibrary(root: root.appendingPathComponent(name))
        let call = try seedTranscript(library)
        let model = LibraryCallsModel(library)
        let host = NSHostingController(rootView: LibraryCallsView(model: model))
        host.sceneBridgingOptions = [.toolbars, .title]
        #if SOZVON_BACKGROUND_TESTS
        let window = BackgroundTestWindow(contentViewController: host)
        #else
        let window = NSWindow(contentViewController: host)
        #endif
        window.isReleasedWhenClosed = false
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 960, height: 640))
        #if SOZVON_BACKGROUND_TESTS
        BackgroundTestWindow.present(window)
        #else
        window.makeKeyAndOrderFront(nil)
        #endif
        return (window, host, call)
    }

    @MainActor
    func testTranscriptSpeakerRecognition() async throws {
        let (window, host, call) = try speakerWindow("speakers")
        defer { window.close() }
        let model = host.rootView.model
        let library = model.library
        model.openCall(call)
        try await waitFor("speaker labels") {
            host.view.descendant(TranscriptTextView.self)?.string.contains("Собеседник 3\u{202F}?:") == true
        }
        let text = try XCTUnwrap(host.view.descendant(TranscriptTextView.self))
        let name = NSRange(try XCTUnwrap(text.string.range(of: "Аня")), in: text.string)
        let storage = try XCTUnwrap(text.textStorage)
        let tip = try XCTUnwrap(storage.attribute(.toolTip, at: name.location, effectiveRange: nil) as? String)
        XCTAssertTrue(tip.contains("автоматически"))
        XCTAssertTrue(tip.contains("Голос сохранён"))
        let dotted = NSUnderlineStyle.single.union(.patternDot).rawValue
        XCTAssertEqual(storage.attribute(.underlineStyle, at: name.location, effectiveRange: nil) as? Int, dotted)
        XCTAssertNil(storage.attribute(.underlineStyle, at: NSMaxRange(name), effectiveRange: nil))
        let color = try XCTUnwrap(storage.attribute(.foregroundColor, at: name.location, effectiveRange: nil) as? NSColor)
        model.jump = LibraryJump(call: call, position: 9, play: false)
        try await waitFor("highlighted transcript row") { text.current == 2 }
        try await shot(window, "transcript-light")
        window.appearance = NSAppearance(named: .darkAqua)
        try await shot(window, "transcript-dark")

        // Confirm exactly the same name and sample. Only the recognition state changes.
        let link = try XCTUnwrap(library.voiceLinks(in: call).first { !$0.confirmed })
        try library.setVoice(link.voice, for: link.speaker, in: call)
        model.refreshDetail()
        try await waitFor("confirmed name without dots") {
            storage.attribute(.underlineStyle, at: name.location, effectiveRange: nil) == nil
        }
        XCTAssertEqual(storage.attribute(.foregroundColor, at: name.location, effectiveRange: nil) as? NSColor, color)
        let updated = try XCTUnwrap(storage.attribute(.toolTip, at: name.location, effectiveRange: nil) as? String)
        XCTAssertTrue(updated.contains("подтверждено вручную"))
        try await shot(window, "transcript-confirmed")

        // Reject the candidates without assigning a name or changing the transcript.
        let voices = try library.transcriptVoices(in: call)
        let candidate = try XCTUnwrap(voices.suggested.first)
        try library.setVoice(nil, for: candidate, in: call)
        model.refreshDetail()
        try await waitFor("suggestion removed") { text.string.contains("Собеседник 3:") }
    }

    @MainActor
    func testLinkedCallAndVoiceDeletion() async throws {
        let (window, host, call) = try speakerWindow("voice-deletion")
        defer { window.close() }
        let model = host.rootView.model
        let library = model.library
        model.reload()
        model.section = .voices
        try await waitFor("voice card") { host.view.descendant(NSTextField.self)?.stringValue == "Аня" }
        try await shot(window, "voice-links")

        func openConfirmation() async throws -> NSWindow {
            try await click(NSPoint(x: 867, y: window.frame.height - 83), in: window)
            try await waitFor("voice deletion confirmation") { window.attachedSheet != nil }
            return try XCTUnwrap(window.attachedSheet)
        }
        let prompt = try await openConfirmation()
        try await shot(prompt, "voice-cancel")
        try await click(NSPoint(x: 90, y: 35), in: prompt)
        try await waitFor("cancel") { window.attachedSheet == nil }
        XCTAssertEqual(try library.voices().count, 3)

        window.appearance = NSAppearance(named: .darkAqua)
        try await shot(window, "voice-links-dark")
        // Click the date text, outside the 24 pt square left by an empty label.
        try await click(NSPoint(x: 535, y: window.frame.height - 444), in: window)
        try await waitFor("linked call") {
            model.section == .calls && model.selection == call && model.openAudioCall == call
        }
        try await shot(window, "voice-linked-call")
        model.section = .voices
        try await waitFor("return to voice card") { host.view.descendant(NSTextField.self)?.stringValue == "Аня" }
        try await shot(window, "voice-return")
        let sheet = try await openConfirmation()
        try await shot(sheet, "voice-confirm")
        let confirm = NSPoint(x: sheet.frame.width - 90, y: 35)
        #if SOZVON_BACKGROUND_TESTS
        // AppKit ignores a first click on destructive controls in an inactive window.
        try await click(confirm, in: sheet, modifiers: .command)
        #else
        try await click(confirm, in: sheet)
        #endif
        try await waitFor("next voice") {
            window.attachedSheet == nil && host.view.descendant(NSTextField.self)?.stringValue == "Елена"
        }
        XCTAssertEqual(try library.voices().compactMap(\.name), ["Елена", "Илья"])
        try await shot(window, "voice-remaining")
        model.openCall(call)
        try await waitFor("unnamed speaker") {
            host.view.descendant(TranscriptTextView.self)?.string.contains("Собеседник 1:") == true
        }
        try await shot(window, "voice-transcript")
    }

    private func seedTranscript(_ library: CallLibrary) throws -> UUID {
        let capture = try library.makeCapture()
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Tests/Fixtures/speaker-turns")
        for source in AudioSource.allCases {
            try FileManager.default.copyItem(at: fixtures.appendingPathComponent(source.fileName),
                                             to: capture.directory.appendingPathComponent(source.fileName))
        }
        let call = capture.id
        try library.saveStopped(capture, startedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                audio: AudioTimes(micStart: 0, systemStart: 0, micSeconds: 25, systemSeconds: 25), marks: [18])
        var draft = LibraryCallContext()
        draft.topic = "Планирование демо"
        XCTAssertTrue(try library.confirm(draft, for: call))
        let rows: [(Double, String, String)] = [
            (2, "me", "На какое время ставим демо?"), (5, "A", "Давайте в четверг после обеда."),
            (9, "B", "В три у меня встреча. В четыре свободен."), (14, "C", "Я тоже могу в четыре."),
            (16, "D", "Мне подходит."), (18, "me", "Тогда в четверг в четыре. Ань, пришлёшь ссылку?"),
            (22, "A", "Да, сейчас разошлю приглашения."), (24, "B", "А я подготовлю стенд.")
        ]
        let turns = rows.filter { $0.1 != "me" }.map { start, label, _ in
            SpeakerInterval(source: .system, start: start, end: start + 0.8, label: label)
        }
        let words = rows.map { start, label, text in
            SpeechWord(source: label == "me" ? .mic : .system, start: start, end: start + 0.8, text: text)
        }
        for result in [SpeechResult(), SpeechResult(intervals: turns), SpeechResult(words: words), SpeechResult(), SpeechResult()] {
            let job = try XCTUnwrap(library.claimNextStep())
            XCTAssertTrue(try library.finish(job, result: result, model: "fixture", revision: "test"))
        }
        let ids = try XCTUnwrap(library.transcript(for: call)).speakers
        guard ids.count == 4 else { throw CocoaError(.fileReadCorruptFile) }
        let clip = LibraryVoiceClip(source: .system, start: 5, end: 6, file: capture.directory.appendingPathComponent("system.m4a"))
        func fingerprint(_ vector: [Double]) -> LibraryVoicePrint { .init(model: "test", values: vector, seconds: 1) }
        for (name, vector) in [("Аня", [1.0, 0]), ("Елена", [0.0, 1])] {
            let voice = try library.createVoice(name: name)
            try library.addVoiceSample(.init(voice: voice, call: call, clips: [clip], fingerprint: fingerprint(vector)))
        }
        try library.reconsiderVoice(fingerprint([1, 0]), for: ids[0], in: call)
        try library.setVoice(library.createVoice(name: "Илья"), for: ids[1], in: call)
        try library.reconsiderVoice(fingerprint([1, 1]), for: ids[2], in: call)
        return call
    }

    @MainActor
    func testCallSwitching() async throws {
        let window = try await callsWindow()
        let host = try XCTUnwrap(window.contentViewController as? NSHostingController<LibraryCallsView>)
        let model = host.rootView.model
        try await waitFor("three calls below the day header") {
            host.view.descendant(NSTableView.self)?.numberOfRows == 4
        }
        let table = try XCTUnwrap(host.view.descendant(NSTableView.self))
        let calls = model.calls.sorted { $0.startedAt > $1.startedAt }
        let titles = try calls.map { try model.library.pipeline(for: $0.id)?.context.topic }
        XCTAssertEqual(titles, ["Test call B", "Test call A", "Standalone"])

        for (index, row) in [2, 1, 2, 3, 2].enumerated() {
            let id = try XCTUnwrap(calls.dropFirst(row - 1).first?.id)
            XCTAssertNotEqual(model.openAudioCall, id)
            var previous = NSRect.zero
            // SwiftUI reports the rows before AppKit knows their actual heights.
            try await waitFor("stable visible row \(row)") {
                guard let view = table.rowView(atRow: row, makeIfNecessary: false) else { return false }
                let rect = view.convert(view.visibleRect, to: nil)
                defer { previous = rect }
                return !rect.isEmpty && rect == previous
            }
            let point = NSPoint(x: previous.midX, y: previous.midY)
            XCTAssertEqual(table.row(at: table.convert(point, from: nil)), row)
            #if SOZVON_BACKGROUND_TESTS
            // Command-click selects a row without first activating the window.
            try await click(point, in: window, modifiers: .command)
            #else
            try await click(point, in: window)
            #endif
            // openAudioCall is set by LibraryCallDetail.onAppear, not by List selection.
            try await waitFor("row \(row) and its detail card") {
                table.selectedRow == row && model.selection == id && model.openAudioCall == id
            }
            try await shot(window, "calls-\(index + 1)")
        }
    }

    @MainActor
    func testLibraryNavigation() async throws {
        let window = try await callsWindow()
        let host = try XCTUnwrap(window.contentViewController as? NSHostingController<LibraryCallsView>)
        for section in [LibraryWindowSection.voices, .commitments, .calls, .projects] {
            let index = try XCTUnwrap(LibraryWindowSection.allCases.firstIndex(of: section))
            // The four SwiftUI sidebar buttons are 26 pt tall, spaced by 2 pt, below a 6 pt inset.
            let y = window.contentLayoutRect.maxY - 6 - 13 - CGFloat(index * 28)
            try await click(NSPoint(x: 100, y: y), in: window)
            try await waitFor(section.title) {
                host.rootView.model.section == section && window.title == section.title
            }
            try await shot(window, "section-\(section)")
        }
        // The trailing + toolbar button opens a blank project, not the seeded one.
        let area = window.contentLayoutRect
        let point = NSPoint(x: area.maxX - 28, y: (window.frame.height + area.maxY) / 2)
        try await click(point, in: window)
        try await waitFor("new project editor") { window.attachedSheet != nil }
        let editor = try XCTUnwrap(window.attachedSheet)
        defer { window.endSheet(editor) }
        try await shot(editor, "new-project")
        XCTAssertNotNil(editor.contentView?.descendant(NSTextField.self))
    }

    @MainActor
    func testSettingsTabs() async throws {
        try appMenu(",")
        let window = try XCTUnwrap(WindowsRegistry.shared.window("library-settings"))
        defer { window.close() }
        let tabs = try XCTUnwrap(window.contentViewController as? NSTabViewController)
        try await waitFor("Settings toolbar") { window.toolbar?.visibleItems?.count ?? 0 >= 4 }
        let toolbar = try XCTUnwrap(window.toolbar)
        try await shot(window, "settings-general")
        func select(_ tab: SettingsTab) throws {
            let item = try XCTUnwrap(toolbar.items.first { $0.label == tab.title }, tab.title)
            let action = try XCTUnwrap(item.action)
            XCTAssertTrue(NSApp.sendAction(action, to: item.target, from: item))
        }
        var recognition: NSBitmapImageRep?
        for tab in [SettingsTab.recognition, .assistants, .about] {
            try select(tab)
            try await waitFor(tab.title) { window.title == tab.title }
            try await Task.sleep(for: .milliseconds(450))
            let first = try await shot(window, "settings-\(tab)")
            if tab == .recognition { recognition = first }
            let height = window.frame.height
            try select(.general)
            try await waitFor("General") { window.title == SettingsTab.general.title }
            try await Task.sleep(for: .milliseconds(400))
            try select(tab)
            try await Task.sleep(for: .milliseconds(450))
            let second = try await shot(window, "settings-\(tab)-again")
            XCTAssertEqual(window.title, tab.title)
            XCTAssertEqual(window.frame.height, height, accuracy: 4)
            XCTAssertLessThanOrEqual(try topBandDifference(first, second), 2, tab.title)
        }

        // Interrupt resizes, then check the last visible pane, not just its toolbar selection.
        for tab in [SettingsTab.general, .about, .recognition, .assistants, .general, .recognition] {
            try select(tab)
            try await Task.sleep(for: .milliseconds(60))
        }
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(tabs.selectedTabViewItemIndex, 1)
        XCTAssertEqual(window.title, SettingsTab.recognition.title)
        let rapid = try await shot(window, "settings-rapid")
        XCTAssertLessThanOrEqual(try topBandDifference(XCTUnwrap(recognition), rapid), 2)
    }

    @MainActor
    func testCapsuleDragDoesNotRecord() async throws {
        let delegate = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        let model = delegate.panel.model
        let panel = try XCTUnwrap(NSApp.windows.first {
            $0.isVisible && $0.styleMask.contains(.nonactivatingPanel) && $0.level == .floating
        })
        let origin = panel.frame.origin
        let record = model.onRecord
        var presses = 0
        model.onRecord = { presses += 1 }
        defer {
            model.onRecord = record
            panel.setFrameOrigin(origin)
        }
        let label = NSPoint(x: panel.frame.width * 0.62, y: panel.frame.height / 2)
        try await shot(panel, "capsule")
        // Simulate the displacement normally made by WindowServer during the press.
        // Keep the real panel mouse monitor and SwiftUI gesture, but never open a microphone.
        try await click(label, in: panel) {
            panel.setFrameOrigin(NSPoint(x: origin.x - 100, y: origin.y - 60))
        }
        XCTAssertTrue(model.wasDragged())
        XCTAssertEqual(presses, 0)
        try await click(label, in: panel)
        try await waitFor("a plain click on Record") { presses == 1 }
    }

    @MainActor
    private func appMenu(_ key: String) throws {
        let menu = try XCTUnwrap(NSApp.mainMenu?.items.first?.submenu)
        let index = try XCTUnwrap(menu.items.firstIndex { $0.keyEquivalent == key })
        menu.performActionForItem(at: index)
    }

    @MainActor
    private func callsWindow() async throws -> NSWindow {
        // Do not depend on whether the navigation test ran first.
        try appMenu("l")
        let window = try XCTUnwrap(WindowsRegistry.shared.window("local-calls"))
        try await waitFor("calls window ready") {
            guard window.title == LibraryWindowSection.calls.title else { return false }
            #if SOZVON_BACKGROUND_TESTS
            return window.isVisible && !NSApp.isActive
            #else
            return window.isKeyWindow && NSApp.isActive
            #endif
        }
        return window
    }

    @MainActor
    private func waitFor(_ label: String, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard .now < deadline else {
                if let window = NSApp.keyWindow ?? NSApp.mainWindow ?? WindowsRegistry.shared.window("local-calls") {
                    try await shot(window, "timeout-\(label)")
                }
                throw Timeout(waitingFor: label)
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private struct Timeout: LocalizedError {
        let waitingFor: String
        var errorDescription: String? { "Timed out waiting for \(waitingFor)" }
    }

    @MainActor
    private func click(_ point: NSPoint, in window: NSWindow, modifiers: NSEvent.ModifierFlags = [],
                       whilePressed: @escaping @MainActor @Sendable () -> Void = {}) async throws {
        let number = window.windowNumber
        @Sendable func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: number,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
        }
        let down = try XCTUnwrap(event(.leftMouseDown))
        // AppKit can start a nested tracking loop on mouse-down.
        let release = Timer(fire: Date(timeIntervalSinceNow: 0.07), interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated {
                whilePressed()
                if let up = event(.leftMouseUp) { NSApp.postEvent(up, atStart: false) }
                else { XCTFail("Cannot create mouse-up event") }
            }
        }
        RunLoop.main.add(release, forMode: .common)
        NSApp.sendEvent(down)
        try await waitFor("mouse-up") { !release.isValid }
        try await Task.sleep(for: .milliseconds(50))
    }

    @MainActor @discardableResult
    private func shot(_ window: NSWindow, _ name: String) async throws -> NSBitmapImageRep {
        try await Task.sleep(for: .milliseconds(120))
        #if SOZVON_BACKGROUND_TESTS
        XCTAssertFalse(NSApp.isActive, name)
        XCTAssertEqual(window.alphaValue, 0, name)
        XCTAssertTrue(window.ignoresMouseEvents, name)
        #endif
        let frame = try XCTUnwrap(window.contentView?.superview)
        frame.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
        frame.cacheDisplay(in: frame.bounds, to: image)
        let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        let root = try XCTUnwrap(Paths.explicitLibraryRoot).deletingLastPathComponent()
        try png.write(to: root.appendingPathComponent("attachments/\(name).png"))
        if !CommandLine.arguments.contains("--run-hosted-tests") {
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        return image
    }

    // A tab used to gain a blurred strip below the toolbar on its first visit.
    private func topBandDifference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) throws -> Double {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh else { return 255 }
        var sum = 0.0
        var samples = 0
        for y in stride(from: a.pixelsHigh * 12 / 100, to: a.pixelsHigh * 35 / 100, by: 2) {
            for x in stride(from: 0, to: a.pixelsWide, by: 4) {
                let p = try XCTUnwrap(a.colorAt(x: x, y: y))
                let q = try XCTUnwrap(b.colorAt(x: x, y: y))
                sum += abs(p.redComponent - q.redComponent) + abs(p.greenComponent - q.greenComponent)
                    + abs(p.blueComponent - q.blueComponent)
                samples += 1
            }
        }
        return 255 * sum / Double(samples * 3)
    }
}

private extension NSView {
    func descendant<T: NSView>(_ type: T.Type) -> T? {
        if let self = self as? T { return self }
        for view in subviews {
            if let found = view.descendant(type) { return found }
        }
        return nil
    }
}
