import Foundation

extension CallLibrary {
    /// Reprocess explicit legacy audio as a new call. Only capture metadata and
    /// the two original source tracks are read; no transcript or old project is imported.
    public func importCompatibleAudio(from directory: URL) throws -> UUID {
        let metadata = CallFile.read(directory)
        let times = TrackOffsets.times(of: directory)
        guard let micStart = times.micStart, let systemStart = times.systemStart,
              micStart.isFinite, systemStart.isFinite, times.micSeconds.isFinite, times.systemSeconds.isFinite,
              times.micSeconds > 0, times.systemSeconds > 0 else {
            throw LegacyAudioFailure(L("Не удалось прочитать исходные смещения двух дорожек."))
        }
        let sourceFiles = AudioSource.allCases.map { directory.appendingPathComponent($0.fileName) }
        for source in sourceFiles {
            let flags = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard flags.isRegularFile == true, let size = flags.fileSize, size >= AudioRetention.minTrackBytes else {
                throw LegacyAudioFailure(L("Нужны обе читаемые исходные дорожки: mic.m4a и system.m4a."))
            }
        }
        let created = (metadata["created_at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        let started = try created ?? directory.resourceValues(forKeys: [.creationDateKey]).creationDate ?? Date()
        let capture = try makeCapture()
        do {
            for source in sourceFiles {
                try FileManager.default.copyItem(at: source, to: capture.directory.appendingPathComponent(source.lastPathComponent))
            }
            try saveStopped(capture, startedAt: started, audio: times)
            return capture.id
        } catch {
            do { try FileManager.default.removeItem(at: capture.directory) }
            catch { NSLog("Could not remove a failed local import.") }
            throw error
        }
    }

    private struct LegacyAudioFailure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
        init(_ reason: String) { self.reason = reason }
    }
}
