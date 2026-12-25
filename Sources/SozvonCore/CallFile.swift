import Foundation

public struct AudioTimes: Equatable, Sendable {
    public var micStart: Double?
    public var systemStart: Double?
    public var micSeconds: Double = 0
    public var systemSeconds: Double = 0

    public init(micStart: Double? = nil, systemStart: Double? = nil, micSeconds: Double = 0, systemSeconds: Double = 0) {
        self.micStart = micStart
        self.systemStart = systemStart
        self.micSeconds = micSeconds
        self.systemSeconds = systemSeconds
    }

    public var dictionary: [String: Double] {
        var d: [String: Double] = [:]
        if let micStart { d["mic_start"] = micStart; d["mic_seconds"] = micSeconds }
        if let systemStart { d["system_start"] = systemStart; d["system_seconds"] = systemSeconds }
        return d
    }

    public init(_ d: [String: Any]) {
        micStart = d["mic_start"] as? Double
        systemStart = d["system_start"] as? Double
        micSeconds = d["mic_seconds"] as? Double ?? 0
        systemSeconds = d["system_seconds"] as? Double ?? 0
    }

    public var duration: Double { max(micSeconds, systemSeconds) }
}


public enum CallFile {
    public static let name = "call.json"

    public static func read(_ dir: URL) -> [String: Any] {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent(name)),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return o
    }
}
