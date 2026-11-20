import CGtk
import Foundation

/// What the MCP server needs from the browser; Browser fills it in with closures.
struct McpBrowser {
    /// Every tab, in sidebar order.
    var tabs: () -> [Tab]
    var current: () -> Tab?
    /// The tab's project (sidebar group), environment marks, label, workspace, Jira issue and
    /// status, and whether it plays something or is open twice, as the Mac's `list_tabs` gives them.
    var details: (Tab) -> [String: Any]
    /// Opens a new tab and, if asked, shows it.
    var open: (_ url: String, _ select: Bool) -> Tab
    var navigate: (Tab, String) -> Void
    var select: (Tab) -> Void
    var close: (Tab) -> Void
    var window: () -> Widget?
    /// A line for the status bar.
    var report: (String) -> Void
}

/// The MCP server on Linux: GIO's socket service on the GTK main loop, bound to 127.0.0.1.
/// The checks, JSON-RPC and the tool list are shared with the Mac (Sources/Core/McpProtocol.swift);
/// here are the sockets and the tools' work on WebKitGTK views.
final class McpServer {
    private let token: String
    private let browser: McpBrowser
    private let tools = McpProtocol.tools(image: "PNG")
    private var service: OpaquePointer?
    private var open = 0
    /// Tab ids for list_tabs; Linux tabs have none of their own. Kept while the tab exists.
    private var ids: [(tab: WeakTab, id: Int)] = []
    private var nextId = 1

    private struct WeakTab { weak var tab: Tab? }

    private init(token: String, browser: McpBrowser) {
        self.token = token
        self.browser = browser
    }

    /// Starts the server on `port` (`mcpPort`; 0 is off) or reports why it could not.
    static func start(port: Int, browser: McpBrowser) -> McpServer? {
        guard port > 0, port < 65536 else { return nil }
        do {
            let server = McpServer(token: try McpProtocol.loadToken(), browser: browser)
            try server.listen(UInt16(port))
            return server
        } catch {
            browser.report("MCP server not started: " + error.localizedDescription)
            return nil
        }
    }

    // MARK: sockets

