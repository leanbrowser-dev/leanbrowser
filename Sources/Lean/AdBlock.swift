import Foundation
import WebKit

/// Blocks ads and trackers with WebKit's own content blocker. The lists (EasyList, EasyPrivacy)
/// are downloaded once a week, converted by `Blocklist` and compiled by WebKit into a store on
/// disk. At start only the compiled lists are looked up (well under a millisecond); downloading,
/// converting and compiling happen later, in the background.
///
/// Files, in ~/Library/Caches/Lean/adblock: `<id>.txt` the downloaded list, `<id>.json` the
/// converted rules without the per-site switch, `state.json` which sites each compiled list
/// allows, and WebKit's compiled store. All of it can be deleted; it is fetched again.
final class AdBlock {
    struct Source {
        let id: String
        let url: URL
    }

    static let sources = [
        Source(id: "easylist", url: URL(string: "https://easylist.to/easylist/easylist.txt")!),
        Source(id: "easyprivacy", url: URL(string: "https://easylist.to/easylist/easyprivacy.txt")!),
    ]

    static let dir: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches")
        return caches.appendingPathComponent("Lean/adblock", isDirectory: true)
    }()

    private static let maxAge: TimeInterval = 7 * 24 * 3600
    private static let maxDownload = 20 * 1024 * 1024

    private let ucc: WKUserContentController
    private lazy var store: WKContentRuleListStore? = {
        try? FileManager.default.createDirectory(at: AdBlock.dir, withIntermediateDirectories: true)
        return WKContentRuleListStore(url: AdBlock.dir.appendingPathComponent("compiled", isDirectory: true))
    }()
    private var attached: [String: WKContentRuleList] = [:]
    private var enabled = false
    private var allow: [String] = []
    /// Lists being compiled, and the callbacks waiting for all of them.
    private var compiling: Set<String> = []
    private var again: Set<String> = []
    private var waiting: [() -> Void] = []
    private var downloading: Set<String> = []
    private var timer: Timer?
    /// Short messages for the status line.
    var report: ((String) -> Void)?

    init(_ ucc: WKUserContentController) {
        self.ucc = ucc
    }

    /// Takes the switch and the per-site list from the config. Cheap if nothing changed; `done`
    /// runs once the lists in use match the new per-site list.
    func apply(enabled: Bool, allow: [String], done: (() -> Void)? = nil) {
        let allow = Array(Set(allow.compactMap(Blocklist.domain))).sorted()
        let allowChanged = allow != self.allow
        self.allow = allow
        guard enabled else {
            self.enabled = false
            timer?.invalidate()
            timer = nil
            for list in attached.values { ucc.remove(list) }
            attached = [:]
            done?()
            return
        }
        if let done { waiting.append(done) }
        if !self.enabled {
            self.enabled = true
            attachStored()
            // Weekly refresh, checked hourly; the first check waits until the session is loaded.
            timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.refreshStale() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.refreshStale() }
        } else if allowChanged {
            for s in AdBlock.sources { compile(s.id) }
        }
        finishIfIdle()
    }

    // MARK: steps

    /// At start: the compiled lists from the store, if they were made for the current per-site
    /// list; else they are compiled again, or downloaded if there is nothing to compile from.
    private func attachStored() {
        let state = AdBlock.readState()
        for s in AdBlock.sources {
            store?.lookUpContentRuleList(forIdentifier: s.id) { [weak self] list, _ in
                guard let self, self.enabled else { return }
                if let list, state[s.id] == self.allow {
                    self.attach(s.id, list)
                } else if FileManager.default.fileExists(atPath: AdBlock.file(s.id, "json").path) {
                    if let list { self.attach(s.id, list) }   // the old one until the new one is ready
                    self.compile(s.id)
                } else {
                    // First start: give the session a few seconds before the download.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.download(s) }
                }
            }
        }
    }

    private func attach(_ id: String, _ list: WKContentRuleList) {
        if let old = attached[id] { ucc.remove(old) }
        guard enabled else { return }
        ucc.add(list)
        attached[id] = list
    }

    private func refreshStale() {
        guard enabled else { return }
        for s in AdBlock.sources {
            let date = (try? FileManager.default.attributesOfItem(atPath: AdBlock.file(s.id, "txt").path))?[.modificationDate] as? Date
            if date.map({ Date().timeIntervalSince($0) > AdBlock.maxAge }) ?? true { download(s) }
        }
    }

    private func download(_ s: Source) {
        guard enabled, !downloading.contains(s.id), s.url.scheme == "https" else { return }
        downloading.insert(s.id)
        var request = URLRequest(url: s.url, timeoutInterval: 60)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
            // Off the main thread: checked and converted here, about a second for EasyList.
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            var result: Blocklist.Result?
            if ok, let data, data.count < AdBlock.maxDownload, let text = String(data: data, encoding: .utf8),
               text.hasPrefix("[Adblock Plus") {
                let converted = Blocklist.convert(text)
                // A list that turns into almost nothing is broken; the old one stays.
                if converted.rules > 1000 {
                    try? FileManager.default.createDirectory(at: AdBlock.dir, withIntermediateDirectories: true)
                    try? data.write(to: AdBlock.file(s.id, "txt"), options: .atomic)
                    try? Data(converted.json.utf8).write(to: AdBlock.file(s.id, "json"), options: .atomic)
                    result = converted
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.downloading.remove(s.id)
                guard result != nil else {
                    self.report?("Ad blocking: \(s.id) could not be downloaded; trying again in an hour")
                    return
                }
                self.compile(s.id)
            }
        }.resume()
    }

    /// Compiles the converted list with the current per-site list (about two seconds for
    /// EasyList, in WebKit's own process) and puts it in place of the old one.
    private func compile(_ id: String) {
        guard enabled else { return }
        if compiling.contains(id) { again.insert(id); return }
        compiling.insert(id)
        let allow = self.allow
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let base = (try? String(contentsOf: AdBlock.file(id, "json"), encoding: .utf8)) ?? ""
            let json = Blocklist.withAllow(base, allow)
            DispatchQueue.main.async {
                guard let self, let store = self.store, !base.isEmpty else { self?.compiled(id, nil, allow); return }
                store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) { [weak self] list, error in
                    if error != nil { self?.report?("Ad blocking: WebKit refused the \(id) rules") }
                    self?.compiled(id, list, allow)
                }
            }
        }
    }

    private func compiled(_ id: String, _ list: WKContentRuleList?, _ allow: [String]) {
        compiling.remove(id)
        if let list {
            attach(id, list)
            var state = AdBlock.readState()
            state[id] = allow
            AdBlock.writeState(state)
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

    private static func file(_ id: String, _ ext: String) -> URL { dir.appendingPathComponent("\(id).\(ext)") }

    /// List id -> the per-site list its compiled rules were made with.
    private static func readState() -> [String: [String]] {
        guard let data = try? Data(contentsOf: file("state", "json")) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: [String]] ?? [:]
    }

    private static func writeState(_ state: [String: [String]]) {
        if let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) {
            try? data.write(to: file("state", "json"), options: .atomic)
        }
    }
}
