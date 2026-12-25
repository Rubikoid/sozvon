import Darwin
import Foundation

/// Persist the object, not only its path. A remount can change device numbers;
/// a stable volume UUID identifies the old volume when the filesystem supplies one.
struct LibraryAudioIdentity: Codable, Equatable, Sendable {
    let volume: String?
    let device: Int32
    let inode: UInt64
    let directoryInode: UInt64
    let bytes: Int64
    let modified: Int64
    let modifiedNS: Int64

    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        let parent = url.deletingLastPathComponent()
        var dir = stat()
        guard lstat(parent.path, &dir) == 0, (dir.st_mode & S_IFMT) == S_IFDIR else { return nil }
        volume = try? parent.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        device = info.st_dev
        inode = info.st_ino
        directoryInode = dir.st_ino
        bytes = info.st_size
        modified = Int64(info.st_mtimespec.tv_sec)
        modifiedNS = Int64(info.st_mtimespec.tv_nsec)
    }

    func onOriginalVolume(_ directory: URL) -> Bool {
        var info = stat()
        guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_ino == directoryInode else { return false }
        if let volume {
            return (try? directory.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) == volume
        }
        return info.st_dev == device
    }

    func matches(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && matchesFile(info) && onOriginalVolume(url.deletingLastPathComponent())
    }

    private func matchesFile(_ info: stat) -> Bool {
        (info.st_mode & S_IFMT) == S_IFREG && info.st_ino == inode && info.st_size == bytes
            && info.st_mtimespec.tv_sec == modified && info.st_mtimespec.tv_nsec == modifiedNS
    }

    /// Only unlink a regular recording from the original volume. In particular
    /// neither a directory nor a symlink substituted for mic.m4a is eligible.
    func unlinkRecording(_ url: URL) throws {
        let directory = url.deletingLastPathComponent()
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var opened = stat()
        var current = stat()
        guard fstat(fd, &opened) == 0, lstat(directory.path, &current) == 0,
              opened.st_ino == current.st_ino, opened.st_dev == current.st_dev,
              onOriginalVolume(directory) else { throw CocoaError(.fileReadNoSuchFile) }
        var info = stat()
        let name = url.lastPathComponent
        if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_dev == opened.st_dev, matchesFile(info) else { throw CocoaError(.fileWriteFileExists) }
            guard unlinkat(fd, name, 0) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } else if errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard onOriginalVolume(directory) else { throw CocoaError(.fileReadNoSuchFile) }
    }
}
