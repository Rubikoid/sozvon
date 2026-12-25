import Foundation

public struct LibraryCodexSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var home = ""
    public var environment = ""
    /// Absent in older libraries. Leave the choice to the selected Codex profile.
    public var model: String?

    public init() {}

    public func launchEnvironment(base: [String: String]) throws -> [String: String] {
        var result = base
        for line in environment.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let key = parts.first,
                  key.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil,
                  key != "CODEX_HOME", !parts[1].contains("\0") else {
                throw LibraryCodexFailure(L("Используйте строки ИМЯ=значение. CODEX_HOME задаётся отдельно."))
            }
            result[String(key)] = String(parts[1])
        }
        if !home.isEmpty {
            guard !home.contains("\0") else { throw LibraryCodexFailure(L("Неверный путь CODEX_HOME.")) }
            let path = (home as NSString).expandingTildeInPath
            guard path.hasPrefix("/") else { throw LibraryCodexFailure(L("Неверный путь CODEX_HOME.")) }
            result["CODEX_HOME"] = path
        }
        return result
    }
}

public struct LibraryCodexFailure: LocalizedError {
    let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

extension CallLibrary {
    public func codexSettings() throws -> LibraryCodexSettings {
        try database.rows("SELECT payload FROM library_settings WHERE key = 'codex'") { row in
            try decodeColumn(LibraryCodexSettings.self, row, 0)
        }.first ?? LibraryCodexSettings()
    }

    public func saveCodexSettings(_ settings: LibraryCodexSettings) throws {
        _ = try settings.launchEnvironment(base: [:])
        try database.execute("""
            INSERT INTO library_settings (key, payload) VALUES ('codex', ?)
            ON CONFLICT(key) DO UPDATE SET payload = excluded.payload
            """, [try encoded(settings)])
    }
}

/// The invocation opts in only to CLI versions tested to expose no tools with these overrides.
@MainActor
public enum LibraryCodex {
    private static let testedVersion = "codex-cli 0.177.3"
    private static let disabledFeatures = [
        "apps", "plugins", "remote_plugin", "browser_use", "browser_use_external",
        "computer_use", "image_generation", "multi_agent", "memories", "hooks",
        "shell_tool", "unified_exec", "view_image", "tool_suggest", "js_repl", "goals",
        "multi_agent_v2", "default_mode_request_user_input", "send_message_to_user_async",
    ]

    private static let overrides: [String] = {
        let settings = ["web_search=\"disabled\"", "tools.update_plan.enabled=false",
                        "tools.experimental_request_user_input.enabled=false", "approval_policy=\"never\""]
        return (settings + disabledFeatures.map { "features.\($0)=false" }).flatMap { ["-c", $0] }
    }()

    public static func check(_ settings: LibraryCodexSettings, workingIn root: URL) async throws {
        _ = try await request("Reply with exactly OK.", settings: settings, workingIn: root)
    }

    public static func request(_ text: String, settings: LibraryCodexSettings, workingIn root: URL) async throws -> String {
        try await withCodex(settings, in: root) { executable, args, environment, dir in
            let prompt = dir.appendingPathComponent("prompt.txt")
            let output = dir.appendingPathComponent("answer.txt")
            try PrivateFile.write(Data(text.utf8), to: prompt)
            var command = args + ["exec", "--ephemeral", "--skip-git-repo-check", "-s", "read-only", "--ignore-rules"]
            if let model = settings.model { command.append("--model=\(model)") }
            command += ["--strict-config", "-C", dir.path, "-o", output.path, "-"]
            let (exit, _) = await run(executable, command, env: environment, dir: dir, input: prompt, capture: false)
            guard exit == 0 else { throw LibraryCodexFailure(L("Codex завершился с ошибкой (%@).", exit)) }
            return try String(contentsOf: output, encoding: .utf8)
        }
    }

    private struct ServerMessage: Decodable {
        struct Page: Decodable {
            struct Entry: Decodable { let model: String }
            let data: [Entry]?
        }
        let id: Int?
        let result: Page?
    }

