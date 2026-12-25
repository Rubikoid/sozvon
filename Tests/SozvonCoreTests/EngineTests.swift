import Foundation
import XCTest
@testable import SozvonCore

final class EngineStateTests: TempDirTestCase {
    private func makePython() throws {
        let py = data.appendingPathComponent(".venv/bin/python3")
        try write("#!/bin/sh\n", py)
        chmod(py.path, 0o755)
    }

    private func makeModel(_ m: WhisperModel) throws {
        try write("", data.appendingPathComponent("models/\(m.dir)/.complete"))
    }

    func testReadinessRequiresPythonAndOneCompleteModel() throws {
        let root = tmp.appendingPathComponent("library")
        XCTAssertFalse(Engine.isReady(in: root))
        try makePython()
        XCTAssertFalse(Engine.isReady(in: root))
        try makeModel(.large)
        XCTAssertTrue(Engine.isReady(in: root))
    }

    func testGigaAMv4NeedsItsOwnDetector() throws {
        try makeModel(.gigaamV4)
        try write("", data.appendingPathComponent("models/silero-vad-onnx/.complete"))
        XCTAssertFalse(WhisperModel.gigaamV4.isDownloaded(in: data))
        try write("", data.appendingPathComponent("models/gigaam-vad-mlx/.complete"))
        XCTAssertTrue(WhisperModel.gigaamV4.isDownloaded(in: data))
    }

    func testLibrarySelectsCompleteLocalModelOrReadsSharedData() throws {
        let callLibrary = data.appendingPathComponent("call-library", isDirectory: true)
        let local = Paths.libraryEngine(in: callLibrary)
        let shared = data.appendingPathComponent("read-only-shared")
        try write("shared", shared.appendingPathComponent("models/\(WhisperModel.gigaamV4.dir)/.complete"))
        try write("vad", shared.appendingPathComponent("models/gigaam-vad-mlx/.complete"))
        XCTAssertEqual(Paths.libraryModelData(.gigaamV4, in: callLibrary, shared: shared), shared)
        try write("", local.appendingPathComponent("models/\(WhisperModel.gigaamV4.dir)/.complete"))
        XCTAssertEqual(Paths.libraryModelData(.gigaamV4, in: callLibrary, shared: shared), shared)
        try write("", local.appendingPathComponent("models/gigaam-vad-mlx/.complete"))
        XCTAssertEqual(Paths.libraryModelData(.gigaamV4, in: callLibrary, shared: shared), local)
        XCTAssertEqual(try String(contentsOf: shared.appendingPathComponent("models/gigaam-vad-mlx/.complete"), encoding: .utf8), "vad")
    }

    func testLibraryBundleDefaultsToOwnPersistentRootAndMCPPort() throws {
        try XCTSkipIf(Paths.explicitLibraryRoot != nil, "Test needs the default library route")
        XCTAssertEqual(Paths.libraryRoot?.lastPathComponent, "Sozvon Library")
        XCTAssertNotEqual(Paths.libraryRoot, Paths.data)
        XCTAssertTrue(MCP.codexConfig(token: "sample").contains("127.0.0.1:47817/mcp"))
    }
    func testEnvironmentFollowsContract() {
        let env = Engine.environment(base: ["HOME": "/h", "SOZVON_THREADS": "8"], data: data, gentle: false,
                                     uiLanguage: "en", mcpToken: "t", pyannoteTar: URL(fileURLWithPath: "/b/p.tar.gz"))
        XCTAssertEqual(env["SOZVON_DATA_DIR"], data.path)
        XCTAssertNil(env["SOZVON_CALLS_DIR"])
        XCTAssertEqual(env["SOZVON_UI_LANG"], "en")
        XCTAssertNil(env["SOZVON_THREADS"], "without \"Don't get in the way\" threads are not limited")
        XCTAssertEqual(env["SOZVON_MCP_PORT"], "47817")
        XCTAssertEqual(env["SOZVON_MCP_TOKEN"], "t")
        XCTAssertEqual(env["SOZVON_PYANNOTE_TAR"], "/b/p.tar.gz")
        XCTAssertEqual(env["PYTHONUNBUFFERED"], "1")
        XCTAssertEqual(env["HOME"], "/h")
        XCTAssertTrue(env["PATH"]?.hasPrefix(data.appendingPathComponent(".venv/bin").path) == true)
        let gentle = Engine.environment(base: [:], data: data, gentle: true, uiLanguage: "ru", mcpToken: nil, pyannoteTar: nil)
        XCTAssertEqual(gentle["SOZVON_THREADS"], "2")
        XCTAssertNil(gentle["SOZVON_MCP_TOKEN"])
    }

}

final class EngineSyncTests: TempDirTestCase {
    var bundle: URL { tmp.appendingPathComponent("bundle/engine") }

