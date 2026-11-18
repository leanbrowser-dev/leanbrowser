import Foundation

/// What a system gives ad blocking: WebKit's store of compiled lists (WKContentRuleListStore on
/// the Mac, WebKitUserContentFilterStore on Linux), the content managers the lists go into, a
/// download, and its main loop. Everything else is in `AdBlockLists`.
protocol AdBlockHost: AnyObject {
    /// A compiled list as WebKit hands it out.
    associatedtype List
    /// The compiled list stored under `id`, or nil. `done` runs on the main loop.
    func lookUp(_ id: String, _ done: @escaping (List?) -> Void)
    /// Compiles WebKit content-blocker JSON and stores it under `id`; nil if WebKit refused it.
    /// `done` runs on the main loop.
    func compile(_ id: String, _ json: String, _ done: @escaping (List?) -> Void)
    func attach(_ list: List)
    func detach(_ list: List)
    /// The body of an https GET if the answer was 200, else nil. `done` may run on any thread.
    func download(_ url: URL, _ done: @escaping (Data?) -> Void)
    func onMain(_ f: @escaping () -> Void)
    func after(_ seconds: Double, _ f: @escaping () -> Void)
}

/// Blocks ads and trackers with WebKit's own content blocker, the same on the Mac and on Linux.
/// The lists (EasyList, EasyPrivacy) are downloaded once a week, converted by `Blocklist` and
/// compiled by WebKit into a store on disk. At start only the compiled lists are looked up (well
/// under a millisecond); downloading, converting and compiling happen later, in the background.
///
/// Files, in `dir`: `<id>.txt` the downloaded list, `<id>.json` the converted rules without the
/// per-site switch, `state.json` which sites each compiled list allows, and WebKit's compiled
/// store in `compiled/`. All of it can be deleted; it is fetched again.
final class AdBlockLists<Host: AdBlockHost> {
    struct Source {
        let id: String
        let url: URL
    }

    static var sources: [Source] {
        [Source(id: "easylist", url: URL(string: "https://easylist.to/easylist/easylist.txt")!),
         Source(id: "easyprivacy", url: URL(string: "https://easylist.to/easylist/easyprivacy.txt")!)]
    }

    private static var maxAge: TimeInterval { 7 * 24 * 3600 }
    static var maxDownload: Int { 20 * 1024 * 1024 }

    let dir: URL
    private weak var host: Host?
    private var attached: [String: Host.List] = [:]
    private var enabled = false
    private var allow: [String] = []
    /// Lists being compiled, and the callbacks waiting for all of them.
    private var compiling: Set<String> = []
    private var again: Set<String> = []
    private var waiting: [() -> Void] = []
    private var downloading: Set<String> = []
    /// Bumped when blocking is turned off, so the hourly check of an earlier start stops.
    private var generation = 0
    /// Short messages for the status line.
    var report: ((String) -> Void)?

    init(dir: URL, host: Host) {
        self.dir = dir
        self.host = host
    }

    /// The compiled lists in use, for a content manager that is set up after they were attached.
    var lists: [Host.List] { Array(attached.values) }

    /// Takes the switch and the per-site list from the config. Cheap if nothing changed; `done`
    /// runs once the lists in use match the new per-site list.
    func apply(enabled: Bool, allow: [String], done: (() -> Void)? = nil) {
        let allow = Array(Set(allow.compactMap(Blocklist.domain))).sorted()
        let allowChanged = allow != self.allow
        self.allow = allow
        guard enabled else {
            if self.enabled { generation += 1 }
            self.enabled = false
            for list in attached.values { host?.detach(list) }
            attached = [:]
            done?()
            return
        }
        if let done { waiting.append(done) }
        if !self.enabled {
            self.enabled = true
            attachStored()
            // Weekly refresh, checked hourly; the first check waits until the session is loaded.
            let g = generation
            host?.after(20) { [weak self] in self?.hourly(g) }
        } else if allowChanged {
            for s in Self.sources { compile(s.id) }
        }
        finishIfIdle()
    }

    private func hourly(_ g: Int) {
        guard enabled, g == generation else { return }
        refreshStale()
        host?.after(3600) { [weak self] in self?.hourly(g) }
    }

    // MARK: steps

