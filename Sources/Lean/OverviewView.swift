import AppKit

/// The overview (`go`): every tab of the workspace on screen as cards in columns, over the whole
/// page area. Which card goes into which column, what it says and where the selection moves is
/// decided by `Overview` (Sources/Core); this view draws it and keeps the selection. Browser hands
/// in the tabs and routes the keys here, so the view never takes a key by itself.
final class OverviewView: NSView, NSTextFieldDelegate {
    /// The tabs as last handed in, in sidebar order.
    private var items: [Overview.Item] = []
    private(set) var by: Overview.By = .groups
    private var filter = ""
    /// The selected tab, by `Tab.id`; nil while no card is shown.
    private(set) var selection: Int?
    /// A card was double-clicked: show that tab.
    var onOpen: ((Int) -> Void)?
    /// The marks of an address (LOCAL, TEST, PROD) as the sidebar draws them, for the cards.
    var marks: ((String, NSFont) -> NSAttributedString?)? {
        get { board.marks }
        set { board.marks = newValue }
    }

    private let heading = NSTextField(labelWithString: "")
    private let meta = NSTextField(labelWithString: "")
    private let field = NSTextField()
    private let fieldBox = NSView()
    private let modeLabel = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "h j k l move · ⏎ open · x close · X close column · Tab group/status · / filter · Esc back")
    private let rule = NSView()
    private let scroll = NSScrollView()
    private let board = OverviewBoard()
    private var accent = NSColor.controlAccentColor
    private var border = NSColor.separatorColor

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.placeholderString = "/ filter: title, key, group, status, host"
        field.delegate = self
        fieldBox.wantsLayer = true
        fieldBox.layer?.cornerRadius = 6
        fieldBox.layer?.borderWidth = 1
        field.translatesAutoresizingMaskIntoConstraints = false
        fieldBox.addSubview(field)
        hint.lineBreakMode = .byTruncatingTail
        // The hint goes first when the bar gets narrow; the title and the field stay.
        hint.setContentCompressionResistancePriority(.defaultLow - 10, for: .horizontal)
        meta.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        meta.lineBreakMode = .byTruncatingTail
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.defaultLow + 10, for: .horizontal)
        rule.wantsLayer = true

        scroll.documentView = board
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        // Since the macOS 14 SDK a view may draw outside its bounds, and the board fills all it is asked to.
        board.clipsToBounds = true
        board.onClick = { [weak self] id, count in
            guard let self else { return }
            self.window?.makeFirstResponder(self.board)
            self.select(id)
            if count > 1 { self.onOpen?(id) }
        }

        let bar = NSStackView(views: [heading, meta, fieldBox, modeLabel, hint])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 12
        bar.setCustomSpacing(8, after: heading)
        for v in [bar, rule, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        let wide = fieldBox.widthAnchor.constraint(equalToConstant: 300)
        wide.priority = .defaultLow + 20
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            bar.heightAnchor.constraint(equalToConstant: 28),
            fieldBox.heightAnchor.constraint(equalToConstant: 26),
            wide,
            fieldBox.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
            fieldBox.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            field.leadingAnchor.constraint(equalTo: fieldBox.leadingAnchor, constant: 8),
            field.trailingAnchor.constraint(equalTo: fieldBox.trailingAnchor, constant: -8),
            field.centerYAnchor.constraint(equalTo: fieldBox.centerYAnchor),
            rule.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 9),
            rule.leadingAnchor.constraint(equalTo: leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor),
            rule.heightAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: rule.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The page under the overview keeps its cursor rectangles; over the cards it is an arrow.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    /// Colours and fonts of the theme: `font` is the sidebar's, `header` its group headings.
    func apply(_ theme: Theme, font: NSFont, header: NSFont) {
        let raised = Theme.blend(theme.sidebar, theme.foreground, 0.07)
        layer?.backgroundColor = theme.background.cgColor
        rule.layer?.backgroundColor = raised.cgColor
        fieldBox.layer?.backgroundColor = theme.sidebar.cgColor
        accent = theme.accent
        border = Theme.blend(theme.sidebar, theme.foreground, 0.14)
        fieldBox.layer?.borderColor = (filterFocused ? accent : border).cgColor
        heading.font = NSFontManager.shared.convert(NSFont(descriptor: font.fontDescriptor, size: font.pointSize + 2) ?? font,
                                                    toHaveTrait: .boldFontMask)
        heading.textColor = theme.foreground
        let small = NSFont(descriptor: font.fontDescriptor, size: max(10.5, font.pointSize - 1.5)) ?? font
        for label in [meta, modeLabel] {
            label.font = small
            label.textColor = theme.dim
        }
        modeLabel.textColor = theme.foreground
        hint.font = NSFont(descriptor: font.fontDescriptor, size: max(10, font.pointSize - 2)) ?? font
        hint.textColor = theme.dim.withAlphaComponent(0.75)
        field.font = small
        field.textColor = theme.foreground
        field.placeholderAttributedString = NSAttributedString(string: field.placeholderString ?? "", attributes: [
            .foregroundColor: theme.dim.withAlphaComponent(0.7), .font: small])
        board.style = OverviewBoard.Style(theme: theme, font: font, header: header)
        if !isHidden { board.relayout(width: scroll.contentSize.width) }
    }

    /// The tabs of the workspace on screen, in sidebar order, and its name. The selection stays
    /// on its tab while that is still shown, else it goes to the current tab.
    func update(_ items: [Overview.Item], workspace: String) {
        let heading = "Overview · " + workspace
        // The sidebar is drawn again on every load and title change; the board only when it shows
        // something else.
        if items == self.items, heading == self.heading.stringValue { return }
        self.items = items
        self.heading.stringValue = heading
        rebuild()
    }

    /// Back to a fresh start for opening: the selection on the current tab, the board at the top.
    func reset() {
        selection = nil
        rebuild()
        board.scroll(.zero)
        reveal()
    }

    private func rebuild() {
        let columns = Overview.columns(items, by: by, filter: filter)
        if selection == nil || !columns.contains(where: { $0.cards.contains { $0.id == selection } }) {
            selection = Overview.move(from: nil, in: columns, dx: 0, dy: 0)
        }
        let issues = items.filter { $0.issue != nil }.count
        let groups = Set(items.map(\.group)).count
        var text = "\(items.count) tabs · \(issues) Jira issues · \(groups) groups"
        if !filter.trimmingCharacters(in: .whitespaces).isEmpty {
            text += " · \(columns.reduce(0) { $0 + $1.cards.count }) shown"
        }
        meta.stringValue = text
        modeLabel.stringValue = by.label
        board.columns = columns
        board.by = by
        board.selection = selection
        board.relayout(width: scroll.contentSize.width)
    }

    override func layout() {
        super.layout()
        // Closed, the board waits for `reset` on the next open instead of following every resize.
        if !isHidden { board.relayout(width: scroll.contentSize.width) }
    }

    // MARK: selection

    func select(_ id: Int?) {
        selection = id
        board.selection = id
        board.needsDisplay = true
        reveal()
    }

    func move(dx: Int, dy: Int) {
        select(Overview.move(from: selection, in: board.columns, lanes: board.lanes, dx: dx, dy: dy))
    }

    /// The column of the selected card.
    var selectedColumn: Overview.Column? {
        selection.flatMap { Overview.column(of: $0, in: board.columns) }
    }

    /// Where the selection goes when its tab is closed: the card below it, else the one above,
    /// else none (the current tab, once the board is built again).
    func neighbour(of id: Int) -> Int? {
        guard let ids = Overview.column(of: id, in: board.columns)?.cards.map(\.id), let i = ids.firstIndex(of: id) else { return nil }
        return i + 1 < ids.count ? ids[i + 1] : i > 0 ? ids[i - 1] : nil
    }

    private func reveal() {
        layoutSubtreeIfNeeded()
        if let id = selection, let rect = board.rect(of: id) { board.scrollToVisible(rect.insetBy(dx: 0, dy: -14)) }
    }

    func toggleBy() {
        by = by.other
        rebuild()
        reveal()
    }

    // MARK: keys and the filter field

    /// Takes the keyboard away from the page behind, so no key Lean lets through lands there.
    func takeFocus() {
        if !filterFocused { window?.makeFirstResponder(board) }
    }

    var filterFocused: Bool {
        guard let editor = field.currentEditor() else { return false }
        return window?.firstResponder === editor
    }

    func focusFilter() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        fieldBox.layer?.borderColor = accent.cgColor
    }

    /// Return or Esc in the field: the filter stays, the keys move the selection again.
    func leaveFilter() {
        window?.makeFirstResponder(board)
        fieldBox.layer?.borderColor = border.cgColor
    }

    func controlTextDidChange(_ obj: Notification) {
        filter = field.stringValue
        rebuild()
        reveal()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        fieldBox.layer?.borderColor = border.cgColor
    }
}

