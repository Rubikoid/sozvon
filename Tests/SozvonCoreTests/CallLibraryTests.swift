import XCTest
@testable import SozvonCore

final class CallLibraryTests: XCTestCase {
    private func temporaryRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testFinalizeFixtureAndReopenWithStableIDAndOffsets() throws {
        let root = try temporaryRoot()
        let library = try CallLibrary(root: root)
        let capture = try library.makeCapture()
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/speaker-turns")
        for source in AudioSource.allCases {
            try FileManager.default.copyItem(at: fixture.appendingPathComponent(source.fileName),
                                             to: capture.directory.appendingPathComponent(source.fileName))
        }
        let startedAt = Date(timeIntervalSince1970: 22)
        let audio = AudioTimes(micStart: 201, systemStart: 200, micSeconds: 25, systemSeconds: 25)
        try library.saveStopped(capture, startedAt: startedAt, audio: audio)
        try library.saveStopped(capture, startedAt: startedAt + 10, audio: AudioTimes())
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.directory.appendingPathComponent("call.json").path))
        XCTAssertNotEqual(capture.id.uuidString, capture.directory.lastPathComponent)

        let reopened = try CallLibrary(root: root)
        XCTAssertEqual(try reopened.calls(), [LibraryCall(id: capture.id, startedAt: startedAt, duration: 26)])
        let tracks = try reopened.tracks(for: capture.id)
        XCTAssertEqual(tracks.map(\.source), [.mic, .system])
        XCTAssertEqual(tracks.map(\.offset), [1, 0])
        XCTAssertEqual(tracks.map(\.duration), [25, 25])
        XCTAssertTrue(tracks.allSatisfy(\.available))
        XCTAssertEqual(try reopened.tracks(for: UUID()), [])
    }

    func testMissingTrackAndDisconnectionDoNotRemoveTheCall() throws {
        let library = try CallLibrary(root: temporaryRoot())
        let capture = try library.makeCapture()
        let mic = capture.directory.appendingPathComponent("mic.m4a")
        try Data([44]).write(to: mic)
        try library.saveStopped(capture, startedAt: Date(), audio: AudioTimes(micStart: 100, micSeconds: 5))
        let tracks = try library.tracks(for: capture.id)
        XCTAssertTrue(tracks[0].available)
        XCTAssertEqual(tracks[1].captureIssue, .missing)
        try FileManager.default.removeItem(at: mic)
        XCTAssertFalse(tracks[0].available)
        XCTAssertEqual(try library.calls().map(\.id), [capture.id])
    }

    func testFinalizeFailureRollsBackAndKeepsAudio() throws {
        let library = try CallLibrary(root: temporaryRoot())
        let capture = try library.makeCapture()
        let mic = capture.directory.appendingPathComponent("mic.m4a")
        try Data([44]).write(to: mic)
        try library.database.execute("""
            CREATE TRIGGER blocked_track BEFORE INSERT ON tracks
            WHEN NEW.source = 'system' BEGIN SELECT RAISE(ABORT, 'write failure'); END
            """)
        XCTAssertThrowsError(try library.saveStopped(capture, startedAt: Date(), audio: AudioTimes()))
        XCTAssertEqual(try library.calls(), [])
        XCTAssertEqual(try library.tracks(for: capture.id), [])
        XCTAssertEqual(try Data(contentsOf: mic), Data([44]))
        try library.database.execute("DROP TRIGGER blocked_track")
        try library.saveStopped(capture, startedAt: Date(), audio: AudioTimes(micStart: .nan, micSeconds: 5))
        XCTAssertEqual(try library.tracks(for: capture.id).first?.captureIssue, .invalidTiming)
    }
}
