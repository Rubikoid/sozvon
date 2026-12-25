import Foundation
import XCTest
@testable import SozvonCore

final class MCPTests: TempDirTestCase {
    func testCodexSetupIsACompleteTOMLSection() {
        let snippet = MCP.codexConfig(token: "T0K")
        XCTAssertEqual(snippet, """
        [mcp_servers.sozvon]
        url = "http://127.0.0.1:47817/mcp"
        http_headers = { "Authorization" = "Bearer T0K" }
        """)
    }

    func testCodexSetupUsesTheSuppliedTokenEachTime() {
        let first = MCP.codexConfig(token: "old-token")
        let updated = MCP.codexConfig(token: "new-token")
        XCTAssertEqual(updated, first.replacingOccurrences(of: "old-token", with: "new-token"))
        XCTAssertTrue(updated.contains("Bearer new-token"))
    }

    func testTokenCreatedOnceWithOwnerOnlyPermissions() throws {
        let t = MCP.token(in: data)
        XCTAssertEqual(t.count, 64)
        let f = data.appendingPathComponent(".mcp-token")
        let perm = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(perm.intValue, 0o600)
        XCTAssertEqual(MCP.token(in: data), t, "from the cache")
        try write(String(repeating: "b", count: 64), f)
        XCTAssertEqual(MCP.token(in: data), t, "the disk is not read again")
        let other = tmp.appendingPathComponent("other")
        try write(String(repeating: "c", count: 40), other.appendingPathComponent(".mcp-token"))
        XCTAssertEqual(MCP.token(in: other), String(repeating: "c", count: 40), "another data folder: its own password")
    }

    func testHealthClassification() {
        XCTAssertEqual(MCPHealth.classify(statusCode: 200, error: nil), .listening)
        XCTAssertEqual(MCPHealth.classify(statusCode: 401, error: nil), .unauthorized)
        XCTAssertEqual(MCPHealth.classify(statusCode: 500, error: nil), .unexpected(500))
        XCTAssertEqual(MCPHealth.classify(statusCode: nil, error: .cannotConnectToHost), .notListening)
        XCTAssertEqual(MCPHealth.classify(statusCode: nil, error: .timedOut), .notListening)
    }

    func testProbeClosedPort() async {
        // Nothing listens on port 1 on localhost: connection refused.
        let h = await MCPHealth.probe(port: 1, token: "x")
        XCTAssertEqual(h, .notListening)
    }
}
