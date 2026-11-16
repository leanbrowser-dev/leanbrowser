import Foundation

/// Marks default keys, `:` commands and menu entries as new for the first few launches after they
/// appear. Lean remembers what it has shown in `seen.json`; anything not in there, or now standing
/// for something else, counts as new. The first launch only records, so a fresh install marks
/// nothing. Keys and commands the user set in config.json are never marked.
enum Novelty {
    /// Launches a new item stays marked.
    static let launches = 5
    static var file: URL { Config.dir.appendingPathComponent("seen.json") }

    private struct State: Codable {
        /// Item id ("key:gl", "command:ext", "menu:menuExtensionPopup") to what it stands for.
        var seen: [String: String] = [:]
        /// New item id to the launches it has been marked for.
        var fresh: [String: Int] = [:]
    }

    /// Ids of the default keys and commands, with the action each one runs. `keys` and `commands`
    /// are the user's merged over the defaults; entries the user changed are left out.
    static func items(keys: [String: String], commands: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (seq, action) in Config.defaultKeys where keys[seq] == action { out["key:" + seq] = action }
        for (name, spec) in Config.defaultCommands where commands[name] == spec { out["command:" + name] = spec }
        return out
    }

    /// Counts this launch: records `current` and returns the ids that are marked new now. Call once
    /// per launch, off the start-up path.
    static func launch(_ current: [String: String]) -> Set<String> {
        let data = try? Data(contentsOf: file)
        var state = data.flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
        let first = data == nil
        for (id, value) in current where state.seen[id] != value {
            if !first { state.fresh[id] = 0 }
            state.seen[id] = value
        }
        var marked: Set<String> = []
        for (id, count) in state.fresh {
            if current[id] == nil || count >= launches { state.fresh[id] = nil; continue }
            state.fresh[id] = count + 1
            marked.insert(id)
        }
        if let out = try? JSONEncoder().encode(state) {
            try? out.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        return marked
    }

    /// "new: gl (extensionPopup), :ext" for the status line, or nil if nothing is new.
    static func summary(_ marked: Set<String>, items: [String: String]) -> String? {
        let keys = marked.filter { $0.hasPrefix("key:") }.sorted().map { id -> String in
            let seq = String(id.dropFirst(4))
            return seq + " (" + (items[id] ?? "") + ")"
        }
        let commands = marked.filter { $0.hasPrefix("command:") }.sorted().map { ":" + $0.dropFirst(8) }
        let menus = marked.filter { $0.hasPrefix("menu:") }.count
        var parts = keys + commands
        if menus > 0 { parts.append(menus == 1 ? "1 menu entry" : "\(menus) menu entries") }
        return parts.isEmpty ? nil : "new: " + parts.joined(separator: ", ")
    }
}
