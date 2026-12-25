// Local HTTP MCP server. Client configuration stays under the user's control.

import Foundation
import os
import Security

public enum MCP {
    public static let name = "sozvon"
    public static let port = 47817
    public static var url: String { "http://127.0.0.1:\(port)/mcp" }

    private static let tokenCache = OSAllocatedUnfairLock<(path: String, token: String)?>(initialState: nil)

    /// Server password (bearer token): random, created once, stored in `.mcp-token` with mode 600.
    /// Without it neither a localhost web page nor another program can reach the server.
    /// Read from disk once per data folder.
    public static func token(in data: URL) -> String {
        let f = data.appendingPathComponent(".mcp-token")
        return tokenCache.withLock { cache in
            if let cache, cache.path == f.path { return cache.token }
            let t: String
            if let saved = try? String(contentsOf: f, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               saved.count >= 32 {
                t = saved
            } else {
                var bytes = [UInt8](repeating: 0, count: 32)
                _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
                t = bytes.map { String(format: "%02x", $0) }.joined()
                try? PrivateFile.write(Data(t.utf8), to: f)
            }
            cache = (f.path, t)
            return t
        }
    }

    /// Contains the bearer token. Only copy this to the clipboard on explicit request.
    public static func codexConfig(token: String) -> String {
        """
        [mcp_servers.\(name)]
        url = "\(url)"
        http_headers = { "Authorization" = "Bearer \(token)" }
        """
    }
}

/// Check the shared MCP server: an authenticated POST to 127.0.0.1:<port>/mcp.
public enum MCPHealth: Equatable, Sendable {
    case listening
    case notListening
    case unauthorized
    case unexpected(Int)
    case error(String)

    public static func classify(statusCode: Int?, error: URLError.Code?) -> MCPHealth {
        if let statusCode {
            switch statusCode {
            case 200..<300: return .listening
            case 401, 403: return .unauthorized
            default: return .unexpected(statusCode)
            }
        }
        switch error {
        case .cannotConnectToHost?, .cannotFindHost?, .networkConnectionLost?, .timedOut?: return .notListening
        case let code?: return .error("URLError \(code.rawValue)")
        case nil: return .notListening
        }
    }

    public static func probe(port: Int = MCP.port, token: String) async -> MCPHealth {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 3
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        let body = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"sozvon-health","version":"1"}}}"#
        req.httpBody = Data(body.utf8)
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, resp) = try await session.data(for: req)
            return classify(statusCode: (resp as? HTTPURLResponse)?.statusCode, error: nil)
        } catch let e as URLError {
            return classify(statusCode: nil, error: e.code)
        } catch {
            return .error(error.localizedDescription)
        }
    }

    public var title: String {
        switch self {
        case .listening: return L("работает")
        case .notListening: return L("не отвечает")
        case .unauthorized: return L("не принял пароль")
        case .unexpected(let c): return L("ответил кодом %@", c)
        case .error(let m): return m
        }
    }
}
