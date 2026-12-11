import CGtk

// Thin helpers over the GTK C API. Widgets are kept as OpaquePointer; `P` turns one into the
// typed pointer a function wants, so a call reads `gtk_window_set_child(P(window), child)`.

typealias Widget = OpaquePointer

extension OpaquePointer {
    /// So `OpaquePointer(x)` reads the same whether x is typed or already opaque.
    init(_ o: OpaquePointer) { self = o }
}

@inline(__always) func P<T>(_ o: OpaquePointer?) -> UnsafeMutablePointer<T>? { UnsafeMutablePointer<T>(o) }
/// For functions that take the widget as an opaque pointer (GTK types without public fields).
@inline(__always) func P(_ o: OpaquePointer?) -> OpaquePointer? { o }
@inline(__always) func O(_ o: OpaquePointer?) -> OpaquePointer? { o }
@inline(__always) func O<T>(_ p: UnsafeMutablePointer<T>?) -> OpaquePointer? { OpaquePointer(p) }
@inline(__always) func raw(_ o: OpaquePointer?) -> gpointer? { UnsafeMutableRawPointer(o) }

/// A C string GLib allocated; freed after reading.
func takeString(_ p: UnsafeMutablePointer<CChar>?) -> String? {
    guard let p else { return nil }
    defer { g_free(p) }
    return String(cString: p)
}

// MARK: signals

/// Holds a Swift closure for the life of a signal connection.
private final class Box<F> {
    let f: F
    init(_ f: F) { self.f = f }
}

private let release: GClosureNotify = { data, _ in
    if let data { Unmanaged<AnyObject>.fromOpaque(data).release() }
}

private func connect<F>(_ obj: OpaquePointer?, _ signal: String, _ f: F, _ thunk: GCallback) {
    let box = Unmanaged.passRetained(Box(f) as AnyObject).toOpaque()
    g_signal_connect_data(raw(obj), signal, thunk, box, release, GConnectFlags(rawValue: 0))
}

private func unbox<F>(_ data: gpointer?) -> F {
    (Unmanaged<AnyObject>.fromOpaque(data!).takeUnretainedValue() as! Box<F>).f
}

/// Signals whose handler takes only the sender: activate, clicked, changed. Not notify::…, which passes a GParamSpec (on1).
func on(_ obj: OpaquePointer?, _ signal: String, _ f: @escaping () -> Void) {
    let thunk: @convention(c) (gpointer?, gpointer?) -> Void = { _, d in (unbox(d) as () -> Void)() }
    connect(obj, signal, f, unsafeBitCast(thunk, to: GCallback.self))
}

/// Signals with one pointer argument after the sender (notify::x passes a GParamSpec).
func on1(_ obj: OpaquePointer?, _ signal: String, _ f: @escaping (gpointer?) -> Void) {
    let thunk: @convention(c) (gpointer?, gpointer?, gpointer?) -> Void = { _, a, d in (unbox(d) as (gpointer?) -> Void)(a) }
    connect(obj, signal, f, unsafeBitCast(thunk, to: GCallback.self))
}

/// Signals with one integer (enum) argument: load-changed.
func onInt(_ obj: OpaquePointer?, _ signal: String, _ f: @escaping (UInt32) -> Void) {
    let thunk: @convention(c) (gpointer?, UInt32, gpointer?) -> Void = { _, a, d in (unbox(d) as (UInt32) -> Void)(a) }
    connect(obj, signal, f, unsafeBitCast(thunk, to: GCallback.self))
}

/// Signals that return a boolean and take nothing else: close-request.
func onBool(_ obj: OpaquePointer?, _ signal: String, _ f: @escaping () -> Bool) {
    let thunk: @convention(c) (gpointer?, gpointer?) -> gboolean = { _, d in (unbox(d) as () -> Bool)() ? 1 : 0 }
    connect(obj, signal, f, unsafeBitCast(thunk, to: GCallback.self))
}