/// The columns of the overview, drawn in one view: about 150 cards stay cheap that way. Flipped,
/// so the board grows downwards in its scroll view.
final class OverviewBoard: NSView {
    /// Colours and fonts, taken from the theme.
    struct Style {
        var background, panel, raised, line, foreground, dim, accent: NSColor
        var font, header, small, key, pip: NSFont

        init(theme: Theme, font: NSFont, header: NSFont) {
            background = theme.background
            panel = theme.sidebar
            line = Theme.blend(theme.sidebar, theme.foreground, 0.07)
            raised = Theme.blend(theme.sidebar, theme.foreground, 0.13)
            foreground = theme.foreground
            dim = theme.dim
            accent = theme.accent
            self.font = font
            self.header = header
            small = NSFont(descriptor: font.fontDescriptor, size: max(10, font.pointSize - 2)) ?? font
            key = NSFont.monospacedSystemFont(ofSize: max(10, font.pointSize - 2), weight: .regular)
            pip = NSFont.systemFont(ofSize: 10)
        }

        static let fallback = Style(theme: .fallback, font: .systemFont(ofSize: 12.5), header: .boldSystemFont(ofSize: 11))
    }

    var style = Style.fallback
    var columns: [Overview.Column] = []
    var by: Overview.By = .groups
    var selection: Int?
    var onClick: ((Int, Int) -> Void)?
    /// Draws a card's marks in front of its key; set by the browser.
    var marks: ((String, NSFont) -> NSAttributedString?)?

