import AppKit

/// Words that are never corrected automatically: typed as they are printed, in their own layout.
final class WordsWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private var window: NSWindow?
    private let table = NSTableView()
    private let field = NSTextField()
    private let buttons = NSSegmentedControl()
    private let learnBox = NSButton(checkboxWithTitle: "Запоминать слово, если его исправление отменено ⇧⇧ или ⌥",
                                    target: nil, action: nil)
    private var words: [String] = []
    var onLearnChanged: ((Bool) -> Void)?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: WordExceptions.changed, object: nil)
    }

    func show() {
        if window == nil { build() }
        reload()
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(field)
    }

    private func build() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 420),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "i18n-switcher — слова-исключения"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 360, height: 280)
        let content = window.contentView!

        let hint = NSTextField(wrappingLabelWithString:
            "Эти слова не исправляются автоматически. Пишите их так, как печатаете, например «git» или «ok». " +
            "⇧⇧ и ⌥ для них работают.")
        hint.frame = NSRect(x: 20, y: 358, width: 380, height: 48)
        hint.autoresizingMask = [.width, .minYMargin]
        hint.textColor = .secondaryLabelColor
        content.addSubview(hint)

        field.placeholderString = "Слово"
        field.frame = NSRect(x: 20, y: 324, width: 290, height: 24)
        field.autoresizingMask = [.width, .minYMargin]
        field.target = self
        field.action = #selector(add)
        content.addSubview(field)
        let addButton = NSButton(title: "Добавить", target: self, action: #selector(add))
        addButton.frame = NSRect(x: 314, y: 320, width: 92, height: 32)
        addButton.autoresizingMask = [.minXMargin, .minYMargin]
        content.addSubview(addButton)

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 84, width: 380, height: 228))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let column = NSTableColumn(identifier: .init("word"))
        column.title = "Слово"
        column.width = 360
        table.addTableColumn(column)
        table.headerView = nil
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        content.addSubview(scroll)

        buttons.segmentCount = 1
        buttons.setImage(NSImage(named: NSImage.removeTemplateName), forSegment: 0)
        buttons.setToolTip("Удалить выбранные", forSegment: 0)
        buttons.trackingMode = .momentary
        buttons.target = self
        buttons.action = #selector(removeSelected)
        buttons.frame = NSRect(x: 20, y: 52, width: 32, height: 24)
        buttons.autoresizingMask = [.maxXMargin, .maxYMargin]
        content.addSubview(buttons)

        learnBox.target = self
        learnBox.action = #selector(toggleLearn)
        learnBox.frame = NSRect(x: 20, y: 20, width: 380, height: 20)
        learnBox.autoresizingMask = [.width, .maxYMargin]
        content.addSubview(learnBox)

        window.center()
        self.window = window
    }

    @objc private func reload() {
        guard window != nil else { return }
        words = WordExceptions.words
        table.reloadData()
        learnBox.state = Settings.learnFromUndo ? .on : .off
    }

    func numberOfRows(in tableView: NSTableView) -> Int { words.count }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        row < words.count ? words[row] : nil
    }

    @objc private func add() {
        let word = field.stringValue
        guard !word.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        WordExceptions.add(word)
        field.stringValue = ""
        if let row = words.firstIndex(of: word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }

    @objc private func removeSelected() {
        let selected = table.selectedRowIndexes.compactMap { $0 < words.count ? words[$0] : nil }
        guard !selected.isEmpty else { return }
        WordExceptions.remove(selected)
    }

    @objc private func toggleLearn() {
        Settings.learnFromUndo = learnBox.state == .on
        onLearnChanged?(Settings.learnFromUndo)
    }
}
