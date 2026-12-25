import AppKit
import SozvonCore
import SwiftUI

@MainActor
final class LibraryMCPControl: ObservableObject {
    let library: CallLibrary
    @Published private(set) var state: MCPHealth = .notListening
    private var process: RunningProcess?
    private var didBind = false
    private var tracking: Timer?
    private var lastVersion: Int64 = 0
    var onChange: () -> Void = {}
    var onError: (Error) -> Void = { _ in }

    init(_ library: CallLibrary) { self.library = library }

    func start() {
        guard process == nil else { return }
        let root = library.root
        let python = Paths.libraryPython(in: root)
        guard FileManager.default.isExecutableFile(atPath: python.path),
              let binary = Bundle.main.executableURL else { return }
        let bundled = Paths.bundledEngine?.appendingPathComponent("bin/library_mcp.py")
        #if !DEBUG
        guard let script = bundled else { return }
        #else
        let localScript = Paths.engineScript("library_mcp.py")
        let script = Paths.isDevEngine ? localScript : bundled ?? localScript
        #endif
        let token = MCP.token(in: root)
        var environment = Engine.environment(
            base: ProcessInfo.processInfo.environment.filter { ["HOME", "TMPDIR", "LANG", "LC_ALL"].contains($0.key) },
            data: root, mcpToken: token, pyannoteTar: nil)
        environment["SOZVON_LIBRARY_EXECUTABLE"] = binary.path
        environment["SOZVON_LIBRARY_DIR"] = root.path
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        state = .notListening
        process = ProcessRunner.run(python, [script.path], environment: environment, currentDirectory: root,
                                    log: root.appendingPathComponent("mcp.log"), onLine: { [weak self] line in
            guard line == "SOZVON_LIBRARY_MCP_BOUND", let self else { return }
            self.didBind = true
            Task { await self.health() }
        }) { [weak self] code in
            self?.process = nil
            self?.didBind = false
            switch code {
            case 0: self?.state = .notListening
            case 73: self?.state = .error(L("Порт MCP %@ уже занят.", MCP.port))
            default: self?.state = .unexpected(Int(code))
            }
        }
        if tracking == nil {
            do {
                lastVersion = try library.dataVersion()
            } catch {
                onError(error)
            }
            tracking = Timer.repeatingOnMain(every: 1) { [weak self] in self?.checkChanges() }
        }
    }

    func stop() {
        didBind = false
        process?.terminate()
        tracking?.invalidate()
        tracking = nil
    }

    func health() async {
        guard didBind else { return }
        let result = await MCPHealth.probe(token: MCP.token(in: library.root))
        if didBind { state = result }
    }

    func copyConfig() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(MCP.codexConfig(token: MCP.token(in: library.root)), forType: .string)
    }

    private func checkChanges() {
        do {
            let version = try library.dataVersion()
            if version != lastVersion {
                lastVersion = version
                onChange()
            }
        } catch {
            onError(error)
        }
    }
}

struct LibraryMCPView: View {
    @ObservedObject var mcp: LibraryMCPControl
    var body: some View {
        Section("MCP") {
            LabeledContent {
                SZSettingsStatus(text: mcp.state.title, ok: mcp.state == .listening)
            } label: {
                Text(MCP.url).textSelection(.enabled)
            }
            HStack {
                Button(L("Проверить")) { Task { await mcp.health() } }
                Button(L("Копировать TOML для Codex")) { mcp.copyConfig() }
            }
        }
    }
}