    /// At start: the compiled lists from the store, if they were made for the current per-site
    /// list; else they are compiled again, or downloaded if there is nothing to compile from.
    private func attachStored() {
        let state = readState()
        for s in Self.sources {
            host?.lookUp(s.id) { [weak self] list in
                guard let self, self.enabled else { return }
                if let list, state[s.id] == self.allow {
                    self.attach(s.id, list)
                } else if FileManager.default.fileExists(atPath: self.file(s.id, "json").path) {
                    if let list { self.attach(s.id, list) }   // the old one until the new one is ready
                    self.compile(s.id)
                } else {
                    // First start: give the session a few seconds before the download.
                    self.host?.after(5) { [weak self] in self?.download(s) }
                }
            }
        }
    }

    private func attach(_ id: String, _ list: Host.List) {
        if let old = attached.removeValue(forKey: id) { host?.detach(old) }
        guard enabled else { return }
        host?.attach(list)
        attached[id] = list
    }

    private func refreshStale() {
        guard enabled else { return }
        for s in Self.sources {
            let date = (try? FileManager.default.attributesOfItem(atPath: file(s.id, "txt").path))?[.modificationDate] as? Date
            if date.map({ Date().timeIntervalSince($0) > Self.maxAge }) ?? true { download(s) }
        }
    }

    private func download(_ s: Source) {
        guard enabled, let host, !downloading.contains(s.id), s.url.scheme == "https" else { return }
        downloading.insert(s.id)
        let txt = file(s.id, "txt"), json = file(s.id, "json"), dir = self.dir
        // Holds on to self until the download is done (a minute at most).
        host.download(s.url) { data in
            // Off the main thread: checked and converted here, about a second for EasyList.
            DispatchQueue.global(qos: .utility).async {
                var ok = false
                if let data, data.count < Self.maxDownload, let text = String(data: data, encoding: .utf8),
                   text.hasPrefix("[Adblock Plus") {
                    let converted = Blocklist.convert(text)
                    // A list that turns into almost nothing is broken; the old one stays.
                    if converted.rules > 1000 {
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        try? data.write(to: txt, options: .atomic)
                        try? Data(converted.json.utf8).write(to: json, options: .atomic)
                        ok = true
                    }
                }
                host.onMain {
                    self.downloading.remove(s.id)
                    guard ok else {
                        self.report?("Ad blocking: \(s.id) could not be downloaded; trying again in an hour")
                        return
                    }
                    self.compile(s.id)
                }
            }
        }
    }

    /// Compiles the converted list with the current per-site list (a few seconds for EasyList,
    /// in WebKit's own process) and puts it in place of the old one.
    private func compile(_ id: String) {
        guard enabled else { return }
        if compiling.contains(id) { again.insert(id); return }
        compiling.insert(id)
        let allow = self.allow, source = file(id, "json")
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let base = (try? String(contentsOf: source, encoding: .utf8)) ?? ""
            let json = Blocklist.withAllow(base, allow)
            self?.host?.onMain { [weak self] in
                guard let self else { return }
                guard let host = self.host, !base.isEmpty else { self.compiled(id, nil, allow); return }
                host.compile(id, json) { [weak self] list in
                    if list == nil { self?.report?("Ad blocking: WebKit refused the \(id) rules") }
                    self?.compiled(id, list, allow)
                }
            }
        }
    }

    private func compiled(_ id: String, _ list: Host.List?, _ allow: [String]) {
        compiling.remove(id)
        if let list {
            attach(id, list)
            var state = readState()
            state[id] = allow
            writeState(state)
        }
        if again.remove(id) != nil || (list != nil && allow != self.allow) { compile(id); return }
        finishIfIdle()
    }

    private func finishIfIdle() {
        guard compiling.isEmpty, !waiting.isEmpty else { return }
        let callbacks = waiting
        waiting = []
        callbacks.forEach { $0() }
    }

    // MARK: files

    private func file(_ id: String, _ ext: String) -> URL { dir.appendingPathComponent("\(id).\(ext)") }

    /// List id -> the per-site list its compiled rules were made with.
    private func readState() -> [String: [String]] {
        guard let data = try? Data(contentsOf: file("state", "json")) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: [String]] ?? [:]
    }

    private func writeState(_ state: [String: [String]]) {
        if let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) {
            try? data.write(to: file("state", "json"), options: .atomic)
        }
    }
}
