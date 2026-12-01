import AppKit

struct PaletteItem {
    enum Target {
        case tab(Tab)
        case url(String)
        case input
        /// Index into a list the caller keeps, e.g. password entries.
        case pick(Int)
        /// Name of a `:` command.
        case command(String)
    }
    var title: String
    var detail: String
    var color: NSColor?
    var target: Target
    /// Drawn tag shown in front of the title (TEST, PROD), and its name so typing it filters.
    var badge: NSAttributedString?
    var badgeName = ""
    /// Drawn tag at the right end of the row: the workspace a tab is in. Its name goes into
    /// `badgeName` too, so typing it filters.
    var tag: NSAttributedString?
    /// Sign in front of the row, drawn in `color`.
    var sign = "●"
    /// Listed after everything else, whatever its kind: results that arrive from a search elsewhere.
    var late = false
}

/// Overlay with a text field and a filtered list: open tabs, quick-launch entries, and "open what I typed".
final class Palette: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let field = NSTextField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    /// The full address (or detail) of the selected row, wrapped, under the list: the rows cut
    /// long addresses off at their end.
    private let footer = NSTextField(wrappingLabelWithString: "")
    private var items: [PaletteItem] = []
    private var source: [PaletteItem] = []
    private var inputFirst = true
    private var allowInput = true
    /// `:` prompt: rows are command names, filtered by the first typed word; the rest is the argument.
    private var commandMode = false
    private var theme = Theme.fallback

    /// Called with the chosen item and the typed text.
    var onPick: ((PaletteItem, String) -> Void)?
    var onClose: (() -> Void)?
    /// Called with the rows left after the user typed a filter; lets the caller fill in details for them.
    var onFilter: (([PaletteItem]) -> Void)?
    /// Called with the text whenever the user changes it; for searches that run elsewhere.
    var onType: ((String) -> Void)?
    /// `:` prompt: asked once a command word and a space are typed, with the word and what
    /// follows. Rows it returns are listed in place of the command names (nil: no suggestions).
    var onArgument: ((String, String) -> [PaletteItem]?)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        shadow = NSShadow()
        layer?.shadowOpacity = 0.4
        layer?.shadowRadius = 12

        field.font = NSFont.systemFont(ofSize: 16)
        // One line that scrolls sideways: a long address wrapped into a second line that was cut off.
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byClipping
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.isBordered = false
        field.focusRingType = .none
        field.drawsBackground = false
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 26
        table.dataSource = self
        table.delegate = self
        table.backgroundColor = .clear
        table.target = self
        table.action = #selector(clicked)
        table.refusesFirstResponder = true
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        footer.font = NSFont.systemFont(ofSize: 11)
        footer.maximumNumberOfLines = 3
        footer.lineBreakMode = .byCharWrapping
        footer.isSelectable = true
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.setContentCompressionResistancePriority(.required, for: .vertical)

        addSubview(field)
        addSubview(scroll)
        addSubview(footer)
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            footer.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var isOpen: Bool { !isHidden }

    func apply(_ t: Theme) {
        theme = t
        layer?.backgroundColor = t.sidebar.cgColor
        layer?.borderColor = t.selection.cgColor
        field.textColor = t.foreground
        footer.textColor = t.dim
        table.reloadData()
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateFooter() }

    /// Shows the selected row's detail in full; nothing when there is none.
    private func updateFooter() {
        let detail = selectedItem?.detail ?? ""
        footer.stringValue = detail
        footer.isHidden = detail.isEmpty
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let r = ThemedRow()
        r.color = theme.selection
        return r
    }

    /// - Parameters:
    ///   - source: tabs and quick-launch entries to filter
    ///   - text: initial text
    ///   - inputFirst: true puts "open what I typed" first (open mode); false puts it last (tab search)
    ///   - input: false leaves out the "open what I typed" row; the list is then pick-only
    ///   - command: true makes it the `:` prompt (see `commandMode`)
    func show(source: [PaletteItem], text: String, placeholder: String, inputFirst: Bool, input: Bool = true,
              command: Bool = false) {
        self.source = source
        self.inputFirst = inputFirst
        allowInput = input && !command
        commandMode = command
        field.stringValue = text
        field.placeholderString = placeholder
        isHidden = false
        refilter()
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    /// Puts the cursor behind the text instead of selecting it, so typing adds to it.
    func cursorToEnd() {
        let end = (field.stringValue as NSString).length
        field.currentEditor()?.selectedRange = NSRange(location: end, length: 0)
    }

    /// Whether the cursor is in the field. A page, a tab that opens or a click can take it away.
    var hasFocus: Bool {
        guard let editor = field.currentEditor() else { return false }
        return window?.firstResponder === editor
    }

    /// Gives the field the cursor back, behind what was typed so far.
    func takeFocus() {
        guard isOpen, !hasFocus else { return }
        window?.makeFirstResponder(field)
        cursorToEnd()
    }

    func close() {
        guard isOpen else { return }
        isHidden = true
        onClose?()
    }

    /// The highlighted row.
    var selectedItem: PaletteItem? {
        let row = table.selectedRow
        return row >= 0 && row < items.count ? items[row] : nil
    }

    func moveSelection(_ delta: Int) {
        guard !items.isEmpty else { return }
        // Past either end the selection goes round: up from the first row lands on the last.
        var row = table.selectedRow + delta
        if row < 0 { row = table.selectedRow <= 0 ? items.count - 1 : 0 }
        if row >= items.count { row = table.selectedRow >= items.count - 1 ? 0 : items.count - 1 }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    /// Swaps the list under an open palette, keeping the typed text and the selected row.
    func replaceSource(_ source: [PaletteItem]) {
        guard isOpen else { return }
        defer { updateFooter() }
        let row = table.selectedRow
        self.source = source
        refilter(notify: false)
        if row >= 0, row < items.count {
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }

    private func refilter(notify: Bool = true) {
        // The selection can stay on row 0 while the rows change, which reports no change.
        defer { updateFooter() }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        let tokens = text.lowercased().split(separator: " ").map(String.init)
        if commandMode {
            // Behind a command that suggests things (bookmarks, tabs): those, narrowed by what follows.
            let raw = field.stringValue
            if let space = raw.firstIndex(of: " "),
               let rows = onArgument?(raw[..<space].lowercased(), String(raw[raw.index(after: space)...])) {
                items = rows
                table.reloadData()
                if !items.isEmpty {
                    table.selectRowIndexes([0], byExtendingSelection: false)
                    table.scrollRowToVisible(0)
                }
                return
            }
            // Commands that start with the typed word; the exact one first, so Enter runs what was typed.
            let word = tokens.first ?? ""
            let hits = source.filter { $0.title.lowercased().hasPrefix(word) }
            items = hits.filter { $0.title == word } + hits.filter { $0.title != word }
            table.reloadData()
            if !items.isEmpty {
                table.selectRowIndexes([0], byExtendingSelection: false)
                table.scrollRowToVisible(0)
            }
            return
        }
        var out = source.filter { item in
            let hay = (item.title + " " + item.detail + " " + item.badgeName).lowercased()
            return tokens.allSatisfy { hay.contains($0) }
        }
        if !tokens.isEmpty {
            // While filtering, a site's own address (the quick-launch entry) comes before the open
            // tabs of that site. The unfiltered list keeps the tabs on top.
            func isSite(_ item: PaletteItem) -> Bool { if case .url = item.target { return true } else { return false } }
            out = out.filter { isSite($0) && !$0.late } + out.filter { !isSite($0) && !$0.late } + out.filter { $0.late }
        }
        if !text.isEmpty, allowInput {
            let input = PaletteItem(title: text, detail: "open or search", color: nil, target: .input)
            if inputFirst { out.insert(input, at: 0) } else { out.append(input) }
        }
        items = out
        table.reloadData()
        if !items.isEmpty {
            table.selectRowIndexes([0], byExtendingSelection: false)
            table.scrollRowToVisible(0)
        }
        if notify { onFilter?(items); onType?(text) }
    }

    private func pick() {
        let row = table.selectedRow
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        if commandMode, text.isEmpty, row <= 0 {
            // Enter on an empty prompt does nothing, as in Vim; a row moved to by hand still runs.
            close()
            return
        }
        if commandMode, items.isEmpty, !text.isEmpty {
            // Nothing matches: hand the typed word over, the caller reports it.
            let word = String(text.split(separator: " ")[0])
            close()
            onPick?(PaletteItem(title: word, detail: "", color: nil, target: .command(word)), text)
            return
        }
        guard row >= 0, row < items.count else { return }
        let item = items[row]
        close()
        onPick?(item, text)
    }

    @objc private func clicked() {
        if table.clickedRow >= 0 {
            table.selectRowIndexes([table.clickedRow], byExtendingSelection: false)
            pick()
        }
    }

    // MARK: text field

    func controlTextDidChange(_ obj: Notification) { refilter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)): pick(); return true
        case #selector(NSResponder.cancelOperation(_:)): close(); return true
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)): moveSelection(1); return true
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)): moveSelection(-1); return true
        case #selector(NSResponder.moveRight(_:)):
            // Right arrow at the end of the text takes over the highlighted row's address for editing.
            let range = textView.selectedRange()
            guard range.length == 0, range.location == (textView.string as NSString).length else { return false }
            return complete(textView)
        case #selector(NSText.yank(_:)): return complete(textView)   // Ctrl+Y, as in Vim's completion
        default: return false
        }
    }

    /// Puts the address of the highlighted row into the text field, cursor at the end.
    private func complete(_ textView: NSTextView) -> Bool {
        let row = table.selectedRow
        guard row >= 0, row < items.count else { return false }
        let url: String
        switch items[row].target {
        case .tab(let tab): url = tab.url
        case .url(let u): url = u
        case .command(let name): url = name + " "
        default: return false
        }
        field.stringValue = url
        textView.setSelectedRange(NSRange(location: (url as NSString).length, length: 0))
        refilter()
        return true
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        let s = NSMutableAttributedString()
        if let c = item.color {
            s.append(NSAttributedString(string: item.sign + " ", attributes: [.foregroundColor: c]))
        }
        if let badge = item.badge {
            s.append(badge)
            s.append(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 13)]))
        }
        s.append(NSAttributedString(string: item.title, attributes: [
            .foregroundColor: theme.foreground, .font: NSFont.systemFont(ofSize: 13)]))
        s.append(NSAttributedString(string: "   " + item.detail, attributes: [
            .foregroundColor: theme.dim, .font: NSFont.systemFont(ofSize: 11)]))
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        s.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: s.length))
        label.attributedStringValue = s
        label.maximumNumberOfLines = 1
        label.cell?.usesSingleLineMode = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.addSubview(label)
        var trailing = label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8)
        if let tag = item.tag {
            // The tag keeps its width at the right end; the text in front of it is what gets cut.
            let end = NSTextField(labelWithAttributedString: tag)
            end.translatesAutoresizingMaskIntoConstraints = false
            end.setContentCompressionResistancePriority(.required, for: .horizontal)
            end.setContentHuggingPriority(.required, for: .horizontal)
            cell.addSubview(end)
            NSLayoutConstraint.activate([
                end.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -10),
                end.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            trailing = label.trailingAnchor.constraint(lessThanOrEqualTo: end.leadingAnchor, constant: -10)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            trailing,
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
}
