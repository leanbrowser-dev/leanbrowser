import AppKit

/// The row of workspace chips above the sidebar's tab groups. The chip of the workspace on screen
/// is filled; a click switches, a tab dragged onto a chip moves there.
final class WorkspaceStrip: NSView {
    var names: [String] = [] { didSet { needsDisplay = true } }
    var active = 0 { didSet { needsDisplay = true } }
    /// One colour per name; a chip without one uses `fill` and `dim`.
    var colors: [NSColor] = [] { didSet { needsDisplay = true } }
    var font = NSFont.systemFont(ofSize: 11, weight: .semibold)
    var fill = NSColor.controlAccentColor
    var onFill = NSColor.white
    var dim = NSColor.secondaryLabelColor
    /// Painted behind the chips; nil leaves the window's backdrop visible.
    var background: NSColor?
    var onPick: ((Int) -> Void)?
    /// Context menu for a chip, or for the empty part of the strip (nil).
    var onMenu: ((Int?) -> NSMenu?)?
    var canDrop: (() -> Bool)?
    var onDrop: ((Int) -> Void)?
    private var dropIndex: Int? { didSet { if dropIndex != oldValue { needsDisplay = true } } }

    static let height: CGFloat = 30

    init(dragType: NSPasteboard.PasteboardType) {
        super.init(frame: .zero)
        registerForDraggedTypes([dragType])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// One rectangle per name; all of them shrink alike when the strip is too narrow.
    private func chips() -> [NSRect] {
        let widths = names.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) + 16 }
        let gap: CGFloat = 4, inset: CGFloat = 6
        let room = max(0, bounds.width - inset * 2 - gap * CGFloat(max(0, names.count - 1)))
        let total = widths.reduce(0, +)
        let scale = total > room && total > 0 ? room / total : 1
        var x = inset
        return widths.map { w in
            let r = NSRect(x: x, y: (bounds.height - 20) / 2, width: floor(w * scale), height: 20)
            x += r.width + gap
            return r
        }
    }

    private func index(at point: NSPoint) -> Int? { chips().firstIndex { $0.contains(point) } }

    override func draw(_ dirtyRect: NSRect) {
        if let background {
            background.setFill()
            bounds.fill()
        }
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        para.alignment = .center
        for (i, rect) in chips().enumerated() {
            let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
            let own = i < colors.count ? colors[i] : nil
            if i == active {
                (own ?? fill).setFill()
                path.fill()
            } else if i == dropIndex {
                (own ?? fill).setStroke()
                path.lineWidth = 1.5
                path.stroke()
            }
            let text = NSAttributedString(string: names[i], attributes: [
                .font: font, .foregroundColor: i == active ? onFill : (own ?? dim), .paragraphStyle: para])
            let height = ceil(text.size().height)
            text.draw(with: NSRect(x: rect.minX + 4, y: rect.midY - height / 2, width: max(0, rect.width - 8), height: height),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let i = index(at: convert(event.locationInWindow, from: nil)) { onPick?(i) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onMenu?(index(at: convert(event.locationInWindow, from: nil)))
    }

    // MARK: a tab dragged from the sidebar

    private func target(_ sender: NSDraggingInfo) -> Int? {
        guard canDrop?() == true, let i = index(at: convert(sender.draggingLocation, from: nil)), i != active else { return nil }
        return i
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropIndex = target(sender)
        return dropIndex == nil ? [] : .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { dropIndex = nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let i = target(sender)
        dropIndex = nil
        guard let i else { return false }
        onDrop?(i)
        return true
    }
}