/// scroll of a GtkEventControllerScroll: (dx, dy) -> handled.
func onScroll(_ obj: OpaquePointer?, _ f: @escaping (Double, Double) -> Bool) {
    let thunk: @convention(c) (gpointer?, Double, Double, gpointer?) -> gboolean = { _, dx, dy, d in
        (unbox(d) as (Double, Double) -> Bool)(dx, dy) ? 1 : 0
    }
    connect(obj, "scroll", f, unsafeBitCast(thunk, to: GCallback.self))
}

/// decide-policy: (decision, type) -> handled.
func onPolicy(_ obj: OpaquePointer?, _ f: @escaping (OpaquePointer?, UInt32) -> Bool) {
    let thunk: @convention(c) (gpointer?, OpaquePointer?, UInt32, gpointer?) -> gboolean = { _, decision, type, d in
        (unbox(d) as (OpaquePointer?, UInt32) -> Bool)(decision, type) ? 1 : 0
    }
    connect(obj, "decide-policy", f, unsafeBitCast(thunk, to: GCallback.self))
}

/// create: a page asks for a new window; the handler returns the new web view or nil.
func onCreate(_ obj: OpaquePointer?, _ f: @escaping (OpaquePointer?) -> OpaquePointer?) {
    let thunk: @convention(c) (gpointer?, OpaquePointer?, gpointer?) -> OpaquePointer? = { _, action, d in
        (unbox(d) as (OpaquePointer?) -> OpaquePointer?)(action)
    }
    connect(obj, "create", f, unsafeBitCast(thunk, to: GCallback.self))
}

/// decide-destination of a WebKitDownload: (suggested file name) -> handled.
func onDestination(_ obj: OpaquePointer?, _ f: @escaping (String) -> Bool) {
    let thunk: @convention(c) (gpointer?, UnsafePointer<CChar>?, gpointer?) -> gboolean = { _, name, d in
        (unbox(d) as (String) -> Bool)(name.map { String(cString: $0) } ?? "") ? 1 : 0
    }
    connect(obj, "decide-destination", f, unsafeBitCast(thunk, to: GCallback.self))
}

/// load-failed of a WebKitWebView: (load event, failing URI, error) -> handled.
func onLoadFailed(_ obj: OpaquePointer?, _ f: @escaping (UInt32, String, UnsafeMutablePointer<GError>?) -> Bool) {
    let thunk: @convention(c) (gpointer?, UInt32, UnsafePointer<CChar>?, UnsafeMutablePointer<GError>?, gpointer?) -> gboolean = { _, event, uri, error, d in
        (unbox(d) as (UInt32, String, UnsafeMutablePointer<GError>?) -> Bool)(event, uri.map { String(cString: $0) } ?? "", error) ? 1 : 0
    }
    connect(obj, "load-failed", f, unsafeBitCast(thunk, to: GCallback.self))
}

/// open of a GApplication: the files or addresses given on the command line (`lean <url>`) or
/// passed on by a second start, as URIs.
func onOpen(_ obj: OpaquePointer?, _ f: @escaping ([String]) -> Void) {
    let thunk: @convention(c) (gpointer?, UnsafeMutablePointer<OpaquePointer?>?, Int32, UnsafePointer<CChar>?, gpointer?) -> Void = { _, files, n, _, d in
        var uris: [String] = []
        for i in 0..<Int(max(0, n)) {
            if let file = files?[i], let uri = takeString(g_file_get_uri(file)) { uris.append(uri) }
        }
        (unbox(d) as ([String]) -> Void)(uris)
    }
    connect(obj, "open", f, unsafeBitCast(thunk, to: GCallback.self))
}

/// Opens a file with its default application, or (`folder`) shows it in the file manager.
func launchFile(_ path: String, folder: Bool, parent: Widget?) {
    let file = g_file_new_for_path(path)
    let launcher = gtk_file_launcher_new(file)
    if folder {
        gtk_file_launcher_open_containing_folder(launcher, P(parent), nil, nil, nil)
    } else {
        gtk_file_launcher_launch(launcher, P(parent), nil, nil, nil)
    }
    // The running launch holds its own reference.
    g_object_unref(raw(O(launcher)))
    g_object_unref(raw(O(file)))
}

