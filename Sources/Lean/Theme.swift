import AppKit

/// Colours of the window chrome as AppKit colours. Finding the theme and deriving the colours is
/// shared with the Linux app: ThemeFile and ThemeColors in Sources/Core.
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
    /// The colours as they were derived, for pages Lean draws itself (the error page).
    var colors: ThemeColors

    /// Gruvbox Material Dark, used when the theme file cannot be found.
    static let fallback = Theme(ThemeColors.fallback)

    init(_ c: ThemeColors) {
        func ns(_ v: RGB) -> NSColor { NSColor(srgbRed: v.r, green: v.g, blue: v.b, alpha: 1) }
        background = ns(c.background)
        sidebar = ns(c.sidebar)
        foreground = ns(c.foreground)
        dim = ns(c.dim)
        accent = ns(c.accent)
        insert = ns(c.insert)
        hint = ns(c.hint)
        selection = ns(c.selection)
        isDark = c.isDark
        swatch = c.swatch.map(ns)
        colors = c
    }

    static var directories: [URL] { ThemeFile.directories }
    static func names() -> [String] { ThemeFile.names() }
    static func ghostty(_ key: String) -> String? { ThemeFile.ghostty(key) }
    static func pair(_ spec: String) -> (light: String, dark: String)? { ThemeFile.pair(spec) }
    static var systemIsDark: Bool { UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" }
    static func resolve(_ spec: String) -> String { ThemeFile.resolve(spec, systemIsDark: systemIsDark) }

    /// Loads a theme by name. Returns the fallback and an error text if no file is found.
    static func load(_ spec: String) -> (Theme, String?) {
        let (colors, error) = ThemeFile.load(spec, systemIsDark: systemIsDark)
        return (Theme(colors), error)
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
    /// Title colour of a suspended tab (sidebar and overview): the text colour, a step towards
    /// the background. Shown in italics as well.
    static func suspended(_ foreground: NSColor, on background: NSColor) -> NSColor {
        blend(foreground, background, 0.3)
    }

    /// The italic of `font`, or `font` itself when the family has none.
    static func italic(_ font: NSFont) -> NSFont {
        NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
    }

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
