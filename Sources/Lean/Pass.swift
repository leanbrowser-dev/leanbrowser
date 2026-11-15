import Foundation
import Security

/// Logins from Proton Pass, read through Proton's `pass-cli`. Lean keeps titles and ids in memory
/// and nothing on disk; a password is fetched only for the item the user picked and is handed
/// straight to the fill script. None of this is reachable through the MCP server.
///
/// The CLI session is Lean's own: it lives in `~/.config/lean/pass-session` and is encrypted with a
/// key that only Lean holds (macOS Keychain, bound to this app). Running `pass-cli` anywhere else
/// finds no session, and the session files are useless without the key.
final class PassStore {
    /// Folder of Lean's CLI session; the CLI insists on mode 700.
    static let sessionDir = Config.dir.appendingPathComponent("pass-session")
    /// Written at every use; its age decides when the session is signed out.
    private static let stamp = Config.dir.appendingPathComponent("pass-last-use")

    private static let keyService = "local.lean.browser.pass-session"
    private var key: String?

    // MARK: what macOS will ask

    static let keyLabel = "Lean: Proton Pass session key"
    static let tokenLabel = "Lean: Proton Pass access token"

    /// What the Keychain takes this build of Lean for: the team of a Developer ID signature, which
    /// is the same for every build, or else the hash of this one build.
    private static let buildId: String? = {
        var code: SecCode?
        var fixed: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &fixed) == errSecSuccess, let fixed,
              SecCodeCopySigningInformation(fixed, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let facts = info as? [String: Any] else { return nil }
        if let team = facts[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty { return "team:" + team }
        guard let hash = facts[kSecCodeInfoUnique as String] as? Data else { return nil }
        return hash.map { String(format: "%02x", $0) }.joined()
    }()

    /// Which build last read which Keychain entry. No secret: it only decides whether Lean
    /// explains the macOS password window before it appears.
    private static let grantsFile = Config.dir.appendingPathComponent("pass-keychain.json")

    private static func grants() -> [String: String] {
        guard let data = try? Data(contentsOf: grantsFile) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: String] ?? [:]
    }

    private static func granted(_ service: String) {
        guard let id = buildId else { return }
        var all = grants()
        if all[service] == id { return }
        all[service] = id
        if let data = try? JSONSerialization.data(withJSONObject: all) { try? data.write(to: grantsFile, options: .atomic) }
    }

    /// True if the entry exists. Looks at the entry only, not at its content, so macOS does not ask.
    private static func exists(_ query: [String: Any]) -> Bool {
        var q = query
        q[kSecReturnAttributes as String] = true
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    /// True if macOS will show its password window when this build reads the entry: the entry is
    /// there and this build has not read it before.
    private static func willAsk(_ service: String, _ query: [String: Any]) -> Bool {
        guard exists(query) else { return false }
        guard let id = buildId else { return true }
        return grants()[service] != id
    }

    private static let keyQuery: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                                  kSecAttrService as String: keyService,
                                                  kSecAttrAccount as String: "session-key"]

    /// True if the next use of the vault makes macOS ask for the login password.
    var keyWillAsk: Bool { key == nil && PassStore.willAsk(PassStore.keyService, PassStore.keyQuery) }
    /// The same for the access token, which is read at every sign-in.
    static var tokenWillAsk: Bool { willAsk(tokenService, tokenQuery) }

    /// The session key from the Keychain, created on first use. macOS asks the user before another
    /// program (or a new build of Lean) may read it.
    private func sessionKey() -> String? {
        if let key { return key }
        let query = PassStore.keyQuery
        var read = query
        read[kSecReturnData as String] = true
        var out: AnyObject?
        if SecItemCopyMatching(read as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
           let text = String(data: data, encoding: .utf8), !text.isEmpty {
            key = text
            PassStore.granted(PassStore.keyService)
            return text
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let fresh = bytes.map { String(format: "%02x", $0) }.joined()
        var add = query
        add[kSecValueData as String] = Data(fresh.utf8)
        add[kSecAttrLabel as String] = PassStore.keyLabel
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return nil }
        PassStore.granted(PassStore.keyService)
        key = fresh
        return fresh
    }

    // MARK: access token

    private static let tokenService = "local.lean.browser.pass-token"
    private static let tokenQuery: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                                    kSecAttrService as String: tokenService,
                                                    kSecAttrAccount as String: "access-token"]

    /// True if a Proton personal access token is stored. Looks at the entry only, not at the token,
    /// so macOS does not ask.
    static func hasToken() -> Bool { exists(tokenQuery) }