/// key-pressed of a GtkEventControllerKey: (keyval, state) -> handled.
func onKey(_ obj: OpaquePointer?, _ f: @escaping (UInt32, UInt32) -> Bool) {
    let thunk: @convention(c) (gpointer?, UInt32, UInt32, UInt32, gpointer?) -> gboolean = { _, keyval, _, state, d in
        (unbox(d) as (UInt32, UInt32) -> Bool)(keyval, state) ? 1 : 0
    }
    connect(obj, "key-pressed", f, unsafeBitCast(thunk, to: GCallback.self))
}

/// row-activated (or row-selected) of a GtkListBox: the row.
func onRow(_ obj: OpaquePointer?, _ signal: String = "row-activated", _ f: @escaping (OpaquePointer?) -> Void) {
    let thunk: @convention(c) (gpointer?, OpaquePointer?, gpointer?) -> Void = { _, row, d in
        (unbox(d) as (OpaquePointer?) -> Void)(row)
    }
    connect(obj, signal, f, unsafeBitCast(thunk, to: GCallback.self))
}

/// released of a GtkGestureClick: a click on the widget ended.
func onClick(_ obj: OpaquePointer?, _ f: @escaping () -> Void) {
    let thunk: @convention(c) (gpointer?, Int32, Double, Double, gpointer?) -> Void = { _, _, _, _, d in (unbox(d) as () -> Void)() }
    connect(obj, "released", f, unsafeBitCast(thunk, to: GCallback.self))
}

/// pressed of a GtkGestureClick: how many presses in a row (2 for a double click).
func onPress(_ obj: OpaquePointer?, _ f: @escaping (Int) -> Void) {
    let thunk: @convention(c) (gpointer?, Int32, Double, Double, gpointer?) -> Void = { _, n, _, _, d in (unbox(d) as (Int) -> Void)(Int(n)) }
    connect(obj, "pressed", f, unsafeBitCast(thunk, to: GCallback.self))
}

/// resize of a GtkDrawingArea: its new width and height.
func onResize(_ obj: OpaquePointer?, _ f: @escaping (Int, Int) -> Void) {
    let thunk: @convention(c) (gpointer?, Int32, Int32, gpointer?) -> Void = { _, w, h, d in (unbox(d) as (Int, Int) -> Void)(Int(w), Int(h)) }
    connect(obj, "resize", f, unsafeBitCast(thunk, to: GCallback.self))
}

/// drop of a GtkDropTarget: (x, y) inside the widget -> taken.
func onDrop(_ obj: OpaquePointer?, _ f: @escaping (Double, Double) -> Bool) {
    let thunk: @convention(c) (gpointer?, gpointer?, Double, Double, gpointer?) -> gboolean = { _, _, x, y, d in
        (unbox(d) as (Double, Double) -> Bool)(x, y) ? 1 : 0
    }
    connect(obj, "drop", f, unsafeBitCast(thunk, to: GCallback.self))
}

// MARK: main loop

/// Runs `f` once after `seconds` on the GTK main loop; the returned function cancels it.
func after(_ seconds: Double, _ f: @escaping () -> Void) -> () -> Void {
    final class Once {
        var f: (() -> Void)?
        init(_ f: @escaping () -> Void) { self.f = f }
    }
    let once = Once(f)
    let data = Unmanaged.passRetained(once).toOpaque()
    let fire: GSourceFunc = { d in
        let o = Unmanaged<Once>.fromOpaque(d!).takeUnretainedValue()
        o.f?()
        o.f = nil
        return 0
    }
    let done: GDestroyNotify = { d in Unmanaged<Once>.fromOpaque(d!).release() }
    let id = g_timeout_add_full(G_PRIORITY_DEFAULT, guint(max(0, seconds * 1000)), fire, data, done)
    return {
        if once.f != nil {
            once.f = nil
            g_source_remove(id)
        }
    }
}

// MARK: async calls

