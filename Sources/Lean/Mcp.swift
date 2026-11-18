import Foundation
import Network

/// Minimal MCP server (Streamable HTTP, JSON responses only) bound to 127.0.0.1.
/// Requests need the bearer token and must not come from a web page (no Origin header); the checks,
/// JSON-RPC and the tool list are in Sources/Core/McpProtocol.swift, shared with Linux.
final class McpServer {
    typealias Reply = McpProtocol.Reply

    private var listener: NWListener?
    private let token: String
    private let tools: [[String: Any]]
    private let handler: McpProtocol.Handler
    private var open = 0
    /// Connections whose request has not arrived completely yet; only these can time out.
    private var reading: Set<ObjectIdentifier> = []

    init(token: String, tools: [[String: Any]], handler: @escaping McpProtocol.Handler) {
        self.token = token
        self.tools = tools
        self.handler = handler
    }

    func start(port: UInt16, onFailure: @escaping (String) -> Void) throws {
        guard let p = NWEndpoint.Port(rawValue: port) else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: p)
        let l = try NWListener(using: params)
        l.newConnectionHandler = { [weak self] c in
            guard let self, self.open < McpProtocol.maxConnections else { c.cancel(); return }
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
            DispatchQueue.main.asyncAfter(deadline: .now() + McpProtocol.requestTimeout) { [weak self, weak c] in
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

    private func read(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { [weak self] data, _, done, error in
            guard let self else { c.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            switch McpProtocol.parse(buf) {
            case .request(let req):
                self.reading.remove(ObjectIdentifier(c))
                McpProtocol.handle(req, token: self.token, tools: self.tools, call: self.handler) { response in
                    c.send(content: response, completion: .contentProcessed { _ in c.cancel() })
                }
            case .invalid:
                c.cancel()
            case .incomplete:
                if done || error != nil { c.cancel() } else { self.read(c, buf) }
            }
        }
    }
}