    /// Stores a personal access token in the Keychain, bound to Lean like the session key; nil
    /// removes it. With a token Lean signs in by itself, without the web login.
    @discardableResult
    static func setToken(_ token: String?) -> Bool {
        SecItemDelete(tokenQuery as CFDictionary)
        guard let token, !token.isEmpty else { return true }
        var add = tokenQuery
        add[kSecValueData as String] = Data(token.utf8)
        add[kSecAttrLabel as String] = tokenLabel
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return false }
        granted(tokenService)
        return true
    }

    private func token() -> String? {
        var q = PassStore.tokenQuery
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        PassStore.granted(PassStore.tokenService)
        return String(data: data, encoding: .utf8)
    }

    /// Signs in with the stored token: no browser, no second factor. `done` gets an error text or nil.
    func signInWithToken(_ done: @escaping (String?) -> Void) {
        guard let binary = PassStore.binary else { done("pass-cli not found"); return }
        guard var env = environment(), let token = token() else {
            done("Proton Pass: no access to the token in the Keychain")
            return
        }
        env["PROTON_PASS_PERSONAL_ACCESS_TOKEN"] = token
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["login"]
        p.environment = env
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                if proc.terminationStatus == 0 {
                    self?.touch()
                    done(nil)
                } else {
                    done("Proton Pass: the access token was rejected (expired or revoked?); set a new one in the settings")
                }
            }
        }
        do { try p.run() } catch { done(error.localizedDescription); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { if p.isRunning { p.terminate() } }
    }

    /// Environment for the CLI: Lean's session folder and key.
    private func environment() -> [String: String]? {
        guard let key = sessionKey() else { return nil }
        let fm = FileManager.default
        try? fm.createDirectory(at: PassStore.sessionDir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: PassStore.sessionDir.path)
        var env = ProcessInfo.processInfo.environment
        env["PROTON_PASS_SESSION_DIR"] = PassStore.sessionDir.path
        env["PROTON_PASS_KEY_PROVIDER"] = "env"
        env["PROTON_PASS_ENCRYPTION_KEY"] = key
        return env
    }

    static let notSignedIn = "Proton Pass: not signed in"

    /// What the CLI said when it failed, short enough for a message: the last line of its error
    /// output. Never its normal output, which can hold a login address or an item.
    private func reason(_ errors: Data, lines: Int = 1) -> String {
        // The CLI numbers the causes of an error ("0:", "1:", "2:"); the last line alone is the
        // innermost one and does not say which file or step it was.
        var line = (String(data: errors.suffix(2000), encoding: .utf8) ?? "")
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .suffix(lines).joined(separator: "\n")
        // Colour codes of a terminal, and the session key should it ever be echoed.
        line = line.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
        if let key, !key.isEmpty { line = line.replacingOccurrences(of: key, with: "…") }
        return String(line.prefix(200 * lines))
    }

    /// Seconds since the session was last used, or nil if Lean has no session.
    static func idleSeconds() -> TimeInterval? {
        guard let date = (try? FileManager.default.attributesOfItem(atPath: stamp.path))?[.modificationDate] as? Date
        else { return nil }
        return Date().timeIntervalSince(date)
    }

    private func touch() {
        FileManager.default.createFile(atPath: PassStore.stamp.path, contents: Data())
    }

    private func forget() {
        entries = []
        meta = [:]
        loadedAt = nil
        try? FileManager.default.removeItem(at: PassStore.stamp)
    }

    /// Starts Proton's web login: the CLI prints an address, which is opened in the default browser,
    /// and waits until the login is confirmed there. `done` gets an error text or nil.
    func signIn(open: @escaping (URL) -> Void, _ done: @escaping (String?) -> Void) {
        // One sign-in at a time: an older one still waiting for its browser page would work in
        // the same session folder as the new one.
        cancelSignIn()
        guard let binary = PassStore.binary else { done("pass-cli not found"); return }
        guard let env = environment() else { done("Proton Pass: no access to the session key in the Keychain"); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["login"]
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        // Nothing to type into: a question from the CLI fails at once instead of waiting.
        p.standardInput = FileHandle.nullDevice
        var opened = false
        var errors = Data()
        let lock = NSLock()
        var timedOut = false
        // Both pipes are read to the end, or a talkative CLI would stop on a full pipe.
        err.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            lock.lock(); errors.append(data); if errors.count > 8000 { errors = errors.suffix(4000) }; lock.unlock()
        }
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !opened, let text = String(data: data, encoding: .utf8) else { return }
            // Only Proton's own login page is opened, whatever else the output contains.
            for word in text.split(whereSeparator: { $0.isWhitespace }) {
                if let url = URL(string: String(word)), url.scheme == "https",
                   let host = url.host, host == "proton.me" || host.hasSuffix(".proton.me") {
                    opened = true
                    DispatchQueue.main.async { open(url) }
                    break
                }
            }
        }
        p.terminationHandler = { [weak self] proc in
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            lock.lock(); let said = errors; lock.unlock()
            DispatchQueue.main.async {
                guard let self else { return }
                let current = self.signingIn === proc
                if current { self.signingIn = nil }
                if proc.terminationStatus == 0 { self.touch(); done(nil); return }
                // Stopped by Lean itself (a newer sign-in, or quitting): nothing to report.
                if !current { return }
                if timedOut { done("Proton Pass: the sign-in was not confirmed within five minutes"); return }
                if !opened { done("Proton Pass: pass-cli gave no sign-in address.\n\n" + self.reason(said, lines: 8)); return }
                let why = self.reason(said, lines: 8)
                done("Proton Pass: the sign-in failed" + (why.isEmpty ? " or was cancelled" : ". pass-cli says:\n\n" + why))
            }
        }
        do { try p.run() } catch { done(error.localizedDescription); return }
        signingIn = p
        // The CLI waits for the browser; give up after five minutes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { if p.isRunning { timedOut = true; p.terminate() } }
    }

    /// The web sign-in that is waiting for its browser page, if any.
    private var signingIn: Process?

    /// Stops a sign-in that is still waiting. Also called when the app quits: the CLI would
    /// otherwise wait on for minutes without Lean.
    func cancelSignIn() {
        if let p = signingIn, p.isRunning { p.terminate() }
        signingIn = nil
    }

    /// Signs the session out and drops everything kept in memory. With `wait` it blocks for up to
    /// five seconds, for use when the app quits.
    func signOut(wait: Bool = false, _ done: (() -> Void)? = nil) {
        // `pass-cli logout` deletes the session folder. A web sign-in that is still waiting for its
        // browser page would then fail to save its new session there ("Error opening temp session
        // file"), so the timed sign-out waits for it. At quit the sign-in is cancelled first.
        if let p = signingIn, p.isRunning {
            done?()
            return
        }
        // Signing out happens on a timer and at quit, where a macOS password window would come
        // out of nowhere. If reading the key would bring one up, the local session is removed
        // instead; without its files nothing can use it.
        if PassStore.idleSeconds() != nil, keyWillAsk {
            try? FileManager.default.removeItem(at: PassStore.sessionDir)
            forget()
            done?()
            return
        }
        guard PassStore.idleSeconds() != nil, let binary = PassStore.binary, let env = environment() else {
            forget()
            done?()
            return
        }
        forget()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["logout"]
        p.environment = env
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        p.terminationHandler = { proc in
            // If the server could not be reached, at least remove the local session.
            if proc.terminationStatus != 0 { try? FileManager.default.removeItem(at: PassStore.sessionDir) }
            if let done { DispatchQueue.main.async(execute: done) }
        }
        do { try p.run() } catch { try? FileManager.default.removeItem(at: PassStore.sessionDir); done?(); return }
        if wait {
            let deadline = Date().addingTimeInterval(5)
            while p.isRunning, Date() < deadline { usleep(50_000) }
            if p.isRunning { p.terminate(); try? FileManager.default.removeItem(at: PassStore.sessionDir) }
        }
    }

    struct Entry {
        var shareId: String
        var itemId: String
        var title: String
    }

    struct Login {
        var user: String
        var password: String
        var urls: [String]
        var hasTotp: Bool
    }

    private(set) var entries: [Entry] = []
    private var loadedAt: Date?
    private var loading = false
    private var waiting: [(String?) -> Void] = []
    // Concurrent, so the user names of several candidates are fetched side by side.
    private let queue = DispatchQueue(label: "lean.pass", qos: .userInitiated, attributes: .concurrent)

    /// User name and URLs of items that were looked up; kept in memory until the next refresh.
    struct Meta {
        var user: String
        var urls: [String]
    }
    private(set) var meta: [String: Meta] = [:]
    static func key(_ e: Entry) -> String { e.shareId + "/" + e.itemId }

    /// Looks up user name and URLs of the given entries (the list has titles only). Each lookup
    /// starts the CLI, so callers pass a handful of entries, not the whole vault.
    func describe(_ list: [Entry], _ done: @escaping () -> Void) {
        let missing = list.filter { meta[PassStore.key($0)] == nil }
        var left = missing.count
        if left == 0 { done(); return }
        for e in missing {
            login(e) { _, _ in
                left -= 1
                if left == 0 { done() }
            }
        }
    }

    /// The CLI binary; a GUI app does not have the shell's PATH.
    static let binary: String? = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/pass-cli", "/opt/homebrew/bin/pass-cli", "/usr/local/bin/pass-cli",
                "\(home)/homebrew/bin/pass-cli"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    /// Runs the CLI off the main thread. Returns stdout, or nil and the error text.
    private func run(_ args: [String], _ done: @escaping (Data?, String?) -> Void) {
        guard let binary = PassStore.binary else {
            done(nil, "pass-cli not found")
            return
        }
        guard let env = environment() else {
            done(nil, "Proton Pass: no access to the session key in the Keychain")
            return
        }
        queue.async { [weak self] in
            // Checked before every start: the file could have been replaced since the last one.
            guard PassStore.signedByProton(binary) else {
                DispatchQueue.main.async { done(nil, "Proton Pass: pass-cli is not signed by Proton; not started") }
                return
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: binary)
            p.arguments = args
            p.environment = env
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            do { try p.run() } catch {
                DispatchQueue.main.async { done(nil, error.localizedDescription) }
                return
            }
            // Read before waiting, or a large output blocks the child on a full pipe.
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let errData = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            DispatchQueue.main.async {
                if p.terminationStatus == 0 {
                    self?.touch()
                    done(data, nil)
                } else {
                    let text = (String(data: errData, encoding: .utf8) ?? "").lowercased()
                    let expired = text.contains("session") || text.contains("authenticat") || text.contains("log in")
                        || text.contains("login")
                    let why = self?.reason(errData) ?? ""
                    // A session the server no longer knows is no session: without the stamp the
                    // timed sign-out does not run `logout` on it, which would delete the folder
                    // a sign-in started next is about to write to.
                    if expired { self?.forget() }
                    done(nil, expired ? PassStore.notSignedIn : "Proton Pass: pass-cli failed" + (why.isEmpty ? "" : ": " + why))
                }
            }
        }
    }

    /// Loads the titles of all login items if they are missing or older than 15 minutes.
    /// `done` gets an error text or nil. Listing takes seconds, so it runs once for all callers.
    func refresh(force: Bool = false, _ done: @escaping (String?) -> Void) {
        if !force, let t = loadedAt, Date().timeIntervalSince(t) < 900 {
            done(nil)
            return
        }
        waiting.append(done)
        if loading { return }
        loading = true
        func finish(_ error: String?) {
            loading = false
            let callbacks = waiting
            waiting = []
            for c in callbacks { c(error) }
        }
        run(["vault", "list", "--output", "json"]) { [weak self] data, error in
            guard let self else { return }
            guard let data, let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let vaults = root["vaults"] as? [[String: Any]] else {
                finish(error ?? "Proton Pass: unexpected vault list")
                return
            }
            let shares = vaults.compactMap { $0["share_id"] as? String }
            var found: [Entry] = []
            var failure: String?
            var left = shares.count
            if left == 0 { finish("Proton Pass: no vaults"); return }
            for share in shares {
                self.run(["item", "list", "--share-id", share, "--filter-type", "login", "--filter-state", "active",
                          "--output", "json"]) { data, error in
                    if let data, let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                       let items = root["items"] as? [[String: Any]] {
                        for i in items {
                            if let id = i["id"] as? String, let title = i["title"] as? String {
                                found.append(Entry(shareId: i["share_id"] as? String ?? share, itemId: id, title: title))
                            }
                        }
                    } else {
                        failure = error ?? "Proton Pass: unexpected item list"
                    }
                    left -= 1
                    if left == 0 {
                        if failure == nil || !found.isEmpty {
                            self.entries = found.sorted {
                                $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                            }
                            self.loadedAt = Date()
                            self.meta = [:]
                        }
                        finish(found.isEmpty ? failure : nil)
                    }
                }
            }
        }
    }

    func login(_ e: Entry, _ done: @escaping (Login?, String?) -> Void) {
        run(["item", "view", "--share-id", e.shareId, "--item-id", e.itemId, "--output", "json"]) { [weak self] data, error in
            guard let data, let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let item = root["item"] as? [String: Any], let content = item["content"] as? [String: Any],
                  let inner = content["content"] as? [String: Any], let l = inner["Login"] as? [String: Any] else {
                done(nil, error ?? "Proton Pass: unexpected item")
                return
            }
            let username = l["username"] as? String ?? ""
            let email = l["email"] as? String ?? ""
            self?.meta[PassStore.key(e)] = Meta(user: username.isEmpty ? email : username, urls: l["urls"] as? [String] ?? [])
            done(Login(user: username.isEmpty ? email : username, password: l["password"] as? String ?? "",
                       urls: l["urls"] as? [String] ?? [], hasTotp: !((l["totp_uri"] as? String ?? "").isEmpty)), nil)
        }
    }

    /// Current one-time code of an item.
    func totp(_ e: Entry, _ done: @escaping (String?, String?) -> Void) {
        run(["item", "totp", "--share-id", e.shareId, "--item-id", e.itemId, "--output", "json"]) { data, error in
            guard let data, let text = String(data: data, encoding: .utf8) else {
                done(nil, error ?? "Proton Pass: no one-time code")
                return
            }
            // The JSON layout is not documented; the code is the only 6 to 8 digit string in it.
            let code = text.split(whereSeparator: { !$0.isNumber }).map(String.init).first { (6...8).contains($0.count) }
            done(code, code == nil ? "Proton Pass: no one-time code for this item" : nil)
        }
    }

    /// Host without port and "www.", lowercased.
    static func host(_ url: String) -> String {
        var h = (URL(string: url)?.host ?? url).lowercased()
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    /// The last two labels of a host. Only for ranking titles; never decides where a secret goes.
    static func site(_ host: String) -> String {
        let parts = host.split(separator: ".")
        return parts.count <= 2 ? host : parts.suffix(2).joined(separator: ".")
    }

    /// True if an item saved for `itemURL` belongs on a page of `pageHost` (as `host` returns it):
    /// the same host, or the page is a subdomain of the saved host. Without a list of public
    /// suffixes nothing looser is safe: "a.github.io" and "b.github.io" have different owners.
    static func covers(_ itemURL: String, pageHost: String) -> Bool {
        let saved = host(itemURL)
        if saved.isEmpty || pageHost.isEmpty { return false }
        if saved == pageHost { return true }
        // Subdomains only of a real name: not of a bare label ("com") and not of an IP address.
        let name = saved.contains(".") && saved.contains(where: { $0.isLetter }) && !saved.contains(":")
        return name && pageHost.hasSuffix("." + saved)
    }

    /// True if one of the item's URLs covers the page.
    static func matches(urls: [String], pageURL: String) -> Bool {
        let page = host(pageURL)
        return urls.contains { covers($0, pageHost: page) }
    }

    /// Requirement the CLI binary must meet: signed with a certificate Apple issued to Proton AG.
    private static let protonRequirement: SecRequirement? = {
        var r: SecRequirement?
        SecRequirementCreateWithString(
            "anchor apple generic and certificate leaf[subject.OU] = \"2SB5Z68H26\"" as CFString, [], &r)
        return r
    }()

    /// True if the file at `path` carries a valid signature by Proton. The session key and the
    /// access token go to this program, and it sits in a folder the user can write to.
    static func signedByProton(_ path: String) -> Bool {
        var code: SecStaticCode?
        guard let requirement = protonRequirement,
              SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
              let code else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), requirement) == errSecSuccess
    }

    /// Entries whose title names the page's host, best first. The list has no URLs, so the title is all there is.
    func candidates(for pageURL: String) -> [Entry] {
        let h = PassStore.host(pageURL)
        let labels = h.split(separator: ".").map(String.init)
        // "team.atlassian.net" -> atlassian (site name) first, then the other labels.
        let name = labels.count >= 2 ? labels[labels.count - 2] : h
        let others = labels.dropLast().filter { $0 != name && $0.count > 3 }
        var scored: [(Int, Entry)] = []
        for e in entries {
            let t = e.title.lowercased()
            var score = 0
            if t.contains(h) { score = 4 } else if t.contains(PassStore.site(h)) { score = 3 }
            else if name.count > 2, t.contains(name) { score = 2 }
            else if others.contains(where: { t.contains($0) }) { score = 1 }
            if score > 0 { scored.append((score, e)) }
        }
        return scored.sorted { $0.0 > $1.0 }.map { $0.1 }
    }
}