/// A GAsyncReadyCallback that runs `f` once with the source object and the result.
func asyncCallback(_ f: @escaping (OpaquePointer?, OpaquePointer?) -> Void) -> (GAsyncReadyCallback, gpointer) {
    let data = Unmanaged.passRetained(Box(f) as AnyObject).toOpaque()
    let callback: GAsyncReadyCallback = { obj, res, d in
        let box = Unmanaged<AnyObject>.fromOpaque(d!)
        (box.takeUnretainedValue() as! Box<(OpaquePointer?, OpaquePointer?) -> Void>).f(OpaquePointer(obj), res)
        box.release()
    }
    return (callback, data)
}

// MARK: clipboard

/// Reads the clipboard's text; GTK delivers it later, on the main loop.
func clipboardText(_ widget: Widget, _ done: @escaping (String?) -> Void) {
    let data = Unmanaged.passRetained(Box(done) as AnyObject).toOpaque()
    gdk_clipboard_read_text_async(gtk_widget_get_clipboard(P(widget)), nil, { obj, res, d in
        let box = Unmanaged<AnyObject>.fromOpaque(d!)
        let text = takeString(gdk_clipboard_read_text_finish(OpaquePointer(obj), res, nil))
        (box.takeUnretainedValue() as! Box<(String?) -> Void>).f(text)
        box.release()
    }, data)
}

// MARK: JavaScript

/// What a script returned: a string, a number, a boolean, or nothing.
enum JSResult {
    case string(String)
    case number(Double)
    case bool(Bool)
    case none

    var string: String? { if case .string(let s) = self { return s }; return nil }
    var int: Int? { if case .number(let n) = self { return Int(n) }; return nil }
}

/// The isolated script world. Lean's scripts and its message channel live here, never in the page's.
let leanWorld = "lean"

private func jsResult(_ v: OpaquePointer?) -> JSResult {
    guard let v else { return .none }
    if jsc_value_is_string(v) != 0 { return takeString(jsc_value_to_string(v)).map { .string($0) } ?? .none }
    if jsc_value_is_number(v) != 0 { return .number(jsc_value_to_double(v)) }
    if jsc_value_is_boolean(v) != 0 { return .bool(jsc_value_to_boolean(v) != 0) }
    return .none
}

/// Runs `source` in Lean's world of `view`.
func evaluate(_ view: Widget?, _ source: String, _ done: ((JSResult) -> Void)? = nil) {
    guard let view else { return }
    var data: gpointer?
    if let done { data = Unmanaged.passRetained(Box(done) as AnyObject).toOpaque() }
    let callback: GAsyncReadyCallback? = done == nil ? nil : { obj, res, d in
        let box = Unmanaged<AnyObject>.fromOpaque(d!)
        let f = box.takeUnretainedValue() as! Box<(JSResult) -> Void>
        var error: UnsafeMutablePointer<GError>?
        let value = webkit_web_view_evaluate_javascript_finish(P(OpaquePointer(obj)), res, &error)
        if let error { g_error_free(error) }
        f.f(jsResult(value))
        if let value { g_object_unref(raw(value)) }
        box.release()
    }
    webkit_web_view_evaluate_javascript(P(view), source, -1, leanWorld, nil, nil, callback, data)
}

/// Runs `body` as the body of an async function in Lean's world of `view` and hands over what
/// its promise resolves to.
func callAsync(_ view: Widget?, _ body: String, _ done: @escaping (JSResult) -> Void) {
    guard let view else { return }
    let (callback, data) = asyncCallback { obj, res in
        var error: UnsafeMutablePointer<GError>?
        let value = webkit_web_view_call_async_javascript_function_finish(P(obj), res, &error)
        if let error { g_error_free(error) }
        done(jsResult(value))
        if let value { g_object_unref(raw(value)) }
    }
    webkit_web_view_call_async_javascript_function(P(view), body, -1, nil, leanWorld, nil, nil, callback, data)
}

/// A property of a JSCValue object as a string or boolean (for messages from the page scripts).
func jsProperty(_ object: OpaquePointer?, _ name: String) -> JSResult {
    guard let object, jsc_value_is_object(object) != 0 else { return .none }
    let v = jsc_value_object_get_property(object, name)
    defer { if let v { g_object_unref(raw(v)) } }
    return jsResult(v)
}
