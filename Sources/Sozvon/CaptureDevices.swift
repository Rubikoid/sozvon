import Foundation
import os

protocol CaptureDevice: AnyObject, Sendable {
    func stop()
}

/// Audio APIs can block while opening an I/O device. Each source has its own serial lane, so neither
/// opening nor releasing it holds the main actor or interrupts the other source.
final class CaptureDeviceLane: Sendable {
    struct OpenTimeout: Error {}

    final class Connection: Sendable {
        private let device: OSAllocatedUnfairLock<(any CaptureDevice)?>
        private let queue: DispatchQueue

        init(_ device: any CaptureDevice, queue: DispatchQueue) {
            self.device = OSAllocatedUnfairLock(initialState: device)
            self.queue = queue
        }

        func close(_ stopped: (@Sendable () -> Void)? = nil) {
            guard let device = takeDevice() else { stopped?(); return }
            queue.async {
                device.stop()
                stopped?()
            }
        }

        fileprivate func closeOnLane() { takeDevice()?.stop() }

        private func takeDevice() -> (any CaptureDevice)? {
            device.withLock { device in
                defer { device = nil }
                return device
            }
        }

        deinit { close() }
    }

    private let queue: DispatchQueue
    private let timeout: Duration

    init(_ label: String, timeout: Duration = .seconds(10)) {
        queue = DispatchQueue(label: label)
        self.timeout = timeout
    }

    func open(_ makeDevice: @escaping @Sendable () throws -> any CaptureDevice) async throws -> Connection {
        try Task.checkCancellation()
        let pending = OSAllocatedUnfairLock(initialState: true)
        let (stream, completion) = AsyncThrowingStream<Connection, Error>.makeStream()
        let timer = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            completion.finish(throwing: OpenTimeout())
        }
        defer {
            timer.cancel()
            pending.withLock { $0 = false }
            completion.finish()
        }
        queue.async { [queue] in
            guard pending.withLock({ $0 }) else { return }
            do {
                let connection = Connection(try makeDevice(), queue: queue)
                if case .terminated = completion.yield(connection) {
                    // The stop/timeout was already returned to the UI. Release the late handle
                    // before opening anything else on this lane.
                    connection.closeOnLane()
                }
                completion.finish()
            } catch {
                completion.finish(throwing: error)
            }
        }
        var iterator = stream.makeAsyncIterator()
        guard let connection = try await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return connection
    }

    /// Normal stops wait for hardware as well as files. If HAL is blocked, the input is already
    /// detached from the sink and its queued release still precedes the next open on that lane.
    static func close(_ connections: [Connection]) async {
        let (stream, completion) = AsyncStream<Void>.makeStream()
        let group = DispatchGroup()
        for connection in connections {
            group.enter()
            connection.close { group.leave() }
        }
        group.notify(queue: .global()) { completion.finish() }
        let timer = Task {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            RecorderLog.write("audio device release still pending")
            completion.finish()
        }
        for await _ in stream {}
        timer.cancel()
    }
}
