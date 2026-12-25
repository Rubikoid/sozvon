import Foundation

/// Speech recognition model. Keys match engine/models.json (contract: SOZVON_MODEL).
public enum WhisperModel: String, CaseIterable, Identifiable, Sendable {
    case large = "large-v3", gigaamV4 = "gigaam-v4"
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .large: return "Whisper Large v3"
        case .gigaamV4: return "GigaAM v4 (MLX)"
        }
    }
    public var dir: String {
        switch self {
        case .large: return "whisper-large-v3"
        case .gigaamV4: return "gigaam-v4-e2e-rnnt-mlx"
        }
    }
    public var size: String {
        switch self {
        case .large: return L("3,1 ГБ")
        case .gigaamV4: return L("0,5 ГБ")
        }
    }
    public var subtitle: String {
        switch self {
        case .large: return L("Несколько языков. Учитывает словарь проекта.")
        case .gigaamV4: return L("Русский и английский. Таймкоды слов, без словаря проектов.")
        }
    }
    /// Whether the model is fully downloaded. The installer sets the .complete marker per models.json;
    /// for old installs without the marker we check the weight files themselves.
    public func isDownloaded(in data: URL) -> Bool {
        let fm = FileManager.default
        let models = data.appendingPathComponent("models")
        let d = models.appendingPathComponent(dir)
        if self == .gigaamV4 {
            return fm.fileExists(atPath: d.appendingPathComponent(".complete").path)
                && fm.fileExists(atPath: models.appendingPathComponent("gigaam-vad-mlx/.complete").path)
        }
        if fm.fileExists(atPath: d.appendingPathComponent(".complete").path) { return true }
        return ["weights.safetensors", "weights.npz"].contains {
            fm.fileExists(atPath: d.appendingPathComponent($0).path)
        }
    }
}

/// Spoken language of the call.
public enum SpeechLanguage: String, CaseIterable, Identifiable, Sendable {
    case ru, en, uk, de, es, auto
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .ru: return L("Русский")
        case .en: return "English"
        case .uk: return L("Українська")
        case .de: return "Deutsch"
        case .es: return "Español"
        case .auto: return L("Определять сам")
        }
    }

}
