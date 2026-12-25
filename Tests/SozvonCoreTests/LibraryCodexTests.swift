import XCTest
@testable import SozvonCore

final class LibraryCodexTests: XCTestCase {
    private func temporaryLibrary() throws -> CallLibrary {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = try CallLibrary(root: root)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return library
    }

    func testExistingSettingsUseCodexDefaultUntilAModelIsSaved() throws {
        let library = try temporaryLibrary()
        let old = Data(#"{"enabled":true,"home":"/tmp/profile","environment":"A=B"}"#.utf8)
        try library.database.execute("INSERT INTO library_settings (key, payload) VALUES ('codex', ?)", [.blob(old)])
        var settings = try library.codexSettings()
        XCTAssertNil(settings.model)
        settings.model = "profile-model"
        try library.saveCodexSettings(settings)
        XCTAssertEqual(try CallLibrary(root: library.root).codexSettings(), settings)
        settings.model = nil
        try library.saveCodexSettings(settings)
        XCTAssertEqual(try library.codexSettings(), try JSONDecoder().decode(LibraryCodexSettings.self, from: old))
    }

    @MainActor
    func testPickerAndRequestsUseSameProfileAndOnlyOverrideExplicitSelection() async throws {
        let root = try temporaryLibrary().root
        let executable = root.appendingPathComponent("codex")
        let script = #"""
        #!/bin/sh
        set -eu
        test "$PROFILE" = "test value" && test -x "$CODEX_HOME/codex" || exit 1
        while [ "$1" = "-c" ]; do shift 2; done
        case "$1" in
          --version) echo "codex-cli 0.177.3" ;;
          mcp) echo '[]' ;;
          app-server)
            read -r init; read -r ready; read -r list
            case "$list" in *model/list*) ;; *) exit 1 ;; esac
            echo '{"id":1,"result":{}}'
            echo '{"method":"notification"}'
            if [ -n "${FAIL_LIST:-}" ]; then
              echo '{"id":2,"error":{"code":-32603,"message":"private detail"}}'
              read -r eof || exit 0
            fi
            echo '{"id":2,"result":{"data":[{"model":"profile-model","displayName":"Friendly name"},{"model":"second"}]}}'
            ;;
          exec)
            echo "$@" > "$CODEX_HOME/args"
            while [ "$1" != "-o" ]; do shift; done
            echo OK > "$2" ;;
          *) exit 1 ;;
        esac
        """#
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        var settings = LibraryCodexSettings()
        settings.enabled = true
        settings.home = root.path
        settings.environment = "PATH=\(root.path)\nPROFILE=test value"
        let models = try await LibraryCodex.models(settings, workingIn: root)
        XCTAssertEqual(models, ["profile-model", "second"])
        let args = root.appendingPathComponent("args")
        try await LibraryCodex.check(settings, workingIn: root)
        XCTAssertFalse(try String(contentsOf: args, encoding: .utf8).contains("--model"))
        settings.model = models.first
        try await LibraryCodex.check(settings, workingIn: root)
        XCTAssertTrue(try String(contentsOf: args, encoding: .utf8).contains("--model=profile-model"))
        settings.environment += "\nFAIL_LIST=1"
        do {
            _ = try await LibraryCodex.models(settings, workingIn: root)
            XCTFail("An RPC error must not be treated as a successful list")
        } catch let error as LibraryCodexFailure {
            XCTAssertFalse(error.localizedDescription.contains("private detail"))
        }
    }
}
