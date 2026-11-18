import Foundation
import WebKit

/// Ad blocking on the Mac: `AdBlockLists` (Sources/Core) with WKContentRuleListStore. Files in
/// ~/Library/Caches/Lean/adblock.
final class AdBlock: AdBlockHost {
    static let dir: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches")
        return caches.appendingPathComponent("Lean/adblock", isDirectory: true)
    }()

    private let ucc: WKUserContentController
    private lazy var store: WKContentRuleListStore? = {
        try? FileManager.default.createDirectory(at: AdBlock.dir, withIntermediateDirectories: true)
        return WKContentRuleListStore(url: AdBlock.dir.appendingPathComponent("compiled", isDirectory: true))
    }()
    private lazy var lists = AdBlockLists(dir: AdBlock.dir, host: self)
    /// Short messages for the status line.
    var report: ((String) -> Void)? {
        get { lists.report }
        set { lists.report = newValue }
    }

    init(_ ucc: WKUserContentController) {
        self.ucc = ucc
    }

    /// Takes the switch and the per-site list from the config. Cheap if nothing changed; `done`
    /// runs once the lists in use match the new per-site list.
    func apply(enabled: Bool, allow: [String], done: (() -> Void)? = nil) {
        lists.apply(enabled: enabled, allow: allow, done: done)
    }

    // MARK: AdBlockHost

    func lookUp(_ id: String, _ done: @escaping (WKContentRuleList?) -> Void) {
        guard let store else { done(nil); return }
        store.lookUpContentRuleList(forIdentifier: id) { list, _ in done(list) }
    }

    func compile(_ id: String, _ json: String, _ done: @escaping (WKContentRuleList?) -> Void) {
        guard let store else { done(nil); return }
        store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) { list, _ in done(list) }
    }

    func attach(_ list: WKContentRuleList) { ucc.add(list) }
    func detach(_ list: WKContentRuleList) { ucc.remove(list) }

    func download(_ url: URL, _ done: @escaping (Data?) -> Void) {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: request) { data, response, _ in
            done((response as? HTTPURLResponse)?.statusCode == 200 ? data : nil)
        }.resume()
    }

    func onMain(_ f: @escaping () -> Void) { DispatchQueue.main.async(execute: f) }
    func after(_ seconds: Double, _ f: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: f)
    }
}
