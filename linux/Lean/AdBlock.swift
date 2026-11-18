import CGtk
import Foundation

/// Ad blocking on Linux: `AdBlockLists` (Sources/Core) with WebKitUserContentFilterStore, the
/// downloads through libsoup (which WebKitGTK already brings). Files in ~/.cache/lean/adblock
/// (or $XDG_CACHE_HOME/lean/adblock).
///
/// Every content manager that web views use is handed to `register`; it gets the lists in use at
/// once and every list compiled later, and is dropped by itself when GLib frees it.
final class AdBlock: AdBlockHost {
    /// A compiled list; holds WebKit's reference.
    final class Filter {
        let pointer: OpaquePointer
        init(_ pointer: OpaquePointer) { self.pointer = pointer }
        deinit { webkit_user_content_filter_unref(P(pointer)) }
    }

    static let dir: URL = {
        let env = ProcessInfo.processInfo.environment
        let cache = env["XDG_CACHE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? FileManager.default.homeDirectoryForCurrentUser.path + "/.cache"
        return URL(fileURLWithPath: cache + "/lean/adblock", isDirectory: true)
    }()

    private lazy var store: OpaquePointer? = {
        try? FileManager.default.createDirectory(at: AdBlock.dir, withIntermediateDirectories: true)
        return O(webkit_user_content_filter_store_new(AdBlock.dir.appendingPathComponent("compiled").path))
    }()
    private lazy var soup: OpaquePointer? = {
        let s = O(soup_session_new())
        soup_session_set_timeout(P(s), 60)
        return s
    }()
    private lazy var lists = AdBlockLists(dir: AdBlock.dir, host: self)
    /// The content managers the lists go into (not retained; see `register`).
    private var managers: [OpaquePointer] = []
    private var attached: [Filter] = []
    /// Short messages for the status line.
    var report: ((String) -> Void)? {
        get { lists.report }
        set { lists.report = newValue }
    }

    /// Takes the switch and the per-site list from the config. Cheap if nothing changed; `done`
    /// runs once the lists in use match the new per-site list.
    func apply(enabled: Bool, allow: [String], done: (() -> Void)? = nil) {
        lists.apply(enabled: enabled, allow: allow, done: done)
    }

    /// A WebKitUserContentManager that web views use: it gets the lists in use now and later.
    /// Nothing to undo: it leaves the list by itself when it is freed.
    func register(_ ucm: OpaquePointer) {
        guard !managers.contains(ucm) else { return }
        managers.append(ucm)
        for f in attached { webkit_user_content_manager_add_filter(P(ucm), P(f.pointer)) }
        let box = Unmanaged.passRetained(Weak(self)).toOpaque()
        g_object_weak_ref(P(ucm), { data, gone in
            let box = Unmanaged<Weak>.fromOpaque(data!)
            box.takeUnretainedValue().value?.managers.removeAll { UnsafeMutableRawPointer($0) == UnsafeMutableRawPointer(gone) }
            box.release()
        }, box)
    }

    private final class Weak {
        weak var value: AdBlock?
        init(_ value: AdBlock) { self.value = value }
    }

    // MARK: AdBlockHost

    func lookUp(_ id: String, _ done: @escaping (Filter?) -> Void) {
        guard let store else { done(nil); return }
        webkit_user_content_filter_store_load(P(store), id, nil, { source, result, data in
            let done = AdBlock.take(data) as (Filter?) -> Void
            var error: UnsafeMutablePointer<GError>?
            let filter = webkit_user_content_filter_store_load_finish(P(OpaquePointer(source)), result, &error)
            if let error { g_error_free(error) }
            done(O(filter).map(Filter.init))
        }, AdBlock.give(done))
    }

    func compile(_ id: String, _ json: String, _ done: @escaping (Filter?) -> Void) {
        guard let store else { done(nil); return }
        let bytes = json.utf8CString.withUnsafeBufferPointer { g_bytes_new($0.baseAddress, gsize($0.count - 1)) }
        webkit_user_content_filter_store_save(P(store), id, bytes, nil, { source, result, data in
            let done = AdBlock.take(data) as (Filter?) -> Void
            var error: UnsafeMutablePointer<GError>?
            let filter = webkit_user_content_filter_store_save_finish(P(OpaquePointer(source)), result, &error)
            if let error { g_error_free(error) }
            done(O(filter).map(Filter.init))
        }, AdBlock.give(done))
        g_bytes_unref(bytes)
    }

    func attach(_ list: Filter) {
        attached.append(list)
        for m in managers { webkit_user_content_manager_add_filter(P(m), P(list.pointer)) }
    }

    func detach(_ list: Filter) {
        attached.removeAll { $0 === list }
        for m in managers { webkit_user_content_manager_remove_filter(P(m), P(list.pointer)) }
    }

    func download(_ url: URL, _ done: @escaping (Data?) -> Void) {
        guard let soup, let message = O(soup_message_new("GET", url.absoluteString)) else { done(nil); return }
        let job: (OpaquePointer, OpaquePointer?) -> Void = { message, bytes in
            var data: Data?
            if let bytes {
                if soup_message_get_status(P(message)) == SOUP_STATUS_OK {
                    var size: gsize = 0
                    if let p = g_bytes_get_data(P(bytes), &size) { data = Data(bytes: p, count: Int(size)) }
                }
                g_bytes_unref(P(bytes))
            }
            g_object_unref(raw(message))
            done(data)
        }
        soup_session_send_and_read_async(P(soup), P(message), G_PRIORITY_LOW, nil, { source, result, box in
            let (message, job) = AdBlock.take(box) as (OpaquePointer, (OpaquePointer, OpaquePointer?) -> Void)
            var error: UnsafeMutablePointer<GError>?
            let bytes = soup_session_send_and_read_finish(P(OpaquePointer(source)), result, &error)
            if let error { g_error_free(error) }
            job(message, O(bytes))
        }, AdBlock.give((message, job)))
    }

    func onMain(_ f: @escaping () -> Void) { _ = mainLoopAfter(0, f) }
    func after(_ seconds: Double, _ f: @escaping () -> Void) { _ = mainLoopAfter(seconds, f) }

    // MARK: passing Swift values through C callbacks

    private final class Box<T> {
        let value: T
        init(_ value: T) { self.value = value }
    }

    private static func give<T>(_ value: T) -> gpointer {
        Unmanaged.passRetained(Box(value)).toOpaque()
    }

    private static func take<T>(_ data: gpointer?) -> T {
        Unmanaged<Box<T>>.fromOpaque(data!).takeRetainedValue().value
    }
}

/// `after` of Gtk.swift; the name inside AdBlock is taken by the AdBlockHost method.
private func mainLoopAfter(_ seconds: Double, _ f: @escaping () -> Void) -> () -> Void { Lean.after(seconds, f) }