    /// model/list applies Codex's own account and visibility filters. No limit requests the whole picker.
    public static func models(_ settings: LibraryCodexSettings, workingIn root: URL) async throws -> [String] {
        try await withCodex(settings, in: root) { executable, args, environment, dir in
            let server = Process()
            server.executableURL = executable
            server.arguments = args + ["app-server", "--stdio"]
            server.environment = environment
            server.currentDirectoryURL = dir
            let input = Pipe(), output = Pipe()
            server.standardInput = input
            server.standardOutput = output
            server.standardError = FileHandle.nullDevice
            // Keep stdin open until the response: EOF shuts down the server even with requests in flight.
            let messages = #"""
            {"id":1,"method":"initialize","params":{"clientInfo":{"name":"sozvon","version":"1"}}}
            {"method":"initialized"}
            {"id":2,"method":"model/list","params":{}}

            """#
            try input.fileHandleForWriting.write(contentsOf: Data(messages.utf8))
            try server.run()
            let timeout = Task {
                try await Task.sleep(for: .seconds(20))
                if server.isRunning { server.terminate() }
            }
            defer {
                timeout.cancel()
                input.fileHandleForWriting.closeFile()
                if server.isRunning { server.terminate() }
            }
            for try await line in output.fileHandleForReading.bytes.lines {
                // Notifications have no id; error replies have no result. Never display raw server messages.
                guard let reply = try? JSONDecoder().decode(ServerMessage.self, from: Data(line.utf8)) else { break }
                guard let id = reply.id else { continue }
                guard let result = reply.result else { break }
                guard id == 2 else { continue }
                guard let entries = result.data else { break }
                let models = entries.map(\.model)
                guard !models.isEmpty else { throw LibraryCodexFailure(L("Нет доступных моделей Codex.")) }
                return models
            }
            throw LibraryCodexFailure(L("Не удалось загрузить модели Codex."))
        }
    }

    private static func withCodex<T>(_ settings: LibraryCodexSettings, in root: URL,
                                     perform: (URL, [String], [String: String], URL) async throws -> T) async throws -> T {
        guard settings.enabled else { throw LibraryCodexFailure(L("Codex выключен.")) }
        let base = ProcessInfo.processInfo.environment
        let environment = try settings.launchEnvironment(base: base)
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + [Paths.home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"]
        guard let executable = path.map({ URL(fileURLWithPath: $0).appendingPathComponent("codex") })
            .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw LibraryCodexFailure(L("Codex CLI не найден."))
        }
        let dir = root.appendingPathComponent("codex-work").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer {
            do { try FileManager.default.removeItem(at: dir) }
            catch { NSLog("Could not remove temporary Codex request directory.") }
        }
        let (versionExit, version) = await run(executable, ["--version"], env: environment, dir: dir, capture: true)
        guard versionExit == 0, version.contains(testedVersion) else {
            throw LibraryCodexFailure(L("Эта версия Codex не проверена в режиме без инструментов."))
        }
        let config = URL(fileURLWithPath: environment["CODEX_HOME"] ?? Paths.home.appendingPathComponent(".codex").path)
            .appendingPathComponent("config.toml")
        let before = try readConfig(config)
        let servers = try await configuredServers(executable, args: overrides, env: environment, dir: dir)
        let disabled = try servers.map { item -> String in
            guard item.name.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else {
                throw LibraryCodexFailure(L("Не удалось отключить все инструменты Codex."))
            }
            return "mcp_servers.\(item.name).enabled=false"
        }.flatMap { ["-c", $0] }
        let args = overrides + disabled
        let effective = try await configuredServers(executable, args: args, env: environment, dir: dir)
        guard !effective.contains(where: \.enabled), try before == readConfig(config) else {
            throw LibraryCodexFailure(L("Не удалось отключить все инструменты Codex."))
        }

        try Task.checkCancellation()
        let result = try await perform(executable, args, environment, dir)
        guard try before == readConfig(config) else {
            throw LibraryCodexFailure(L("Во время запроса изменилась конфигурация Codex."))
        }
        return result
    }

    private static func readConfig(_ file: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try Data(contentsOf: file)
    }

    private struct Server: Decodable {
        let name: String
        let enabled: Bool
    }

    private static func configuredServers(_ executable: URL, args: [String], env: [String: String], dir: URL) async throws -> [Server] {
        let (exit, lines) = await run(executable, args + ["mcp", "list", "--json"], env: env, dir: dir, capture: true)
        // Do not report or log these lines; the Codex CLI may include server credentials in JSON.
        guard exit == 0, let first = lines.firstIndex(of: "[") ?? lines.firstIndex(of: "[]"),
              let last = lines.lastIndex(of: "]") ?? lines.lastIndex(of: "[]"),
              last >= first,
              let servers = try? JSONDecoder().decode([Server].self, from: Data(lines[first...last].joined(separator: "\n").utf8)) else {
            throw LibraryCodexFailure(L("Не удалось отключить все инструменты Codex."))
        }
        return servers
    }

    @MainActor
    private final class Capture {
        var lines: [String] = []
        var timeout: Task<Void, Never>?
    }

    private static func run(_ exe: URL, _ args: [String], env: [String: String], dir: URL, input: URL? = nil,
                            capture: Bool) async -> (Int32, [String]) {
        let output = Capture()
        return await withCheckedContinuation { continuation in
            let process = ProcessRunner.run(exe, args, environment: env, input: input, currentDirectory: dir,
                                            onLine: { if capture { output.lines.append($0.trimmingCharacters(in: .whitespaces)) } }) {
                output.timeout?.cancel()
                continuation.resume(returning: ($0, output.lines))
            }
            if let process {
                output.timeout = Task {
                    do {
                        try await Task.sleep(for: .seconds(input == nil ? 20 : 180))
                        process.terminate()
                    } catch is CancellationError {
                        // The process already exited.
                    } catch {
                        process.terminate()
                    }
                }
            }
        }
    }
}
