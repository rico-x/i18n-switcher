import AppKit

/// Words that are never corrected automatically: typed as they are printed, in their own layout.
/// Manual and learned words share the list; the second column says which is which.
final class WordsWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private var window: NSWindow?
    private let table = NSTableView()
    private let field = NSTextField()
    private let buttons = NSSegmentedControl()
    private let learnBox = NSButton(checkboxWithTitle: "Запоминать слова при отмене автоисправления",
                                    target: nil, action: nil)
    private let forgetButton = NSButton(title: "Забыть изученные", target: nil, action: nil)
    private var words: [(word: String, learned: Bool)] = []
    var onLearnChanged: ((Bool) -> Void)?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: WordExceptions.changed, object: nil)
    }

    private var list = WordList()

    func prepare(scope: String = "") -> NSView {
        if scope != list.scope { field.stringValue = "" }
        list = WordList(scope: scope)
        if window == nil { build() }
        window?.title = scope.isEmpty ? "Слова для всех приложений" : "Слова — " + String(scope.dropFirst(scope.hasPrefix("app.") ? 4 : 6))
        learnBox.isHidden = !scope.isEmpty
        reload()
        return window!.contentView!
    }

    func show(scope: String = "") {
        _ = prepare(scope: scope)
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(field)
    }

    private func build() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 460),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "i18n-switcher — слова-исключения"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 360, height: 280)
        let content = window.contentView!

        let hint = NSTextField(wrappingLabelWithString:
            "Эти слова не исправляются автоматически. Пишите их так, как печатаете, например «git» или «ok». " +
            "Их можно исправить вручную. Изученные — слова, исправление которых вы отменили. " +
            "Список хранится открытым текстом в настройках на этом Mac.")
        hint.frame = NSRect(x: 20, y: 362, width: 380, height: 84)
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
        column.width = 240
        table.addTableColumn(column)
        let source = NSTableColumn(identifier: .init("source"))
        source.title = "Откуда"
        source.width = 110
        table.addTableColumn(source)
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

        forgetButton.target = self
        forgetButton.action = #selector(forgetLearned)
        forgetButton.toolTip = "Удалить все изученные слова. Добавленные вручную останутся"
        forgetButton.frame = NSRect(x: 196, y: 46, width: 210, height: 32)
        forgetButton.autoresizingMask = [.minXMargin, .maxYMargin]
        content.addSubview(forgetButton)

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
        let learned = list.learned
        words = (list.manual.map { ($0, false) } + learned.map { ($0, true) })
            .sorted { $0.word < $1.word }
        table.reloadData()
        forgetButton.title = learned.isEmpty ? "Забыть изученные" : "Забыть изученные (\(learned.count))"
        forgetButton.isEnabled = !learned.isEmpty
        learnBox.state = Settings.learnFromUndo ? .on : .off
    }

    func numberOfRows(in tableView: NSTableView) -> Int { words.count }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard row < words.count else { return nil }
        if tableColumn?.identifier.rawValue == "source" { return words[row].learned ? "изучено" : "вручную" }
        return words[row].word
    }

    @objc private func add() {
        let word = field.stringValue
        guard !word.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        list.add(word)
        field.stringValue = ""
        let added = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let row = words.firstIndex(where: { $0.word == added }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }

    @objc private func removeSelected() {
        let selected = table.selectedRowIndexes.compactMap { $0 < words.count ? words[$0].word : nil }
        guard !selected.isEmpty else { return }
        list.remove(selected)
    }

    @objc private func forgetLearned() {
        let alert = NSAlert()
        alert.messageText = "Забыть изученные слова?"
        alert.informativeText = "Слова, добавленные вручную, останутся."
        alert.addButton(withTitle: "Забыть")
        alert.addButton(withTitle: "Отмена")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        list.forgetLearned()
    }

    @objc private func toggleLearn() {
        Settings.learnFromUndo = learnBox.state == .on
        onLearnChanged?(Settings.learnFromUndo)
    }
}
