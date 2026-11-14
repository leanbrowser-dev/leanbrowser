import Foundation
import Network

/// Minimal MCP server (Streamable HTTP, JSON responses only) bound to 127.0.0.1.
/// Requests need the bearer token and must not come from a web page (no Origin header).
final class McpServer {
    /// Tool result: MCP content blocks and whether the call failed.
    typealias Reply = (_ content: [[String: Any]], _ isError: Bool) -> Void
    typealias Handler = (_ name: String, _ args: [String: Any], _ reply: @escaping Reply) -> Void

    private var listener: NWListener?
    private let token: String
    private let tools: [[String: Any]]
    private let handler: Handler
    private static let maxRequest = 4 * 1024 * 1024
    /// A request must be complete within this many seconds, or the connection is dropped.
    private static let requestTimeout: TimeInterval = 5
    /// Connections served at the same time; more are refused. Claude Code needs one or two.
    private static let maxConnections = 32
    private var open = 0
    /// Connections whose request has not arrived completely yet; only these can time out.
    private var reading: Set<ObjectIdentifier> = []

    init(token: String, tools: [[String: Any]], handler: @escaping Handler) {
        self.token = token
        self.tools = tools
        self.handler = handler
    }

    /// Reads the token file, creating it with a random token on first use.
    static func loadToken(at url: URL) throws -> String {
        if let t = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           t.count >= 32 {
            return t
        }
        var bytes = [UInt8](repeating: 0, count: 24)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw NSError(domain: "Lean", code: 1, userInfo: [NSLocalizedDescriptionKey: "no random bytes"])
        }
        let t = bytes.map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try t.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return t
    }

    func start(port: UInt16, onFailure: @escaping (String) -> Void) throws {
        guard let p = NWEndpoint.Port(rawValue: port) else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: p)
        let l = try NWListener(using: params)
        l.newConnectionHandler = { [weak self] c in
            guard let self, self.open < McpServer.maxConnections else { c.cancel(); return }
            self.open += 1
            var counted = true
            let id = ObjectIdentifier(c)
            c.stateUpdateHandler = { [weak self] state in
                switch state {
                case .cancelled, .failed:
                    if counted { counted = false; self?.open -= 1 }
                    self?.reading.remove(id)
                default: break
                }
            }
            c.start(queue: .main)
            // Half-sent requests must not pile up (a local program holding connections open).
            self.reading.insert(ObjectIdentifier(c))
            DispatchQueue.main.asyncAfter(deadline: .now() + McpServer.requestTimeout) { [weak self, weak c] in
                if let self, let c, self.reading.contains(ObjectIdentifier(c)) { c.cancel() }
            }
            self.read(c, Data())
        }
        l.stateUpdateHandler = { state in
            if case .failed(let e) = state { onFailure(e.localizedDescription) }
        }
        l.start(queue: .main)
        listener = l
    }

    // MARK: HTTP

    private func read(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { [weak self] data, _, done, error in
            guard let self else { c.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if let req = self.parse(buf) {
                self.reading.remove(ObjectIdentifier(c))
                self.handle(c, req)
            } else if done || error != nil || buf.count > McpServer.maxRequest {
                c.cancel()
            } else {
                self.read(c, buf)
            }
        }
    }

    private struct Request {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
    }

    /// Returns the request once headers and the full body have arrived.
    private func parse(_ buf: Data) -> Request? {
        guard let end = buf.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: buf.subdata(in: buf.startIndex..<end.lowerBound), encoding: .utf8) else {
            return nil
        }
        let lines = head.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ").map(String.init)
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let i = line.firstIndex(of: ":") else { continue }
            headers[line[..<i].lowercased()] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        guard length >= 0, length <= McpServer.maxRequest else { return nil }
        let bodyStart = end.upperBound
        guard buf.endIndex - bodyStart >= length else { return nil }
        return Request(method: first[0], path: first[1], headers: headers,
                       body: buf.subdata(in: bodyStart..<(bodyStart + length)))
    }

    private func send(_ c: NWConnection, _ status: String, json: Any? = nil) {
        var body = Data()
        if let json, let d = try? JSONSerialization.data(withJSONObject: json) { body = d }
        var head = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if !body.isEmpty { head += "Content-Type: application/json\r\n" }
        head += "\r\n"
        c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
    }

    /// Compares without stopping at the first difference, so the time taken says nothing about
    /// how much of a guessed token was right.
    private static func sameSecret(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt8(x.count == y.count ? 0 : 1)
        for i in 0..<max(x.count, y.count) {
            diff |= (i < x.count ? x[i] : 0) ^ (i < y.count ? y[i] : 0)
        }
        return diff == 0
    }

    private func handle(_ c: NWConnection, _ req: Request) {
        let host = req.headers["host"] ?? ""
        // Web pages always send Origin on cross-origin POSTs; a rebinding attack arrives with a foreign Host.
        // The host must be exactly this Mac, with or without a port: "127.0.0.1.evil.example" is not.
        var name = host.lowercased()
        if let colon = name.lastIndex(of: ":"), name[name.index(after: colon)...].allSatisfy({ $0.isNumber }) {
            name = String(name[..<colon])
        }
        guard req.headers["origin"] == nil, name == "127.0.0.1" || name == "localhost" else {
            send(c, "403 Forbidden")
            return
        }
        guard McpServer.sameSecret(req.headers["authorization"] ?? "", "Bearer " + token) else {
            send(c, "401 Unauthorized")
            return
        }
        guard req.path == "/mcp" else { send(c, "404 Not Found"); return }
        guard req.method == "POST" else { send(c, "405 Method Not Allowed"); return }
        guard let msg = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any],
              let method = msg["method"] as? String else {
            send(c, "400 Bad Request", json: rpcError(NSNull(), -32700, "invalid JSON-RPC message"))
            return
        }
        guard let id = msg["id"] else {
            // Notification
            send(c, "202 Accepted")
            return
        }
        let params = msg["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let version = params["protocolVersion"] as? String ?? "2025-06-18"
            send(c, "200 OK", json: rpcResult(id, [
                "protocolVersion": version,
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "lean", "version": Config.version]
            ]))
        case "ping":
            send(c, "200 OK", json: rpcResult(id, [String: Any]()))
        case "tools/list":
            send(c, "200 OK", json: rpcResult(id, ["tools": tools]))
        case "tools/call":
            guard let name = params["name"] as? String else {
                send(c, "200 OK", json: rpcError(id, -32602, "missing tool name"))
                return
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            handler(name, args) { [weak self] content, isError in
                guard let self else { return }
                self.send(c, "200 OK", json: self.rpcResult(id, ["content": content, "isError": isError]))
            }
        default:
            send(c, "200 OK", json: rpcError(id, -32601, "method not found: \(method)"))
        }
    }

    private func rpcResult(_ id: Any, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func rpcError(_ id: Any, _ code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }
}