    private func listen(_ port: UInt16) throws {
        let s = g_socket_service_new()!
        // This machine only: the loopback address, never every interface.
        let loopback = g_inet_address_new_loopback(G_SOCKET_FAMILY_IPV4)
        let address = g_inet_socket_address_new(loopback, port)
        defer {
            g_object_unref(raw(O(address)))
            g_object_unref(raw(O(loopback)))
        }
        // Room for a burst of connections while the main loop is busy; those over the limit are closed at once.
        g_socket_listener_set_backlog(P(O(s)), 64)
        var error: UnsafeMutablePointer<GError>?
        let added = g_socket_listener_add_address(P(O(s)), address, G_SOCKET_TYPE_STREAM, G_SOCKET_PROTOCOL_TCP,
                                                  nil, nil, &error)
        if added == 0 {
            let text = error.map { String(cString: $0.pointee.message) } ?? "cannot listen"
            if let error { g_error_free(error) }
            g_object_unref(raw(O(s)))
            throw NSError(domain: "Lean", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
        }
        let incoming: @convention(c) (gpointer?, OpaquePointer?, gpointer?, gpointer?) -> gboolean = { _, conn, _, d in
            Unmanaged<McpServer>.fromOpaque(d!).takeUnretainedValue().accept(conn)
            return 1
        }
        // The server lives as long as the app; the signal keeps it.
        g_signal_connect_data(raw(O(s)), "incoming", unsafeBitCast(incoming, to: GCallback.self),
                              Unmanaged.passRetained(self).toOpaque(), nil, GConnectFlags(rawValue: 0))
        g_socket_service_start(P(O(s)))
        service = O(s)
    }

    /// One client connection; all of it runs on the main loop.
    private final class Connection {
        let stream: OpaquePointer
        let cancellable = g_cancellable_new()
        var buffer = Data()
        /// The request has not arrived completely yet; only then can it time out.
        var reading = true
        var closed = false

        init(_ stream: OpaquePointer) {
            self.stream = stream
            g_object_ref(raw(stream))
        }
    }

    private func accept(_ conn: OpaquePointer?) {
        guard let conn else { return }
        guard open < McpProtocol.maxConnections else {
            g_io_stream_close(P(conn), nil, nil)
            return
        }
        open += 1
        let c = Connection(conn)
        // Half-sent requests must not pile up (a local program holding connections open).
        _ = after(McpProtocol.requestTimeout) { [weak self] in
            if c.reading { self?.close(c) }
        }
        read(c)
    }

    private func read(_ c: Connection) {
        let input = g_io_stream_get_input_stream(P(c.stream))
        let data = Unmanaged.passRetained(Pending(self, c)).toOpaque()
        g_input_stream_read_bytes_async(input, 1 << 18, G_PRIORITY_DEFAULT, c.cancellable, { obj, res, d in
            let p = Unmanaged<Pending>.fromOpaque(d!).takeRetainedValue()
            var error: UnsafeMutablePointer<GError>?
            let bytes = g_input_stream_read_bytes_finish(P(OpaquePointer(obj)), res, &error)
            if let error { g_error_free(error) }
            p.server.received(p.connection, bytes)
            if let bytes { g_bytes_unref(bytes) }
        }, data)
    }

    /// What a callback needs; retained for the time of the call.
    private final class Pending {
        let server: McpServer
        let connection: Connection
        var buffer: UnsafeMutableRawPointer?
        init(_ s: McpServer, _ c: Connection) { server = s; connection = c }
    }

    private func received(_ c: Connection, _ bytes: OpaquePointer?) {
        guard !c.closed else { return }
        var size: gsize = 0
        guard let bytes, let p = g_bytes_get_data(bytes, &size), size > 0 else {
            close(c)  // end of stream or an error before a whole request
            return
        }
        c.buffer.append(p.assumingMemoryBound(to: UInt8.self), count: Int(size))
        switch McpProtocol.parse(c.buffer) {
        case .request(let req):
            c.reading = false
            c.buffer = Data()
            McpProtocol.handle(req, token: token, tools: tools, version: leanVersion,
                               call: { [weak self] name, args, reply in
                                   guard let self else { reply([["type": "text", "text": "browser is closing"]], true); return }
                                   self.call(name, args, reply)
                               },
                               respond: { [weak self] response in self?.send(c, response) })
        case .invalid:
            close(c)
        case .incomplete:
            read(c)
        }
    }

    private func send(_ c: Connection, _ response: Data) {
        guard !c.closed else { return }
        let output = g_io_stream_get_output_stream(P(c.stream))
        let pending = Pending(self, c)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(1, response.count), alignment: 1)
        response.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: response.count)
        pending.buffer = buffer
        g_output_stream_write_all_async(output, buffer, gsize(response.count), G_PRIORITY_DEFAULT, c.cancellable, { obj, res, d in
            let p = Unmanaged<Pending>.fromOpaque(d!).takeRetainedValue()
            var error: UnsafeMutablePointer<GError>?
            _ = g_output_stream_write_all_finish(P(OpaquePointer(obj)), res, nil, &error)
            if let error { g_error_free(error) }
            p.buffer?.deallocate()
            p.server.close(p.connection)
        }, Unmanaged.passRetained(pending).toOpaque())
    }

    private func close(_ c: Connection) {
        guard !c.closed else { return }
        c.closed = true
        c.reading = false
        g_cancellable_cancel(c.cancellable)
        g_io_stream_close(P(c.stream), nil, nil)
        g_object_unref(raw(c.stream))
        g_object_unref(raw(O(c.cancellable)))
        open -= 1
    }

    // MARK: tools

    private func id(of tab: Tab) -> Int {
        if let e = ids.first(where: { $0.tab.tab === tab }) { return e.id }
        ids.removeAll { $0.tab.tab == nil }
        let n = nextId
        nextId += 1
        ids.append((WeakTab(tab: tab), n))
        return n
    }

    private func info(_ tab: Tab) -> [String: Any] {
        ["id": id(of: tab), "title": tab.title, "url": tab.url, "live": tab.view != nil,
         "current": tab === browser.current()].merging(browser.details(tab)) { a, _ in a }
    }

    private func call(_ name: String, _ args: [String: Any], _ reply: @escaping McpProtocol.Reply) {
        func ok(_ value: Any) { reply(McpProtocol.text(value), false) }
        func fail(_ text: String) { reply([["type": "text", "text": text]], true) }
        func target() -> Tab? {
            if let n = args["tab_id"] as? Int { return browser.tabs().first { id(of: $0) == n } }
            return browser.current()
        }

        switch name {
        case "list_tabs":
            ok(browser.tabs().map { info($0) })
        case "read_page":
            guard let tab = target() else { fail("no such tab"); return }
            guard !McpServer.isExtensionPage(tab.url) else { fail("extension pages are not readable"); return }
            guard let view = tab.view else { fail("tab \(id(of: tab)) is suspended; call select_tab first"); return }
            let limit = McpProtocol.readLimit(args)
            let tabId = id(of: tab)
            // In Lean's isolated world, so the page's own scripts cannot change what is read.
            evaluate(view, McpProtocol.readScript) { result in
                guard case .string(let text) = result else { fail("could not read page"); return }
                ok(["id": tabId, "title": tab.title, "url": tab.url, "loading": webkit_web_view_is_loading(P(view)) != 0,
                    "truncated": text.count > limit, "text": String(text.prefix(limit))])
            }
        case "open_url":
            guard let url = McpProtocol.webURL(args) else { fail("url must be an http or https URL"); return }
            let show = args["select"] as? Bool ?? true
            if args["new_tab"] as? Bool ?? true || browser.current() == nil {
                ok(info(browser.open(url, show)))
            } else if let c = browser.current() {
                browser.navigate(c, url)
                ok(info(c))
            }
        case "select_tab":
            guard args["tab_id"] != nil, let tab = target() else { fail("no such tab"); return }
            browser.select(tab)
            ok(info(tab))
        case "close_tab":
            guard args["tab_id"] != nil, let tab = target() else { fail("no such tab"); return }
            let n = id(of: tab)
            browser.close(tab)
            ok(["closed": n])
        case "screenshot":
            guard let tab = browser.current(), let view = tab.view else { fail("no current tab"); return }
            guard !McpServer.isExtensionPage(tab.url) else { fail("extension pages are not readable"); return }
            if args["window"] as? Bool ?? false {
                windowShot(tries: 5) { png in
                    guard let png else { fail("screenshot failed"); return }
                    reply([["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"]], false)
                }
                return
            }
            snapshot(view) { png in
                guard let png else { fail("screenshot failed"); return }
                reply([["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"]], false)
            }
        default:
            fail("unknown tool: " + name)
        }
    }

    /// WebKitGTK has no extensions, but the rule stays: an extension's page is never read or captured.
    static func isExtensionPage(_ url: String) -> Bool {
        let u = url.lowercased()
        return ["webkit-extension:", "safari-web-extension:", "chrome-extension:", "moz-extension:"].contains { u.hasPrefix($0) }
    }

    /// The visible part of the page as PNG.
    private func snapshot(_ view: Widget, _ done: @escaping (Data?) -> Void) {
        final class Box { let f: (Data?) -> Void; init(_ f: @escaping (Data?) -> Void) { self.f = f } }
        let data = Unmanaged.passRetained(Box(done)).toOpaque()
        webkit_web_view_get_snapshot(P(view), WEBKIT_SNAPSHOT_REGION_VISIBLE, WEBKIT_SNAPSHOT_OPTIONS_NONE, nil, { obj, res, d in
            let box = Unmanaged<Box>.fromOpaque(d!).takeRetainedValue()
            var error: UnsafeMutablePointer<GError>?
            let texture = webkit_web_view_get_snapshot_finish(P(OpaquePointer(obj)), res, &error)
            if let error { g_error_free(error) }
            guard let texture else { box.f(nil); return }
            box.f(McpServer.png(O(texture)))
            g_object_unref(raw(O(texture)))
        }, data)
    }

    /// The window as PNG. Right after the page changed GTK may have no picture of it yet; then the
    /// next frames are tried.
    private func windowShot(tries: Int, _ done: @escaping (Data?) -> Void) {
        if let png = windowPNG() { done(png); return }
        guard tries > 1 else { done(nil); return }
        _ = after(0.1) { [weak self] in
            guard let self else { done(nil); return }
            self.windowShot(tries: tries - 1, done)
        }
    }

    /// The whole window (sidebar, page, status line) as GTK draws it.
    private func windowPNG() -> Data? {
        guard let window = browser.window(), let renderer = gtk_native_get_renderer(P(window)) else { return nil }
        let width = gtk_widget_get_width(P(window)), height = gtk_widget_get_height(P(window))
        guard width > 0, height > 0 else { return nil }
        let paintable = gtk_widget_paintable_new(P(window))
        defer { g_object_unref(raw(O(paintable))) }
        let snap = gtk_snapshot_new()
        gdk_paintable_snapshot(paintable, P(O(snap)), Double(width), Double(height))
        guard let node = gtk_snapshot_free_to_node(snap) else { return nil }
        defer { gsk_render_node_unref(node) }
        guard let texture = gsk_renderer_render_texture(renderer, node, nil) else { return nil }
        defer { g_object_unref(raw(O(texture))) }
        return McpServer.png(O(texture))
    }

    private static func png(_ texture: OpaquePointer?) -> Data? {
        guard let bytes = gdk_texture_save_to_png_bytes(P(texture)) else { return nil }
        defer { g_bytes_unref(bytes) }
        var size: gsize = 0
        guard let p = g_bytes_get_data(bytes, &size), size > 0 else { return nil }
        return Data(bytes: p, count: Int(size))
    }
}
