// Locks. One app instance per data folder: two copies would write to the same calls and start
// two engine installs. A flock on <data>/.lock is held while the process lives (the kernel releases it).

import Foundation

public final class InstanceLock: Sendable {
    public let fd: Int32

    private init(fd: Int32) { self.fd = fd }

    /// Take the lock without waiting. Held by another copy (or the file can't be opened): nil.
    public static func acquire(in data: URL) -> InstanceLock? {
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let fd = open(data.appendingPathComponent(".lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        return InstanceLock(fd: fd)
    }

    /// Release before the process ends (for tests).
    public func release() {
        flock(fd, LOCK_UN)
        close(fd)
    }
}
