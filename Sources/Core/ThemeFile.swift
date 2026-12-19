import Foundation

/// A colour as red, green and blue from 0 to 1, without any toolkit. Each app turns it into its own
/// colour type (NSColor on the Mac, CSS on Linux).
struct RGB: Equatable {
    var r: Double
    var g: Double
    var b: Double

    /// Parses "#RRGGBB".
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        r = Double((v >> 16) & 0xFF) / 255
        g = Double((v >> 8) & 0xFF) / 255
        b = Double(v & 0xFF) / 255
    }

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// "#rrggbb"
    var hex: String {
        String(format: "#%02x%02x%02x", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }

    /// Mixes `amount` of `other` into this colour.
    func blend(_ other: RGB, _ amount: Double) -> RGB {
        RGB(r: r + (other.r - r) * amount, g: g + (other.g - g) * amount, b: b + (other.b - b) * amount)
    }

    static let black = RGB(r: 0, g: 0, b: 0)
    static let white = RGB(r: 1, g: 1, b: 1)
}

/// Colours of the window chrome, derived from a Ghostty theme file. The same theme gives the same
/// colours on every system.
struct ThemeColors {
    var background: RGB
    var sidebar: RGB
    var foreground: RGB
    var dim: RGB
    var accent: RGB
    var insert: RGB
    /// Fill of the HINT badge in the status line.
    var hint: RGB
    var selection: RGB
    /// Red (palette 1): what went wrong, as on the error page.
    var error: RGB
    var isDark: Bool
    /// Background, foreground and the six palette colours; shown as a preview in the settings.
    var swatch: [RGB]

    /// Gruvbox Material Dark, used when the theme file cannot be found.
    static let fallback = ThemeColors(values: [
        "background": "#282828", "foreground": "#d4be98", "selection-background": "#45403d",
        "1": "#ea6962", "2": "#a9b665", "4": "#7daea3", "8": "#928374"
    ])

    /// - Parameter values: Ghostty keys (`background`, `foreground`, `selection-background`) and palette
    ///   indexes ("0".."15") mapped to "#RRGGBB".
    init(values: [String: String]) {
        func color(_ key: String) -> RGB? { values[key].flatMap { RGB(hex: $0) } }
        let bg = color("background") ?? RGB(hex: "#282828")!
        let fg = color("foreground") ?? RGB(hex: "#d4be98")!
        background = bg
        foreground = fg
        isDark = bg.luminance < 0.5
        sidebar = bg.blend(isDark ? .black : .white, isDark ? 0.18 : 0.35)
        dim = color("8") ?? fg.blend(bg, 0.5)
        accent = color("4") ?? fg
        insert = color("2") ?? fg
        hint = color("3") ?? accent
        error = color("1") ?? RGB(hex: "#cc241d")!
        var sel = color("selection-background") ?? bg.blend(fg, 0.2)
        // Some themes use the foreground as selection colour, which would hide the text.
        if abs(sel.luminance - fg.luminance) < 0.15 { sel = bg.blend(fg, 0.2) }
        selection = sel
        swatch = [bg, fg] + (1...6).compactMap { color(String($0)) }
    }
}

/// Finding and reading theme files: Lean's own folder, the user's Ghostty themes, Ghostty's bundled
/// themes, and on Omarchy the current Omarchy theme.
enum ThemeFile {
    private static let home = FileManager.default.homeDirectoryForCurrentUser

    /// Theme directories, first match wins.
    static let directories: [URL] = {
        var dirs = [Config.dir.appendingPathComponent("themes"), home.appendingPathComponent(".config/ghostty/themes")]
        #if os(macOS)
        dirs.append(URL(fileURLWithPath: "/Applications/Ghostty.app/Contents/Resources/ghostty/themes"))
        #else
        dirs += ["/usr/share/ghostty/themes", "/usr/local/share/ghostty/themes"].map { URL(fileURLWithPath: $0) }
        dirs.append(home.appendingPathComponent(".local/share/ghostty/themes"))
        #endif
        return dirs
    }()

    /// Omarchy keeps the current theme's terminal colours here; `theme: "omarchy"` follows them.
    static let omarchy = home.appendingPathComponent(".config/omarchy/current/theme/ghostty.conf")

    /// Names of all theme files, sorted, without duplicates.
    static func names() -> [String] {
        var seen = Set<String>()
        for dir in directories {
            for n in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where !n.hasPrefix(".") {
                seen.insert(n)
            }
        }
        return seen.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Value of a key in the user's Ghostty config, e.g. `theme` or `font-family`.
    static func ghostty(_ key: String) -> String? {
        for path in [".config/ghostty/config", "Library/Application Support/com.mitchellh.ghostty/config"] {
            guard let text = try? String(contentsOf: home.appendingPathComponent(path), encoding: .utf8) else { continue }
            var found: String?
            for line in text.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, parts[0] == key {
                    found = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                }
            }
            if let found { return found }
        }
        return nil
    }

    private static var randomPick: String?

    /// Splits `light:A,dark:B` into its two names; nil for a plain name.
    static func pair(_ spec: String) -> (light: String, dark: String)? {
        guard spec.contains("light:") || spec.contains("dark:") else { return nil }
        var light: String?, dark: String?
        for part in spec.split(separator: ",") {
            let p = part.trimmingCharacters(in: .whitespaces)
            if p.hasPrefix("light:") { light = String(p.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
            if p.hasPrefix("dark:") { dark = String(p.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
        }
        guard let one = light ?? dark else { return nil }
        return (light ?? one, dark ?? one)
    }

    /// Theme name for a `theme` setting: resolves `ghostty`, `random` and `light:A,dark:B`.
    /// `systemIsDark` is the system's appearance, which each platform reads its own way.
    static func resolve(_ spec: String, systemIsDark: Bool) -> String {
        var s = spec.trimmingCharacters(in: .whitespaces)
        if s.lowercased() == "ghostty" { s = ghostty("theme") ?? "Gruvbox Material Dark" }
        if s.lowercased() == "random" {
            if randomPick == nil { randomPick = names().randomElement() }
            return randomPick ?? "Gruvbox Material Dark"
        }
        if let p = pair(s) { return systemIsDark ? p.dark : p.light }
        return s
    }

    /// Loads a theme by name. Returns the fallback and an error text if no file is found.
    static func load(_ spec: String, systemIsDark: Bool) -> (ThemeColors, String?) {
        if spec.trimmingCharacters(in: .whitespaces).lowercased() == "omarchy" {
            if let values = read(omarchy) { return (ThemeColors(values: values), nil) }
            return (.fallback, "no Omarchy theme found, using Gruvbox Material Dark")
        }
        let name = resolve(spec, systemIsDark: systemIsDark)
        for dir in directories {
            if let values = read(dir.appendingPathComponent(name)) { return (ThemeColors(values: values), nil) }
        }
        return (.fallback, "theme \"\(name)\" not found, using Gruvbox Material Dark")
    }

    /// The colour keys of a Ghostty theme or config file, nil if it cannot be read.
    private static func read(_ file: URL) -> [String: String]? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[0].hasPrefix("#") else { continue }
            if parts[0] == "palette" {
                let p = parts[1].split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if p.count == 2 { values[p[0]] = p[1] }
            } else {
                values[parts[0]] = parts[1]
            }
        }
        return values
    }
}