    /// Where each column and each card is, after `relayout`; the column indexes of each lane.
    private(set) var lanes: [[Int]] = []
    private var columnRects: [NSRect] = []
    /// Each card's marks, drawn once per layout rather than on every redraw.
    private var markText: [String: NSAttributedString] = [:]
    private var cardRects: [Int: NSRect] = [:]

    private static let columnWidth: CGFloat = 270, gap: CGFloat = 14, side: CGFloat = 16, top: CGFloat = 14, bottom: CGFloat = 24

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    // Keys are routed by Browser; one that gets here anyway is not passed on to the page.
    override func keyDown(with event: NSEvent) {}

    private static func lineHeight(_ f: NSFont) -> CGFloat { ceil(f.ascender - f.descender + f.leading) }
    private var headerHeight: CGFloat { 3 + 8 + max(16, Self.lineHeight(style.header)) + 8 }
    private var cardHeight: CGFloat { 6 + Self.lineHeight(style.font) + 2 + Self.lineHeight(style.small) + 6 }

    func rect(of id: Int) -> NSRect? { cardRects[id] }

    /// Puts the columns into as many lanes as fit `width`, each column into the lane that is
    /// shortest so far, and sizes the board to them.
    func relayout(width: CGFloat) {
        let room = max(Self.columnWidth, width - Self.side * 2)
        let n = Overview.laneCount(width: Double(room), columnWidth: Double(Self.columnWidth), gap: Double(Self.gap))
        // The lanes share the width that is left over, so the board has no empty strip at its right.
        let laneWidth = floor((room - Self.gap * CGFloat(n - 1)) / CGFloat(n))
        let heights = columns.map { headerHeight + CGFloat($0.cards.count) * cardHeight + 6 }
        lanes = Overview.lanes(count: columns.count, lanes: n) { Double(heights[$0]) }
        markText = [:]
        for card in columns.lazy.flatMap(\.cards) where markText[card.url] == nil {
            markText[card.url] = marks?(card.url, style.font) ?? NSAttributedString()
        }
        columnRects = Array(repeating: .zero, count: columns.count)
        cardRects = [:]
        var bottom = Self.top
        for (l, lane) in lanes.enumerated() {
            var y = Self.top
            let x = Self.side + CGFloat(l) * (laneWidth + Self.gap)
            for c in lane {
                columnRects[c] = NSRect(x: x, y: y, width: laneWidth, height: heights[c])
                for (i, card) in columns[c].cards.enumerated() {
                    cardRects[card.id] = NSRect(x: x + 6, y: y + headerHeight + CGFloat(i) * cardHeight, width: laneWidth - 12, height: cardHeight)
                }
                y += heights[c] + Self.gap
            }
            bottom = max(bottom, y)
        }
        let height = max(bottom - Self.gap + Self.bottom, superview?.bounds.height ?? 0)
        let size = NSSize(width: max(0, width), height: height)
        if frame.size != size { setFrameSize(size) }
        removeAllToolTips()
        for r in cardRects.values { addToolTip(r, owner: self, userData: nil) }
        needsDisplay = true
    }

