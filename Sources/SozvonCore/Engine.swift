import Foundation

public enum Engine {
    public static func isReady(in root: URL) -> Bool {
        FileManager.default.isExecutableFile(atPath: Paths.libraryPython(in: root).path)
            && WhisperModel.allCases.contains { $0.isDownloaded(in: Paths.libraryModelData($0, in: root)) }
    }

    /// Engine version bundled in this app (a code hash, computed at build time in build.sh).
    public static var bundledVersion: String {
        (Paths.bundledEngine.flatMap { try? String(contentsOf: $0.appendingPathComponent("ENGINE_VERSION"), encoding: .utf8) }?
            .trimmingCharacters(in: .whitespacesAndNewlines))
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0")
    }

    /// "Don't get in the way": transcription at lower priority with 2 threads on regular cores.
    public static var gentle: Bool {
        get { UserDefaults.standard.object(forKey: "gentle") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "gentle") }
    }

    /// Language of engine messages: ru or en.
    public static var uiLanguage: String {
        Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true ? "en" : "ru"
    }

    /// Environment for every engine run (docs/CONTRACT.md).
    public static func environment(base: [String: String] = ProcessInfo.processInfo.environment,
                                   data: URL,
                                   gentle: Bool = Engine.gentle, uiLanguage: String = Engine.uiLanguage,
                                   mcpToken: String? = nil, pyannoteTar: URL? = Engine.bundledPyannote) -> [String: String] {
        var env = base
        env["PATH"] = [data.appendingPathComponent(".venv/bin").path, "\(Paths.home.path)/.local/bin",
                       "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].joined(separator: ":")
        env["PYTHONUNBUFFERED"] = "1"
        env["SOZVON_DATA_DIR"] = data.path
        env["SOZVON_UI_LANG"] = uiLanguage
        if gentle { env["SOZVON_THREADS"] = "2" } else { env.removeValue(forKey: "SOZVON_THREADS") }
        env["SOZVON_MCP_PORT"] = String(MCP.port)
        if let mcpToken { env["SOZVON_MCP_TOKEN"] = mcpToken }
        if let pyannoteTar { env["SOZVON_PYANNOTE_TAR"] = pyannoteTar.path }
        return env
    }

    public static var bundledPyannote: URL? {
        guard let u = Paths.bundledEngine?.appendingPathComponent(EngineSync.pyannoteTar),
              FileManager.default.fileExists(atPath: u.path) else { return nil }
        return u
    }

    @MainActor @discardableResult
    public static func setupLibraryModel(_ model: WhisperModel, root: URL, onLine: ProcessRunner.LineHandler? = nil,
                                         done: @escaping @MainActor @Sendable (Bool) -> Void) -> RunningProcess? {
        let data = Paths.libraryEngine(in: root)
        guard let src = Paths.bundledEngine, EngineSync.sync(from: src, to: data, version: bundledVersion) else {
            done(false); return nil
        }
        var env = environment(data: data, mcpToken: nil)
        env.removeValue(forKey: "SOZVON_MCP_TOKEN")
        env.removeValue(forKey: "SOZVON_LIBRARY_HF_CACHE")
        env["HF_HUB_CACHE"] = data.appendingPathComponent("hf-cache").path
        env["SOZVON_MODEL"] = model.rawValue
        return ProcessRunner.run(URL(fileURLWithPath: "/bin/bash"),
                                 [data.appendingPathComponent("setup.sh").path, data.path],
                                 environment: env, currentDirectory: data, log: root.appendingPathComponent("model-setup.log"),
                                 onLine: onLine) { done($0 == 0) }
    }

}

/// Copying the engine code from the bundle into the data folder.
public enum EngineSync {
    public static let stamp = ".engine-version"
    public static let pyannoteTar = "pyannote-models-v1.tar.gz"

    /// Only replace packaged code. Never touch models, the venv or user data.
    static let files = ["bin", "sozvon_engine", "install.py", ".python-version", "pyproject.toml", "models.json", "uv.lock", "setup.sh", "ENGINE_VERSION"]

    /// Copy the whole engine tree (including ENGINE_VERSION and entire subfolders).
    /// Folders are replaced wholesale (no stale files remain), files are overwritten. The version stamp
    /// is written only on full success, otherwise the copy is retried on the next launch.
    @discardableResult
    public static func sync(from src: URL, to dst: URL, version: String) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: dst, withIntermediateDirectories: true)
        let stampURL = dst.appendingPathComponent(stamp)
        if (try? String(contentsOf: stampURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) == version {
            return true
        }
        var ok = true
        for name in files {
            let to = dst.appendingPathComponent(name)
            // Copy alongside, then swap: on failure the old version stays intact.
            let tmp = dst.appendingPathComponent(".\(name).sync-tmp")
            try? fm.removeItem(at: tmp)
            do {
                try fm.copyItem(at: src.appendingPathComponent(name), to: tmp)
                if fm.fileExists(atPath: to.path) {
                    _ = try fm.replaceItemAt(to, withItemAt: tmp)
                } else {
                    try fm.moveItem(at: tmp, to: to)
                }
            } catch {
                try? fm.removeItem(at: tmp)
                ok = false
            }
        }
        if ok {
            do { try version.write(to: stampURL, atomically: true, encoding: .utf8) }
            catch { return false }
        }
        return ok
    }
}