    private func makeBundle() throws {
        for file in [".python-version", "uv.lock", "pyproject.toml", "models.json", "install.py"] {
            try write("test", bundle.appendingPathComponent(file))
        }
        try write("server", bundle.appendingPathComponent("bin/library_mcp.py"))
        try write("setup", bundle.appendingPathComponent("setup.sh"))
        try write("main", bundle.appendingPathComponent("bin/call_inference.py"))
        try write("lib", bundle.appendingPathComponent("sozvon_engine/__init__.py"))
        try write("deep", bundle.appendingPathComponent("sozvon_engine/mcp/http.py"))
        try write("{\"schema\": 1}", bundle.appendingPathComponent("vocab.default.json"))
        try write("abc", bundle.appendingPathComponent("ENGINE_VERSION"))
        try write("tar", bundle.appendingPathComponent("pyannote-models-v1.tar.gz"))
    }

    func testCopiesWholeTreeAndStamps() throws {
        try makeBundle()
        try write("user", data.appendingPathComponent("profiles/acme.json"))
        try write("venv", data.appendingPathComponent(".venv/marker"))
        try write("stale", data.appendingPathComponent("sozvon_engine/old.py"))
        XCTAssertTrue(EngineSync.sync(from: bundle, to: data, version: "v1"))
        let fm = FileManager.default
        XCTAssertEqual(try String(contentsOf: data.appendingPathComponent("bin/call_inference.py"), encoding: .utf8), "main")
        XCTAssertEqual(try String(contentsOf: data.appendingPathComponent("sozvon_engine/__init__.py"), encoding: .utf8), "lib")
        XCTAssertFalse(fm.fileExists(atPath: data.appendingPathComponent("sozvon_engine/old.py").path), "the folder is replaced as a whole")
        XCTAssertTrue(fm.fileExists(atPath: data.appendingPathComponent("bin/library_mcp.py").path))
        XCTAssertFalse(fm.fileExists(atPath: data.appendingPathComponent("pyannote-models-v1.tar.gz").path), "the archive is not copied")
        XCTAssertEqual(try String(contentsOf: data.appendingPathComponent("ENGINE_VERSION"), encoding: .utf8), "abc",
                       "the engine reads its own version")
        XCTAssertEqual(try String(contentsOf: data.appendingPathComponent("sozvon_engine/mcp/http.py"), encoding: .utf8),
                       "deep", "nested folders are copied whole")
        XCTAssertFalse(fm.fileExists(atPath: data.appendingPathComponent("vocab.json").path))
        XCTAssertTrue(fm.fileExists(atPath: data.appendingPathComponent("profiles/acme.json").path), "projects are untouched")
        XCTAssertTrue(fm.fileExists(atPath: data.appendingPathComponent(".venv/marker").path), "the environment is untouched")
        XCTAssertEqual(try String(contentsOf: data.appendingPathComponent(".engine-version"), encoding: .utf8), "v1")
        let leftovers = try fm.contentsOfDirectory(atPath: data.path).filter { $0.hasSuffix(".sync-tmp") }
        XCTAssertEqual(leftovers, [])
    }

    func testVocabNotOverwrittenAndSameVersionSkipped() throws {
        try makeBundle()
        try write("mine", data.appendingPathComponent("vocab.json"))
        XCTAssertTrue(EngineSync.sync(from: bundle, to: data, version: "v1"))
        XCTAssertEqual(try String(contentsOf: data.appendingPathComponent("vocab.json"), encoding: .utf8), "mine")
        try write("changed", bundle.appendingPathComponent("bin/library_mcp.py"))
        XCTAssertTrue(EngineSync.sync(from: bundle, to: data, version: "v1"))
        XCTAssertEqual(try String(contentsOf: data.appendingPathComponent("bin/library_mcp.py"), encoding: .utf8), "server",
                       "same version: no copy")
        XCTAssertTrue(EngineSync.sync(from: bundle, to: data, version: "v2"))
        XCTAssertEqual(try String(contentsOf: data.appendingPathComponent("bin/library_mcp.py"), encoding: .utf8), "changed")
    }

    func testStampOnlyOnFullSuccess() throws {
        try makeBundle()
        let locked = bundle.appendingPathComponent("models.json")
        try write("{}", locked)
        chmod(locked.path, 0o000)
        defer { chmod(locked.path, 0o644) }
        XCTAssertFalse(EngineSync.sync(from: bundle, to: data, version: "v1"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: data.appendingPathComponent(".engine-version").path),
                       "failure: no stamp, retried next time")
        XCTAssertTrue(FileManager.default.fileExists(atPath: data.appendingPathComponent("bin/library_mcp.py").path), "the rest is copied")
    }
}
