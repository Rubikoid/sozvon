import Foundation
import XCTest
@testable import SozvonCore

final class PathsTests: TempDirTestCase {
    func testDataDirFromSettings() {
        XCTAssertEqual(Paths.data.path, data.path, "engineDir from the settings")
        XCTAssertTrue(Paths.isDevEngine, "a custom engine means developer mode")
        XCTAssertEqual(Paths.python.path, data.appendingPathComponent(".venv/bin/python3").path)
    }

    func testEngineScriptInBin() {
        XCTAssertEqual(Paths.engineScript("call_inference.py").path,
                       data.appendingPathComponent("bin/call_inference.py").path, "bin/ per the contract, no scripts/ fallback")
    }

    func testEngineScriptOverride() {
        let dir = tmp.appendingPathComponent("dev")
        XCTAssertEqual(Paths.engineScript("x.py", data: data, override: dir).path, dir.appendingPathComponent("x.py").path)
    }
}

final class InstanceLockTests: TempDirTestCase {
    func testSecondCopyRejectedUntilReleased() throws {
        let first = try XCTUnwrap(InstanceLock.acquire(in: data))
        XCTAssertNil(InstanceLock.acquire(in: data), "a second copy does not get the lock")
        first.release()
        let again = try XCTUnwrap(InstanceLock.acquire(in: data))
        again.release()
    }
}
