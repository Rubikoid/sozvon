// Recording state: a single state machine instead of a set of flags.
//
//   idle ──begin──▶ starting ──started──▶ recording ──stop──▶ stopping ──finalized──▶ idle
//                      └──failed──▶ idle

import Foundation

public struct RecordingSession: Equatable, Sendable {
    public let capture: CallLibrary.Capture
    public let startedAt: Date
    public var dir: URL { capture.directory }

    public init(capture: CallLibrary.Capture, startedAt: Date) {
        self.capture = capture
        self.startedAt = startedAt
    }

    /// "12:34" or "1:02:03" since the recording started.
    public func elapsed(at now: Date = Date()) -> String {
        Call.clock(max(0, Int(now.timeIntervalSince(startedAt))), empty: "0:00")
    }
}

public enum RecordingState: Sendable {
    case idle
    /// Waiting for permissions and capture start: a second start isn't allowed.
    case starting(dir: URL)
    case recording(RecordingSession)
    /// Capture is stopping and files are being closed. App quit and capture failure wait on this task.
    case stopping(RecordingSession, finalize: Task<Void, Never>)

    public var canBegin: Bool { if case .idle = self { return true } else { return false } }
    public var isRecording: Bool { if case .recording = self { return true } else { return false } }
    public var isStarting: Bool { if case .starting = self { return true } else { return false } }
    public var isStopping: Bool { if case .stopping = self { return true } else { return false } }

    /// Recording is running or not yet finalized on disk.
    public var isCapturing: Bool { isRecording || isStopping }

    public var session: RecordingSession? {
        switch self {
        case .recording(let s), .stopping(let s, _): return s
        default: return nil
        }
    }

    public var finalizeTask: Task<Void, Never>? {
        if case .stopping(_, let t) = self { return t }
        return nil
    }
}

/// State transitions. Each method checks that the transition is allowed and returns false if not.
public struct RecordingMachine: Sendable {
    public private(set) var state: RecordingState = .idle

    public init() {}

    @discardableResult
    public mutating func begin(_ dir: URL) -> Bool {
        guard state.canBegin else { return false }
        state = .starting(dir: dir)
        return true
    }

    /// Capture started.
    @discardableResult
    public mutating func started(_ session: RecordingSession) -> Bool {
        guard case .starting(let dir) = state, dir == session.dir else { return false }
        state = .recording(session)
        return true
    }

    /// Start failed (no permissions, capture error).
    @discardableResult
    public mutating func startFailed() -> Bool {
        guard state.isStarting else { return false }
        state = .idle
        return true
    }

    /// Stop: the `finalize` task finishes writing the files from here. Returns the session.
    @discardableResult
    public mutating func stop(finalize: Task<Void, Never>) -> RecordingSession? {
        guard case .recording(let s) = state else { return nil }
        state = .stopping(s, finalize: finalize)
        return s
    }

    /// Release the recorder whether or not the catalogue write succeeded.
    @discardableResult
    public mutating func finalized() -> Bool {
        guard state.isStopping else { return false }
        state = .idle
        return true
    }
}
