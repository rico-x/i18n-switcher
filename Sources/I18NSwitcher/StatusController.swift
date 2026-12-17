import AppKit

/// Menu bar item: the active layout as letters, a flag or the app icon; a short menu; Option-click
/// toggles pause.
final class StatusController: NSObject {
    struct Model {
        var label = "··"
        var paused = false
        var autoSwitch = true
        var hasAccess = false
        var appName: String?
        var appMode = AppMode.normal
        var keycodeTyping = false
        /// The frontmost app corrects at the word boundary only.
        var boundaryOnly = false
        var optionTap = true
        var shiftChord = true
        var caseHotkey = true
        var translitHotkey = true
        /// Name of the app whose secure input blinds the tap, while it lasts.
        var secureInputApp: String?
        var strictField = true
        var acceptSynthetic = false
        var menuBarStyle = Settings.MenuBarStyle.letters
        var layoutName = ""
        var layouts: [(id: String, name: String)] = []
        var currentLayoutID: String?
        var indicator = CursorIndicator.Options()
        var layoutPerApp = true
        var midWord = true
    }

    var onToggleAuto: (() -> Void)?
    var onTogglePause: (() -> Void)?
    var onRequestAccess: (() -> Void)?
    var onToggleStrict: (() -> Void)?
    var onToggleSynthetic: (() -> Void)?
    var onShowStats: (() -> Void)?
    var onSetAppMode: ((AppMode) -> Void)?
    var onShowExclusions: (() -> Void)?
    var onShowWords: (() -> Void)?
    var onToggleKeycodes: (() -> Void)?
    var onToggleBoundaryOnly: (() -> Void)?
    var onToggleOption: (() -> Void)?
    var onToggleChord: (() -> Void)?
    var onToggleCaseHotkey: (() -> Void)?
    var onToggleTranslitHotkey: (() -> Void)?
    var onShowSecureInput: (() -> Void)?
    var onSetMenuBarStyle: ((Settings.MenuBarStyle) -> Void)?
    var onSetIndicator: ((CursorIndicator.Options) -> Void)?
    var onSelectLayout: ((String) -> Void)?
    var onToggleLayoutPerApp: (() -> Void)?
    var onToggleMidWord: (() -> Void)?

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var model = Model()
    private var shownImageKey = ""
    private var indicator = CursorIndicator.Options()
    private var layoutItems: [NSMenuItem] = []
    private let menu = NSMenu()
    private let autoItem = NSMenuItem(title: "Автопереключение", action: #selector(toggleAuto), keyEquivalent: "")
    private let midWordItem = NSMenuItem(title: "Не дожидаясь пробела", action: #selector(toggleMidWord), keyEquivalent: "")
    private let pauseItem = NSMenuItem(title: "Пауза", action: #selector(togglePause), keyEquivalent: "")
    private let appItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let appMenu = NSMenu()
    private let exclusionsItem = NSMenuItem(title: "Исключения…", action: #selector(showExclusions), keyEquivalent: "")
    private let wordsItem = NSMenuItem(title: "Слова-исключения…", action: #selector(showWords), keyEquivalent: "")
    private let keycodesItem = NSMenuItem(title: "Вводить кодами клавиш", action: #selector(toggleKeycodes), keyEquivalent: "")
    private let boundaryItem = NSMenuItem(title: "Только на границе слова", action: #selector(toggleBoundaryOnly), keyEquivalent: "")
    private let optionItem = NSMenuItem(title: "⌥ — как ⇧⇧", action: #selector(toggleOption), keyEquivalent: "")
    private let chordItem = NSMenuItem(title: "Левый + правый ⇧ — автопереключение", action: #selector(toggleChord), keyEquivalent: "")
    private let caseItem = NSMenuItem(title: "⌃⌥C — регистр выделения", action: #selector(toggleCaseHotkey), keyEquivalent: "")
    private let translitItem = NSMenuItem(title: "⌃⌥T — транслит выделения", action: #selector(toggleTranslitHotkey), keyEquivalent: "")
    private let secureItem = NSMenuItem(title: "", action: #selector(showSecureInput), keyEquivalent: "")
    private let accessItem = NSMenuItem(title: "Разрешить доступ к клавиатуре…", action: #selector(requestAccess), keyEquivalent: "")
    private let strictItem = NSMenuItem(title: "Не исправлять в списках, кнопках и меню", action: #selector(toggleStrict), keyEquivalent: "")
    private let syntheticItem = NSMenuItem(title: "Принимать ввод других программ", action: #selector(toggleSynthetic), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Запускать при входе", action: #selector(toggleLogin), keyEquivalent: "")
    private let styleItems = Settings.MenuBarStyle.allCases.map { style -> NSMenuItem in
        let item = NSMenuItem(title: style.title, action: #selector(setMenuBarStyle), keyEquivalent: "")
        item.representedObject = style.rawValue
        item.indentationLevel = 1
        return item
    }
    private let perAppItem = NSMenuItem(title: "Своя раскладка в каждом приложении", action: #selector(toggleLayoutPerApp), keyEquivalent: "")
    private let cursorItem = NSMenuItem(title: "Флаг у курсора над текстом", action: #selector(toggleCursor), keyEquivalent: "")
    private let cursorSmallItem = NSMenuItem(title: "Уменьшенный", action: #selector(toggleCursorSmall), keyEquivalent: "")
    private let cursorTypingItem = NSMenuItem(title: "Скрывать при печати", action: #selector(toggleCursorTyping), keyEquivalent: "")
    private let cursorEditableItem = NSMenuItem(title: "Не показывать над текстом страниц", action: #selector(toggleCursorEditable), keyEquivalent: "")

    override init() {
        super.init()
        for menuItem in [autoItem, pauseItem, accessItem, strictItem, syntheticItem, exclusionsItem, wordsItem,
                         keycodesItem, boundaryItem, optionItem, chordItem, secureItem, loginItem,
                         cursorItem, cursorSmallItem, cursorTypingItem, cursorEditableItem, perAppItem,
                         midWordItem, caseItem, translitItem] + styleItems {
            menuItem.target = self
        }
        for mode in AppMode.allCases {
            let modeItem = NSMenuItem(title: mode.title, action: #selector(setAppMode), keyEquivalent: "")
            modeItem.target = self
            modeItem.representedObject = mode.rawValue
            appMenu.addItem(modeItem)
        }
        appMenu.addItem(.separator())
        appMenu.addItem(boundaryItem)
        boundaryItem.toolTip = "Здесь исправлять слова только после пробела или Enter, даже если включено «Не дожидаясь пробела»"
        appMenu.addItem(keycodesItem)
        keycodesItem.toolTip = "Для удалённых рабочих столов, виртуальных машин и приложений, которые не принимают символы"
        appItem.submenu = appMenu

        let gestures = NSMenu()
        gestures.addItem(optionItem)
        gestures.addItem(chordItem)
        gestures.addItem(.separator())
        gestures.addItem(caseItem)
        gestures.addItem(translitItem)
        caseItem.toolTip = "Каждое нажатие: строчные → Как в предложении → ПРОПИСНЫЕ; «пРИВЕТ» → «Привет»"
        translitItem.toolTip = "«privet» ↔ «привет»: в другую сторону от того, каких букв в выделении больше"
        let gesturesItem = NSMenuItem(title: "Клавиши", action: nil, keyEquivalent: "")
        gesturesItem.submenu = gestures

        let indicators = NSMenu()
        let barHeader = NSMenuItem(title: "В строке меню:", action: nil, keyEquivalent: "")
        barHeader.isEnabled = false
        indicators.addItem(barHeader)
        styleItems.forEach(indicators.addItem)
        indicators.addItem(.separator())
        indicators.addItem(cursorItem)
        for option in [cursorSmallItem, cursorTypingItem, cursorEditableItem] {
            option.indentationLevel = 1
            indicators.addItem(option)
        }
        cursorEditableItem.toolTip = "По Универсальному доступу: прятать над нередактируемым текстом (страницы, подписи, ссылки). Приложения, которые о себе не сообщают, флаг сохраняют"
        let indicatorsItem = NSMenuItem(title: "Индикаторы", action: nil, keyEquivalent: "")
        indicatorsItem.submenu = indicators

        let debug = NSMenu()
        debug.addItem(strictItem)
        debug.addItem(syntheticItem)
        debug.addItem(.separator())
        let stats = NSMenuItem(title: "Статистика…", action: #selector(showStats), keyEquivalent: "")
        stats.target = self
        debug.addItem(stats)
        let debugItem = NSMenuItem(title: "Отладка", action: nil, keyEquivalent: "")
        debugItem.submenu = debug

        menu.addItem(secureItem)
        menu.addItem(autoItem)
        midWordItem.indentationLevel = 1
        midWordItem.toolTip = "Исправлять слово после 4 букв, как только его начало может быть только словом другого языка"
        menu.addItem(midWordItem)
        menu.addItem(pauseItem)
        menu.addItem(accessItem)
        menu.addItem(.separator())
        menu.addItem(appItem)
        menu.addItem(exclusionsItem)
        menu.addItem(wordsItem)
        menu.addItem(gesturesItem)
        menu.addItem(indicatorsItem)
        menu.addItem(perAppItem)
        menu.addItem(loginItem)
        menu.addItem(.separator())
        for (title, action) in [("Показать панель «Эмодзи и символы»", #selector(showEmoji)),
                                ("Показать панель «Клавиатура»…", #selector(showKeyboardViewer)),
                                ("Открыть настройки клавиатуры…", #selector(openKeyboardSettings))] {
            let tool = NSMenuItem(title: title, action: action, keyEquivalent: "")
            tool.target = self
            menu.addItem(tool)
        }
        menu.addItem(.separator())
        menu.addItem(debugItem)
        menu.addItem(.separator())
        let versionItem = NSMenuItem(title: "Версия \(AppVersion.summary)", action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        menu.addItem(versionItem)
        menu.addItem(NSMenuItem(title: "Выход", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.toolTip = "i18n-switcher \(AppVersion.version)\(Settings.sandboxed ? " (песочница)" : "") · ⌥-щелчок — пауза"
    }

    func update(_ model: Model) {
        self.model = model
        let dimmed = model.paused || !model.hasAccess || model.appMode != .normal || !model.autoSwitch
        renderButton(model, dimmed: dimmed)
        updateLayouts(model)
        for styleItem in styleItems {
            styleItem.state = styleItem.representedObject as? String == model.menuBarStyle.rawValue ? .on : .off
        }
        indicator = model.indicator
        perAppItem.state = model.layoutPerApp ? .on : .off
        cursorItem.state = indicator.enabled ? .on : .off
        cursorSmallItem.state = indicator.small ? .on : .off
        cursorTypingItem.state = indicator.hideWhileTyping ? .on : .off
        cursorEditableItem.state = indicator.editableOnly ? .on : .off
        for option in [cursorSmallItem, cursorTypingItem, cursorEditableItem] { option.isEnabled = indicator.enabled }
        // The sandbox build cannot ask other apps through Accessibility.
        cursorEditableItem.isHidden = FocusProbe.disabled
        autoItem.state = model.autoSwitch ? .on : .off
        midWordItem.state = model.midWord ? .on : .off
        midWordItem.isEnabled = model.autoSwitch
        pauseItem.state = model.paused ? .on : .off
        appItem.isHidden = model.appName == nil
        if let name = model.appName {
            let suffix = model.appMode == .off ? " — отключено" : model.appMode == .manualOnly ? " — без автоисправления"
                : model.boundaryOnly && model.midWord ? " — только на границе слова" : ""
            appItem.title = "В «\(name)»\(suffix)"
        }
        for modeItem in appMenu.items {
            modeItem.state = modeItem.representedObject as? String == model.appMode.rawValue ? .on : .off
        }
        accessItem.isHidden = model.hasAccess
        keycodesItem.state = model.keycodeTyping ? .on : .off
        boundaryItem.state = model.boundaryOnly ? .on : .off
        // Only an app that works fully has corrections to time.
        boundaryItem.isEnabled = model.appMode == .normal
        optionItem.state = model.optionTap ? .on : .off
        chordItem.state = model.shiftChord ? .on : .off
        caseItem.state = model.caseHotkey ? .on : .off
        translitItem.state = model.translitHotkey ? .on : .off
        secureItem.isHidden = model.secureInputApp == nil
        if let app = model.secureInputApp {
            secureItem.title = "⚠︎ «\(app)» включило защищённый ввод — как исправить…"
        }
        strictItem.state = model.strictField ? .on : .off
        // The sandbox build cannot see fields of other apps.
        strictItem.isHidden = FocusProbe.disabled
        syntheticItem.state = model.acceptSynthetic ? .on : .off
    }

    @objc private func clicked() {
        if NSEvent.modifierFlags.contains(.option) {
            onTogglePause?()
            return
        }
        refreshLoginItem()
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    private func refreshLoginItem() {
        let state = LoginItem.state
        loginItem.state = state == .on ? .on : state == .needsApproval ? .mixed : .off
        loginItem.title = state == .needsApproval ? "Запускать при входе — разрешите в настройках…" : "Запускать при входе"
    }

    @objc private func toggleLogin() { LoginItem.toggle() }
    @objc private func setMenuBarStyle(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let style = Settings.MenuBarStyle(rawValue: raw) {
            onSetMenuBarStyle?(style)
        }
    }
    @objc private func toggleLayoutPerApp() { onToggleLayoutPerApp?() }
    @objc private func toggleMidWord() { onToggleMidWord?() }
    @objc private func toggleCursor() { indicator.enabled.toggle(); onSetIndicator?(indicator) }
    @objc private func toggleCursorSmall() { indicator.small.toggle(); onSetIndicator?(indicator) }
    @objc private func toggleCursorTyping() { indicator.hideWhileTyping.toggle(); onSetIndicator?(indicator) }
    @objc private func toggleCursorEditable() { indicator.editableOnly.toggle(); onSetIndicator?(indicator) }
    @objc private func selectLayout(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { onSelectLayout?(id) }
    }
    @objc private func showEmoji() { KeyboardTools.showEmoji() }
    @objc private func showKeyboardViewer() { KeyboardTools.showKeyboardViewer() }
    @objc private func openKeyboardSettings() { KeyboardTools.openKeyboardSettings() }

    /// Letters, a flag, a flag with the layout name, the app icon or nothing. Warnings (no access,
    /// secure input) are always shown, as text.
    private func renderButton(_ model: Model, dimmed: Bool) {
        guard let button = item.button else { return }
        let warning = !model.hasAccess ? "⚠︎" : model.secureInputApp != nil ? "🔒" : nil
        item.isVisible = model.menuBarStyle != .hidden || warning != nil
        var image: NSImage?
        var imageKey = ""
        var title = warning ?? model.label
        if warning == nil {
            switch model.menuBarStyle {
            case .letters, .hidden:
                break
            case .flag, .flagName:
                if let flag = Flags.kind(forLabel: model.label) {
                    imageKey = "\(flag)"
                    if imageKey + "\(dimmed)" != shownImageKey { image = Flags.menuBarImage(flag, dimmed: dimmed) }
                    title = model.menuBarStyle == .flagName ? model.layoutName : ""
                } else if model.menuBarStyle == .flagName {
                    title = model.layoutName
                }
            case .icon:
                imageKey = "icon"
                if imageKey + "\(dimmed)" != shownImageKey { image = Flags.menuBarIcon(dimmed: dimmed) }
                title = ""
            }
        }
        if imageKey.isEmpty {
            button.image = nil
            shownImageKey = ""
        } else if let image {
            button.image = image
            shownImageKey = imageKey + "\(dimmed)"
        }
        button.imagePosition = imageKey.isEmpty ? .noImage : title.isEmpty ? .imageOnly : .imageLeading
        let monospaced = imageKey.isEmpty && title.count <= 3
        button.attributedTitle = NSAttributedString(string: title.isEmpty ? "" : (imageKey.isEmpty ? title : " " + title), attributes: [
            .font: monospaced ? NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold) : NSFont.menuBarFont(ofSize: 0),
            .foregroundColor: dimmed ? NSColor.tertiaryLabelColor : NSColor.labelColor,
            .baselineOffset: monospaced ? 0.5 : 0,
        ])
    }

    /// Enabled layouts at the top of the menu, the current one ticked; choosing one selects it.
    private func updateLayouts(_ model: Model) {
        let ids = model.layouts.map { $0.id + "\t" + $0.name }
        if ids != layoutItems.map({ ($0.representedObject as? String ?? "") + "\t" + $0.title }) {
            for old in layoutItems { menu.removeItem(old) }
            if !layoutItems.isEmpty, menu.items.first?.isSeparatorItem == true { menu.removeItem(at: 0) }
            layoutItems = model.layouts.map { layout in
                let item = NSMenuItem(title: layout.name, action: #selector(selectLayout), keyEquivalent: "")
                item.target = self
                item.representedObject = layout.id
                return item
            }
            if !layoutItems.isEmpty { menu.insertItem(.separator(), at: 0) }
            for (index, layoutItem) in layoutItems.enumerated() { menu.insertItem(layoutItem, at: index) }
        }
        for layoutItem in layoutItems {
            layoutItem.state = layoutItem.representedObject as? String == model.currentLayoutID ? .on : .off
        }
    }
    @objc private func toggleAuto() { onToggleAuto?() }
    @objc private func togglePause() { onTogglePause?() }
    @objc private func requestAccess() { onRequestAccess?() }
    @objc private func toggleStrict() { onToggleStrict?() }
    @objc private func toggleSynthetic() { onToggleSynthetic?() }
    @objc private func showStats() { onShowStats?() }
    @objc private func showExclusions() { onShowExclusions?() }
    @objc private func showWords() { onShowWords?() }
    @objc private func toggleKeycodes() { onToggleKeycodes?() }
    @objc private func toggleBoundaryOnly() { onToggleBoundaryOnly?() }
    @objc private func toggleOption() { onToggleOption?() }
    @objc private func toggleChord() { onToggleChord?() }
    @objc private func toggleCaseHotkey() { onToggleCaseHotkey?() }
    @objc private func toggleTranslitHotkey() { onToggleTranslitHotkey?() }
    @objc private func showSecureInput() { onShowSecureInput?() }
    @objc private func setAppMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = AppMode(rawValue: raw) { onSetAppMode?(mode) }
    }
}

/// The menus enable their items themselves (`autoenablesItems`), so `isEnabled` set in `update`
/// does not last: the items that depend on another choice are dimmed here.
extension StatusController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem {
        case midWordItem: model.autoSwitch
        case boundaryItem: model.appMode == .normal
        case cursorSmallItem, cursorTypingItem, cursorEditableItem: indicator.enabled
        default: true
        }
    }
}
