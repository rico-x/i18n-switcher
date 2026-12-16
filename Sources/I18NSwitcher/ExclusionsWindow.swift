import AppKit
import UniformTypeIdentifiers

/// Editor of per-application rules: add from running apps or /Applications, change the mode,
/// remove, restore the built-in list.
final class ExclusionsWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private let table = NSTableView()
    private let buttons = NSSegmentedControl()
    private let gamesBox = NSButton(checkboxWithTitle: "Игры (по категории приложения): без автоисправления",
                                    target: nil, action: nil)
    private var keys: [String] = []

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: Exclusions.changed, object: nil)
    }

    func show() {
        if window == nil { build() }
        reload()
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Layout

    private func build() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 440),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "i18n-switcher — исключения"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 700, height: 300)
        window.delegate = self
        let content = window.contentView!

        let hint = NSTextField(wrappingLabelWithString:
            "Режим для приложения. «Без автоисправления» — слова не исправляются сами, ⇧⇧ работает. " +
            "«Исправлять» — «Только на границе слова»: здесь слово исправляется после пробела или Enter, даже если " +
            "включено «Не дожидаясь пробела». «Кодами клавиш» — текст набирается нажатиями, как с клавиатуры: " +
            "для удалённых рабочих столов, виртуальных машин и игр. Приложения не из списка работают полностью.")
        hint.frame = NSRect(x: 20, y: 380, width: 860, height: 48)
        hint.autoresizingMask = [.width, .minYMargin]
        hint.textColor = .secondaryLabelColor
        content.addSubview(hint)

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 92, width: 860, height: 280))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let appColumn = NSTableColumn(identifier: .init("app"))
        appColumn.title = "Приложение"
        appColumn.width = 300
        let modeColumn = NSTableColumn(identifier: .init("mode"))
        modeColumn.title = "Режим"
        modeColumn.width = 230
        let timingColumn = NSTableColumn(identifier: .init("timing"))
        timingColumn.title = "Исправлять"
        timingColumn.width = 190
        let keycodeColumn = NSTableColumn(identifier: .init("keycode"))
        keycodeColumn.title = "Кодами клавиш"
        keycodeColumn.width = 100
        table.addTableColumn(appColumn)
        table.addTableColumn(modeColumn)
        table.addTableColumn(timingColumn)
        table.addTableColumn(keycodeColumn)
        table.rowHeight = 30
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        content.addSubview(scroll)

        buttons.segmentCount = 2
        buttons.setImage(NSImage(named: NSImage.addTemplateName), forSegment: 0)
        buttons.setImage(NSImage(named: NSImage.removeTemplateName), forSegment: 1)
        buttons.setToolTip("Добавить приложение", forSegment: 0)
        buttons.setToolTip("Удалить выбранные", forSegment: 1)
        buttons.trackingMode = .momentary
        buttons.target = self
        buttons.action = #selector(segment)
        buttons.frame = NSRect(x: 20, y: 60, width: 64, height: 24)
        buttons.autoresizingMask = [.maxXMargin, .maxYMargin]
        content.addSubview(buttons)

        let restore = NSButton(title: "Вернуть стандартный список", target: self, action: #selector(restore))
        restore.sizeToFit()
        restore.frame.origin = NSPoint(x: 880 - restore.frame.width, y: 56)
        restore.autoresizingMask = [.minXMargin, .maxYMargin]
        content.addSubview(restore)

        gamesBox.target = self
        gamesBox.action = #selector(toggleGames)
        gamesBox.frame = NSRect(x: 20, y: 22, width: 860, height: 20)
        gamesBox.autoresizingMask = [.width, .maxYMargin]
        content.addSubview(gamesBox)

        window.center()
        self.window = window
    }

    @objc private func reload() {
        guard window != nil else { return }
        keys = Set(Exclusions.rules.keys).union(Exclusions.keycodeApps).union(Exclusions.timings.keys).sorted {
            Exclusions.display($0).name.localizedCaseInsensitiveCompare(Exclusions.display($1).name) == .orderedAscending
        }
        table.reloadData()
        gamesBox.state = Exclusions.excludeGames ? .on : .off
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { keys.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let key = keys[row]
        if tableColumn?.identifier.rawValue == "keycode" {
            let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(keycodeChanged))
            box.frame = NSRect(x: 40, y: 5, width: 20, height: 20)
            box.state = Exclusions.keycodeApps.contains(key) ? .on : .off
            box.isEnabled = !key.hasSuffix("*")
            box.tag = row
            return box
        }
        if tableColumn?.identifier.rawValue == "timing" {
            let popup = NSPopUpButton(frame: NSRect(x: 0, y: 3, width: 186, height: 24), pullsDown: false)
            popup.controlSize = .small
            popup.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            for timing in CorrectionTiming.allCases {
                popup.addItem(withTitle: timing.title)
                popup.lastItem?.representedObject = timing.rawValue
            }
            popup.selectItem(at: CorrectionTiming.allCases.firstIndex(of: Exclusions.timing(forKey: key)) ?? 0)
            // Only an app that works fully has corrections to time.
            popup.isEnabled = (Exclusions.rules[key] ?? Exclusions.prefixMode(for: key) ?? .normal) == .normal
            popup.tag = row
            popup.target = self
            popup.action = #selector(timingChanged)
            return popup
        }
        if tableColumn?.identifier.rawValue == "mode" {
            let popup = NSPopUpButton(frame: NSRect(x: 0, y: 3, width: 226, height: 24), pullsDown: false)
            popup.controlSize = .small
            popup.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            for mode in AppMode.allCases {
                popup.addItem(withTitle: mode.title)
                popup.lastItem?.representedObject = mode.rawValue
            }
            // A row kept only for its key-code flag shows the mode that applies: a prefix entry's.
            let mode = Exclusions.rules[key] ?? Exclusions.prefixMode(for: key) ?? .normal
            popup.selectItem(at: AppMode.allCases.firstIndex(of: mode) ?? 0)
            popup.tag = row
            popup.target = self
            popup.action = #selector(modeChanged)
            return popup
        }
        let info = Exclusions.display(key)
        let cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        let image = NSImageView(frame: NSRect(x: 2, y: 4, width: 22, height: 22))
        image.image = info.icon
        let name = NSTextField(labelWithString: info.name)
        name.frame = NSRect(x: 30, y: 13, width: 266, height: 16)
        name.autoresizingMask = [.width]
        name.lineBreakMode = .byTruncatingTail
        let detail = NSTextField(labelWithString: info.detail)
        detail.frame = NSRect(x: 30, y: 1, width: 266, height: 13)
        detail.autoresizingMask = [.width]
        detail.font = .systemFont(ofSize: 10)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle
        for view in [image, name, detail] { cell.addSubview(view) }
        cell.imageView = image
        cell.textField = name
        return cell
    }

    @objc private func modeChanged(_ sender: NSPopUpButton) {
        guard sender.tag < keys.count, let raw = sender.selectedItem?.representedObject as? String,
              let mode = AppMode(rawValue: raw) else { return }
        Exclusions.setMode(mode, for: keys[sender.tag])
    }

    @objc private func timingChanged(_ sender: NSPopUpButton) {
        guard sender.tag < keys.count, let raw = sender.selectedItem?.representedObject as? String,
              let timing = CorrectionTiming(rawValue: raw) else { return }
        Exclusions.setTiming(timing, for: keys[sender.tag])
    }

    @objc private func keycodeChanged(_ sender: NSButton) {
        guard sender.tag < keys.count else { return }
        Exclusions.setKeycode(sender.state == .on, for: keys[sender.tag])
    }

    // MARK: Actions

    @objc private func segment() {
        if buttons.selectedSegment == 0 { showAddMenu() } else { removeSelected() }
    }

    private func showAddMenu() {
        let menu = NSMenu()
        let own = Bundle.main.bundleIdentifier
        let running = NSWorkspace.shared.runningApplications
            .filter { app in
                guard app.activationPolicy == .regular, let id = app.bundleIdentifier else { return false }
                return id != own && Exclusions.rules[id] == nil
            }
            .sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
        if !running.isEmpty {
            let header = NSMenuItem(title: "Запущенные приложения", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
        }
        for app in running {
            let item = NSMenuItem(title: app.localizedName ?? app.bundleIdentifier ?? "?",
                                  action: #selector(addRunning), keyEquivalent: "")
            item.target = self
            item.representedObject = app.bundleIdentifier
            if let icon = app.icon?.copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
            }
            menu.addItem(item)
        }
        if !running.isEmpty { menu.addItem(.separator()) }
        let choose = NSMenuItem(title: "Выбрать в папке «Программы»…", action: #selector(chooseApps), keyEquivalent: "")
        choose.target = self
        menu.addItem(choose)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: buttons.bounds.height + 4), in: buttons)
    }

    @objc private func addRunning(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Exclusions.setMode(.manualOnly, for: id)
        select(id)
    }

    @objc private func chooseApps() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = "Добавить"
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            var last: String?
            for url in panel.urls {
                guard let id = Bundle(url: url)?.bundleIdentifier, Exclusions.rules[id] == nil else { continue }
                Exclusions.setMode(.manualOnly, for: id)
                last = id
            }
            if let last { self?.select(last) }
        }
    }

    private func removeSelected() {
        let selected = table.selectedRowIndexes.compactMap { $0 < keys.count ? keys[$0] : nil }
        guard !selected.isEmpty else { return }
        Exclusions.removeRules(selected)
    }

    @objc private func restore() {
        Exclusions.restoreBuiltin()
    }

    @objc private func toggleGames() {
        Exclusions.excludeGames = gamesBox.state == .on
    }

    private func select(_ key: String) {
        guard let row = keys.firstIndex(of: key) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }
}
