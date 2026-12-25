import AVFoundation
import SozvonCore

@MainActor
enum LibraryVoiceExporter {
    static func clips(_ spans: [VoiceSpeechSpan], tracks: [LibraryTrack], library: CallLibrary) async throws -> [LibraryVoiceClip] {
        let dir = library.root.appendingPathComponent("voice-samples").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var clips: [LibraryVoiceClip] = []
        do {
            for (i, span) in spans.enumerated() {
                guard let track = tracks.first(where: { $0.source == span.source && $0.available }),
                      let export = AVAssetExportSession(asset: AVURLAsset(url: track.url),
                                                        presetName: AVAssetExportPresetAppleM4A) else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
                let start = max(0, span.start - track.offset)
                let end = min(track.duration, span.end - track.offset)
                guard end > start else { throw CocoaError(.fileReadCorruptFile) }
                export.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 48000),
                                               end: CMTime(seconds: end, preferredTimescale: 48000))
                let out = dir.appendingPathComponent("\(i).m4a")
                try await export.export(to: out, as: .m4a)
                clips.append(LibraryVoiceClip(source: span.source, start: span.start, end: span.end, file: out))
            }
        } catch {
            discard(dir)
            throw error
        }
        return clips
    }

    static func discard(_ dir: URL) {
        do { try FileManager.default.removeItem(at: dir) }
        catch { AppLog.append("Sample cleanup: \(error)\n", to: Paths.logs.appendingPathComponent("pipeline.log")) }
    }
}