    /// The full title of the card under the mouse.
    @objc func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?) -> String {
        guard let id = card(at: point) else { return "" }
        return columns.lazy.flatMap(\.cards).first { $0.id == id }?.full ?? ""
    }

    private func card(at point: NSPoint) -> Int? { cardRects.first { $0.value.contains(point) }?.key }

    override func mouseDown(with event: NSEvent) {
        if let id = card(at: convert(event.locationInWindow, from: nil)) { onClick?(id, event.clickCount) }
    }

    override func resetCursorRects() { addCursorRect(visibleRect, cursor: .arrow) }

    // MARK: drawing

    private static func color(_ hex: String, _ fallback: NSColor) -> NSColor { NSColor(hex: hex) ?? fallback }

    private static let truncating: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        return p
    }()

    /// Draws one line, cut off with an ellipsis at `width`.
    private static func line(_ s: NSAttributedString, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        guard width > 4 else { return }
        s.draw(with: NSRect(x: x, y: y, width: width, height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    override func draw(_ dirtyRect: NSRect) {
        style.background.setFill()
        dirtyRect.fill()
        if columns.isEmpty {
            let s = NSAttributedString(string: "No tab matches the filter", attributes: [.font: style.font, .foregroundColor: style.dim])
            let size = s.size()
            s.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: 60))
            return
        }
        for (c, rect) in columnRects.enumerated() where rect.intersects(dirtyRect) {
            drawColumn(columns[c], in: rect, dirty: dirtyRect)
        }
    }

    private func drawColumn(_ column: Overview.Column, in rect: NSRect, dirty: NSRect) {
        let s = style
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        s.panel.setFill()
        shape.fill()
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        Self.color(column.color, s.dim).setFill()
        NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: 3).fill()
        NSGraphicsContext.restoreGraphicsState()
        s.line.setStroke()
        shape.lineWidth = 1
        shape.stroke()

        // Header: name and count on the left, the summary pips at the right as far as they fit.
        let lineH = max(16, Self.lineHeight(s.header))
        let midY = rect.minY + 3 + 8 + lineH / 2
        var right = rect.maxX - 10
        let name = NSAttributedString(string: column.name, attributes: [.font: s.header, .foregroundColor: s.foreground, .paragraphStyle: Self.truncating])
        let count = NSAttributedString(string: "  \(column.cards.count)", attributes: [.font: s.small, .foregroundColor: s.dim])
        let nameRoom = ceil(name.size().width) + ceil(count.size().width) + 10
        if by == .groups {
            for pip in column.summary.reversed() {
                let text = NSAttributedString(string: "\(pip.count) \(pip.label)", attributes: [.font: s.pip, .foregroundColor: Self.color(pip.color, s.dim)])
                let size = text.size()
                let w = ceil(size.width) + 10
                guard right - w > rect.minX + 10 + nameRoom else { break }
                let box = NSRect(x: right - w, y: midY - 8, width: w, height: 16)
                s.line.setFill()
                NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
                text.draw(at: NSPoint(x: box.minX + 5, y: midY - size.height / 2))
                right = box.minX - 4
            }
        }
        let nameH = ceil(name.size().height)
        let nameWidth = min(ceil(name.size().width), max(0, right - rect.minX - 10 - ceil(count.size().width) - 4))
        Self.line(name, x: rect.minX + 10, y: midY - nameH / 2, width: nameWidth, height: nameH)
        let countH = ceil(count.size().height)
        count.draw(at: NSPoint(x: rect.minX + 10 + nameWidth, y: midY - countH / 2))

        for card in column.cards {
            guard let r = cardRects[card.id], r.intersects(dirty) else { continue }
            drawCard(card, in: r)
        }
    }

    private func drawCard(_ card: Overview.Card, in r: NSRect) {
        let s = style
        let box = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 1), xRadius: 5, yRadius: 5)
        if card.current {
            s.raised.setFill()
            box.fill()
        }
        if card.id == selection {
            s.accent.setStroke()
            box.lineWidth = 1.5
            box.stroke()
        }
        // A suspended tab is there but costs nothing: its title is italic and a step down from
        // the text colour, as in the sidebar; its dot is fainter.
        let fade: CGFloat = card.live ? 1 : 0.55
        let titleH = Self.lineHeight(s.font)
        let smallH = Self.lineHeight(s.small)
        let dot = NSRect(x: r.minX + 7, y: r.minY + 6 + (titleH - 7) / 2, width: 7, height: 7)
        Self.color(card.dot, s.dim).withAlphaComponent(fade).setFill()
        NSBezierPath(ovalIn: dot).fill()

        let x = dot.maxX + 8
        let width = r.maxX - 7 - x
        let title = NSMutableAttributedString()
        if let m = markText[card.url], m.length > 0 {
            title.append(m)
            title.append(NSAttributedString(string: " ", attributes: [.font: s.font]))
        }
        if let key = card.key {
            title.append(NSAttributedString(string: key + "  ", attributes: [.font: s.key, .foregroundColor: s.dim,
                                                                             .baselineOffset: (s.font.pointSize - s.key.pointSize) / 4]))
        }
        title.append(NSAttributedString(string: card.title, attributes: [
            .font: card.live ? s.font : Theme.italic(s.font),
            .foregroundColor: card.live ? s.foreground : Theme.suspended(s.foreground, on: s.panel)]))
        title.addAttribute(.paragraphStyle, value: Self.truncating, range: NSRange(location: 0, length: title.length))
        Self.line(title, x: x, y: r.minY + 6, width: width, height: titleH)
        let detail = NSAttributedString(string: card.detail, attributes: [.font: s.small, .foregroundColor: s.dim,
                                                                         .paragraphStyle: Self.truncating])
        Self.line(detail, x: x, y: r.minY + 6 + titleH + 2, width: width, height: smallH)
    }
}
