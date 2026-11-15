import AppKit

/// Colours of the window chrome. Loaded from a Ghostty theme file, so any Ghostty theme name works.
struct Theme {
    var background: NSColor
    var sidebar: NSColor
    var foreground: NSColor
    var dim: NSColor
    var accent: NSColor
    var insert: NSColor
    /// Fill of the HINT badge in the status line.
    var hint: NSColor
    var selection: NSColor
    var isDark: Bool
    /// Background, foreground and the six palette colours; shown as a preview in the settings.
    var swatch: [NSColor] = []

    /// Gruvbox Material Dark, used when the theme file cannot be found.
    static let fallback = Theme(values: [
        "background": "#282828", "foreground": "#d4be98", "selection-background": "#45403d",
        "2": "#a9b665", "4": "#7daea3", "8": "#928374"
    ])

    /// Theme directories, first match wins: Lean's own, the user's Ghostty themes, Ghostty's bundled themes.
    static let directories: [URL] = [
        Config.dir.appendingPathComponent("themes"),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/ghostty/themes"),
        URL(fileURLWithPath: "/Applications/Ghostty.app/Contents/Resources/ghostty/themes")
    ]

    /// - Parameter values: Ghostty keys (`background`, `foreground`, `selection-background`) and palette
    ///   indexes ("0".."15") mapped to "#RRGGBB".
    init(values: [String: String]) {
        func color(_ key: String) -> NSColor? { values[key].flatMap { NSColor(hex: $0) } }
        let bg = color("background") ?? NSColor(hex: "#282828")!
        let fg = color("foreground") ?? NSColor(hex: "#d4be98")!
        background = bg
        foreground = fg
        isDark = Theme.luminance(bg) < 0.5
        sidebar = Theme.blend(bg, isDark ? .black : .white, isDark ? 0.18 : 0.35)
        dim = color("8") ?? Theme.blend(fg, bg, 0.5)
        accent = color("4") ?? fg
        insert = color("2") ?? fg
        hint = color("3") ?? accent
        selection = color("selection-background") ?? Theme.blend(bg, fg, 0.2)
        // Some themes use the foreground as selection colour, which would hide the text.
        if abs(Theme.luminance(selection) - Theme.luminance(fg)) < 0.15 { selection = Theme.blend(bg, fg, 0.2) }
        swatch = [bg, fg] + (1...6).compactMap { color(String($0)) }
    }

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
        let home = FileManager.default.homeDirectoryForCurrentUser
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

    static var systemIsDark: Bool { UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" }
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
    static func resolve(_ spec: String) -> String {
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
    static func load(_ spec: String) -> (Theme, String?) {
        let name = resolve(spec)
        for dir in directories {
            let file = dir.appendingPathComponent(name)
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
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
            return (Theme(values: values), nil)
        }
        return (fallback, "theme \"\(name)\" not found, using Gruvbox Material Dark")
    }

    private static func rgb(_ c: NSColor) -> (CGFloat, CGFloat, CGFloat) {
        let s = c.usingColorSpace(.sRGB) ?? c
        return (s.redComponent, s.greenComponent, s.blueComponent)
    }

    static func luminance(_ c: NSColor) -> CGFloat {
        let (r, g, b) = rgb(c)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// Mixes `amount` of `b` into `a`.
    static func blend(_ a: NSColor, _ b: NSColor, _ amount: CGFloat) -> NSColor {
        let (r1, g1, b1) = rgb(a)
        let (r2, g2, b2) = rgb(b)
        return NSColor(srgbRed: r1 + (r2 - r1) * amount, green: g1 + (g2 - g1) * amount,
                       blue: b1 + (b2 - b1) * amount, alpha: 1)
    }
}

/// Table row that draws its selection in the theme colour.
final class ThemedRow: NSTableRowView {
    var color: NSColor = .selectedContentBackgroundColor

    override func drawSelection(in dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 5, yRadius: 5).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

extension NSColor {
    /// "#rrggbb"
    var hex: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "#%02x%02x%02x", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)),
                      Int(round(c.blueComponent * 255)))
    }

    /// Parses "#RRGGBB".
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255,
                  alpha: 1)
    }
}
