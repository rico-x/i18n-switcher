import AppKit
import UniformTypeIdentifiers
import I18NCore

@main
enum I18NSwitcherApp {
    static func main() {
        // Build helpers: scripts/make-icon.sh renders the icon with the same drawing code as the app.
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--make-icon"), index + 1 < arguments.count {
            do { try Flags.writeIconset(to: URL(fileURLWithPath: arguments[index + 1])) } catch { print(error); exit(1) }
            exit(0)
        }
        if let index = arguments.firstIndex(of: "--indicator-demo") {
            // Only the cursor indicator, no keyboard tap: prints its state for a few seconds.
            let seconds = index + 1 < arguments.count ? Double(arguments[index + 1]) ?? 5 : 5
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let indicator = CursorIndicator()
            indicator.apply(CursorIndicator.Options(enabled: true, small: true))
            indicator.setLabel("RU")
            let start = Date()
            var last = ""
            Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
                // Printed when anything but the mouse position changes.
                let state = indicator.debugState()
                let key = state.components(separatedBy: " mouse=").first ?? state
                if key != last {
                    last = key
                    print(String(format: "%.1f ", Date().timeIntervalSince(start)) + state)
                    fflush(stdout)
                }
                if Date().timeIntervalSince(start) > seconds { exit(0) }
            }
            app.run()
        }
        if let index = arguments.firstIndex(of: "--ax-probe"), index + 1 < arguments.count {
            _ = NSApplication.shared
            try? (CursorIndicator().axProbe() + "\n").write(toFile: arguments[index + 1], atomically: true, encoding: .utf8)
            exit(0)
        }
        if arguments.contains("--cursor-check") {
            _ = NSApplication.shared
            CursorIndicator.printShapeCheck(extra: arguments.drop { $0 != "--cursor-check" }.dropFirst().map { $0 })
            exit(0)
        }
        if let index = arguments.firstIndex(of: "--preview-flags"), index + 1 < arguments.count {
            do { try Flags.writeMenuBarPreview(to: URL(fileURLWithPath: arguments[index + 1])) } catch { print(error); exit(1) }
            exit(0)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let shared = SharedState()
    private let metrics = Metrics()
    private lazy var inputSources = InputSources(shared: shared, metrics: metrics)
    private let status = StatusController()
    private var tap: KeyboardTap?
    private var activity: NSObjectProtocol?
    private var retryTimer: Timer?
    private var pause = Pause.running
    private var pauseTimer: Timer?
    private var statsTimer: Timer?
    private var selfTest: SelfTest?
    private var frontApp: NSRunningApplication?
    private lazy var exclusionsWindow = ExclusionsWindow()
    private lazy var wordsWindow: WordsWindow = {
        let window = WordsWindow()
        window.onLearnChanged = { [weak self] _ in self?.applyRule() }
        return window
    }()
    private let secureInput = SecureInputMonitor()
    private let cursorIndicator = CursorIndicator()
    /// Layout last used in each application, by bundle id (Settings.appLayouts, cached).
    private lazy var appLayouts = Settings.appLayouts
    private let selfTestMode = CommandLine.arguments.contains("--self-test")

    private static let statsURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/i18n-switcher/stats.txt")

    func applicationDidFinishLaunching(_ notification: Notification) {
        // No App Nap: the layout switch is dispatched to the main thread and must run at once.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Instant keyboard layout correction")
        Settings.register()
        DispatchQueue.global(qos: .userInitiated).async { _ = Detector.app }
        shared.update { state in
            state.autoSwitch = Settings.autoSwitch
            state.midWord = Settings.midWord
            state.strictField = Settings.strictField
            state.acceptSynthetic = Settings.acceptSynthetic
            state.skipLongReselection = !selfTestMode && UserDefaults.standard.bool(forKey: "skipLongReselection")
            state.manualPair = UserDefaults.standard.stringArray(forKey: "manualPair") ?? []
            state.bindings = selfTestMode ? Bindings() : Settings.bindings
            state.learnFromUndo = Settings.learnFromUndo
            state.wordExceptions = WordExceptions.words
            state.exceptionsVersion += 1
        }

        wireMenu()
        inputSources.onChange = { [weak self] in
            self?.rememberLayout()
            self?.refreshStatus()
        }
        inputSources.start()
        cursorIndicator.apply(Settings.cursorIndicator)

        if selfTestMode {
            runSelfTest()
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--copy-test"), index + 1 < CommandLine.arguments.count {
            // Debug: ⌘A then the clipboard path in TextEdit showing the given file; nothing is
            // posted unless that document is in front.
            let file = (CommandLine.arguments[index + 1] as NSString).lastPathComponent
            let url = SelfTest.reportURL.deletingLastPathComponent().appendingPathComponent("copytest.txt")
            Thread.detachNewThread {
                func finish(_ text: String, _ code: Int32) -> Never {
                    try? text.write(to: url, atomically: true, encoding: .utf8)
                    exit(code)
                }
                var targetPID: pid_t?
                for _ in 0..<50 {
                    if let front = DispatchQueue.main.sync(execute: { NSWorkspace.shared.frontmostApplication }),
                       front.bundleIdentifier == "com.apple.TextEdit" {
                        let app = AXUIElementCreateApplication(front.processIdentifier)
                        var window: CFTypeRef?
                        var document: CFTypeRef?
                        if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
                           let window, CFGetTypeID(window) == AXUIElementGetTypeID(),
                           AXUIElementCopyAttributeValue(window as! AXUIElement, kAXDocumentAttribute as CFString,
                                                         &document) == .success,
                           let path = document as? String, path.hasSuffix(file) {
                            targetPID = front.processIdentifier
                            break
                        }
                    }
                    Thread.sleep(forTimeInterval: 0.1)
                }
                guard let targetPID else { finish("TextEdit с документом \(file) не на переднем плане", 2) }
                Clipboard.postShortcut(keyCode: 0) // ⌘A
                Thread.sleep(forTimeInterval: 0.3)
                // Standalone --copy-test runs without a tap to acknowledge ⌘C.
                let result = Clipboard.copySelection(serial: 0, copyDelivered: { true }) {
                    NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID
                }
                guard case .selection(let text) = result else { finish("Копирование отменено", 3) }
                finish("copied=\(text.debugDescription)", 0)
            }
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--probe"), index + 1 < CommandLine.arguments.count {
            // Debug: what the field check sees in another app, e.g. an Electron one.
            let pid = pid_t(CommandLine.arguments[index + 1]) ?? 0
            let url = SelfTest.reportURL.deletingLastPathComponent().appendingPathComponent("probe.txt")
            let probe = FocusProbe(metrics: metrics)
            var lines = ["trusted=\(AXIsProcessTrusted())"]
            for attempt in 1...3 {
                lines.append("\(attempt): " + probe.describe(pid: pid))
                lines.append("   " + probe.describeSelection(pid: pid))
                Thread.sleep(forTimeInterval: 0.5)
            }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            exit(0)
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            self?.activated(notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
        activated(NSWorkspace.shared.frontmostApplication)
        NotificationCenter.default.addObserver(forName: Exclusions.changed, object: nil, queue: .main) { [weak self] _ in
            self?.applyRule()
        }
        NotificationCenter.default.addObserver(forName: WordExceptions.changed, object: nil, queue: .main) { [weak self] _ in
            self?.applyRule()
        }
        secureInput.onChange = { [weak self] in self?.refreshStatus() }
        secureInput.start()

        startTap(prompt: true)
        statsTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.writeStats(onlyIfChanged: true)
        }
        statsTimer?.tolerance = 10
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !selfTestMode { writeStats(onlyIfChanged: false) }
    }

    /// Separate instance started by scripts/self-test.sh while the main one is stopped.
    private func runSelfTest() {
        func fail(_ reason: String, _ code: Int32) -> Never {
            try? FileManager.default.createDirectory(at: SelfTest.reportURL.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? "ИТОГ: \(reason)".write(to: SelfTest.reportURL, atomically: true, encoding: .utf8)
            exit(code)
        }
        guard AXIsProcessTrusted() else { fail("нет доступа к Универсальному доступу", 2) }
        SelfTest.trace.enabled = true
        let sources = inputSources
        let tap = KeyboardTap(shared: shared, metrics: metrics, probe: FocusProbe(metrics: metrics),
                              acceptsTestInput: true, notify: { notice in
            DispatchQueue.main.async { SelfTest.notices.append(notice) }
        }, selectLayout: sources.select(id:))
        guard tap.start() else { fail("event tap не создан", 3) }
        self.tap = tap
        // As `activated` tells the tap about another app; here also about the test window's own
        // process, so that a visit to Finder and back counts as a change.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.shared.update { state in
                state.frontmostPID = app.processIdentifier
                state.appVersion += 1
            }
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        shared.update { state in
            state.frontmostPID = pid
            state.appMode = .normal
            state.paused = false
            state.autoSwitch = true
            state.strictField = true
            state.learnFromUndo = true
            state.appVersion += 1
        }
        // ⌘C reaches a text view only as a menu key equivalent, as in any real app.
        let edit = NSMenu(title: "Правка")
        edit.addItem(withTitle: "Скопировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Выбрать все", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        // And ⌃⌘Space opens Emoji & Symbols, as the menu item of i18n-switcher presses it.
        let emoji = edit.addItem(withTitle: "Эмодзи и символы",
                                 action: #selector(NSApplication.orderFrontCharacterPalette(_:)), keyEquivalent: " ")
        emoji.keyEquivalentModifierMask = [.control, .command]
        let editItem = NSMenuItem(title: "Правка", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        let mainMenu = NSMenu()
        mainMenu.addItem(NSMenuItem(title: "i18n-switcher", action: nil, keyEquivalent: ""))
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
        let test = SelfTest(inputSources: inputSources, shared: shared, metrics: metrics)
        test.indicatorTypingTest = (begin: { [unowned self] in cursorIndicator.beginTypingTest() },
                                    end: { [unowned self] in cursorIndicator.endTypingTest() })
        test.indicatorProbe = { [unowned self] in
            let state = cursorIndicator.selfCheck()
            return (state.iBeam, state.arrow, state.hand, state.label, inputSources.currentLabel)
        }
        selfTest = test
        test.run { code in exit(code) }
    }

    private func startTap(prompt: Bool) {
        let trusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
        if trusted {
            let sources = inputSources
            let tap = KeyboardTap(shared: shared, metrics: metrics, probe: FocusProbe(metrics: metrics), notify: { notice in
                DispatchQueue.main.async { [weak self] in self?.handle(notice) }
            }, selectLayout: sources.select(id:))
            if tap.start() {
                self.tap = tap
                retryTimer?.invalidate()
                retryTimer = nil
                log.notice("Event tap started")
                refreshStatus()
                return
            }
        }
        refreshStatus()
        if retryTimer == nil {
            retryTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                self?.startTap(prompt: false)
            }
        }
    }

    private func activated(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        if pause != .running && !pause.active(now: Date(), pid: app.processIdentifier) { setPause(.running) }
        frontApp = app
        metrics.noteApp(app.processIdentifier, name: app.bundleIdentifier ?? app.localizedName)
        // The application may have brought its own layout without a report of the system.
        inputSources.resync()
        restoreLayout(for: app)
        applyRule(activated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.inputSources.resync() }
    }

    /// The layout now selected belongs to the frontmost application (typed, switched or corrected).
    private func rememberLayout() {
        guard Settings.layoutPerApp, !selfTestMode, let id = frontApp?.bundleIdentifier,
              let layout = inputSources.currentID, appLayouts[id] != layout,
              inputSources.entries.contains(where: { $0.id == layout }) else { return }
        appLayouts[id] = layout
        Settings.appLayouts = appLayouts
    }

    /// An application comes forward: give it back its layout. A new one keeps the current layout.
    private func restoreLayout(for app: NSRunningApplication) {
        guard !selfTestMode, let id = app.bundleIdentifier,
              let layout = Profiles.current.profile(for: id).layout ?? (Settings.layoutPerApp ? appLayouts[id] : nil),
              layout != inputSources.currentID else { return }
        inputSources.select(id: layout)
    }

    private func handle(_ notice: TapNotice) {
        switch notice {
        case .toggleAutoSwitch:
            Settings.autoSwitch.toggle()
            shared.update { $0.autoSwitch = Settings.autoSwitch }
            NSSound(named: Settings.autoSwitch ? "Tink" : "Pop")?.play()
            refreshStatus()
        case .rejected(let word, let scope):
            WordList(scope: scope).learn(word)
        }
    }

    /// Rules changed: apply them to the frontmost application at once.
    private func applyRule(activated: Bool = false) {
        guard let app = frontApp else { return }
        let id = app.bundleIdentifier ?? ""
        let profiles = Profiles.current
        let profile = profiles.profile(for: id)
        let scope = profiles.learnScope(for: id, enabled: Settings.learnFromUndo)
        var words = WordExceptions.words
        if !id.isEmpty {
            words.formUnion(WordList(scope: "app." + id).words)
            if let group = profiles.assigned[id] { words.formUnion(WordList(scope: "group." + group).words) }
        }
        var options = Settings.cursorIndicator
        if let cursor = profile.cursor { options.enabled = cursor }
        cursorIndicator.apply(options)
        let mode = Exclusions.mode(for: app)
        let keycodes = Exclusions.usesKeycodes(app)
        let boundaryOnly = Exclusions.timing(for: app) == .boundaryOnly
        let terminal = Exclusions.terminals.contains(id)
        shared.update { state in
            if activated || state.appMode != mode || state.keycodeTyping != keycodes || state.manualAddressBar != profile.manualAddressBar {
                state.appVersion += 1
            }
            state.frontmostPID = app.processIdentifier
            state.manualAddressBar = profile.manualAddressBar && !Settings.sandboxed
            state.wordExceptions = words
            state.exceptionsVersion += 1
            state.learningScope = scope
            state.learnFromUndo = scope != nil
            state.appMode = mode
            state.keycodeTyping = keycodes
            state.boundaryOnly = boundaryOnly
            state.terminal = terminal
        }
        refreshStatus()
    }

    private func wireMenu() {
        status.onToggleAuto = { [weak self] in
            Settings.autoSwitch.toggle()
            self?.shared.update { $0.autoSwitch = Settings.autoSwitch }
            self?.refreshStatus()
        }
        status.onTogglePause = { [weak self] in
            guard let self else { return }
            self.setPause(self.pause == .running ? .indefinite : .running)
        }
        status.prepare = { [weak self] in
            guard let self else { return "Пауза" }
            self.prepareMenus()
            return self.pause.title
        }
        status.onToggleStrict = { [weak self] in
            Settings.strictField.toggle()
            self?.shared.update { $0.strictField = Settings.strictField }
            self?.refreshStatus()
        }
        status.onToggleSynthetic = { [weak self] in
            Settings.acceptSynthetic.toggle()
            self?.shared.update { $0.acceptSynthetic = Settings.acceptSynthetic }
            self?.refreshStatus()
        }
        status.onRequestAccess = {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
        status.onSetAppMode = { [weak self] mode in
            guard let app = self?.frontApp, let id = app.bundleIdentifier else { return }
            // Keep the list short: a choice equal to the default needs no entry.
            if mode == Exclusions.defaultMode(for: app) {
                Exclusions.clearMode(for: id) // the key-code flag stays
            } else {
                Exclusions.setMode(mode, for: id)
            }
        }
        status.onShowExclusions = { [weak self] in self?.exclusionsWindow.show() }
        status.onShowWords = { [weak self] in self?.wordsWindow.show() }
        status.onToggleKeycodes = { [weak self] in
            guard let app = self?.frontApp, let id = app.bundleIdentifier else { return }
            Exclusions.setKeycode(!Exclusions.usesKeycodes(app), for: id)
        }
        status.onToggleBoundaryOnly = { [weak self] in
            guard let app = self?.frontApp, let id = app.bundleIdentifier else { return }
            Exclusions.setTiming(Exclusions.timing(for: app) == .boundaryOnly ? .general : .boundaryOnly, for: id)
        }
        status.onShowSecureInput = { [weak self] in self?.secureInput.explain() }
        status.onSetMenuBarStyle = { [weak self] style in self?.setMenuBarStyle(style) }
        status.onSetIndicator = { [weak self] options in
            Settings.cursorIndicator = options
            self?.applyRule()
        }
        status.onSelectLayout = { [weak self] id in self?.inputSources.select(id: id) }
        status.onToggleMidWord = { [weak self] in
            Settings.midWord.toggle()
            self?.shared.update { $0.midWord = Settings.midWord }
            self?.refreshStatus()
        }
        status.onToggleLayoutPerApp = { [weak self] in
            Settings.layoutPerApp.toggle()
            self?.rememberLayout()
            self?.refreshStatus()
        }
        status.onShowStats = { [weak self] in
            self?.writeStats(onlyIfChanged: false)
            NSWorkspace.shared.open(Self.statsURL)
        }
    }

    private func setMenuBarStyle(_ style: Settings.MenuBarStyle) {
        if style == .hidden {
            let alert = NSAlert()
            alert.messageText = "Значок в строке меню будет скрыт"
            alert.informativeText = "Чтобы вернуть его, запустите i18n-switcher ещё раз из Finder или Launchpad. "
                + "Предупреждения (нет доступа, защищённый ввод) показываются и при скрытом значке."
            alert.addButton(withTitle: "Скрыть")
            alert.addButton(withTitle: "Отмена")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            Settings.menuBarStyleBeforeHide = Settings.menuBarStyle
        }
        Settings.menuBarStyle = style
        refreshStatus()
    }

    /// Opening the app again (Finder, Launchpad, `open`) brings a hidden menu bar item back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if Settings.menuBarStyle == .hidden {
            Settings.menuBarStyle = Settings.menuBarStyleBeforeHide
            refreshStatus()
        }
        return false
    }

    private func refreshStatus() {
        cursorIndicator.setLabel(inputSources.currentLabel)
        let state = shared.read()
        status.update(StatusController.Model(
            label: inputSources.currentLabel, paused: state.paused, autoSwitch: state.autoSwitch,
            hasAccess: tap != nil, appName: frontApp?.localizedName, appMode: state.appMode,
            keycodeTyping: state.keycodeTyping, boundaryOnly: state.boundaryOnly,
            secureInputApp: secureInput.blockingApp,
            strictField: state.strictField,
            acceptSynthetic: state.acceptSynthetic,
            menuBarStyle: Settings.menuBarStyle,
            layoutName: inputSources.currentName,
            layouts: inputSources.entries.map { ($0.id, $0.name) },
            currentLayoutID: inputSources.currentID,
            indicator: Settings.cursorIndicator,
            layoutPerApp: Settings.layoutPerApp,
            midWord: state.midWord))
    }

    private func writeStats(onlyIfChanged: Bool) {
        guard var report = metrics.report(onlyIfChanged: onlyIfChanged) else { return }
        let cursors = cursorIndicator.seenCursors
        if !cursors.isEmpty {
            report += "\n\nКурсоры, кроме системного I-beam (приложение: размер@точка/представлений → решение):\n"
                + cursors.map { "  " + $0 }.joined(separator: "\n")
        }
        let directory = Self.statsURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? report.write(to: Self.statsURL, atomically: true, encoding: .utf8)
    }
}

extension AppDelegate {
    private func setPause(_ value: Pause) {
        pauseTimer?.invalidate()
        pauseTimer = nil
        pause = value
        if case .until(let date) = value {
            let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
                self?.setPause(.running)
            }
            RunLoop.main.add(timer, forMode: .common)
            pauseTimer = timer
        }
        shared.update { $0.paused = value != .running; $0.appVersion += 1 }
        refreshStatus()
    }

    private func updateBindings(_ bindings: Bindings) {
        Settings.bindings = bindings
        shared.update { $0.bindings = bindings; $0.appVersion += 1 }
    }

    private func setPair(_ pair: [String]) {
        UserDefaults.standard.set(pair, forKey: "manualPair")
        shared.update { $0.manualPair = pair; $0.appVersion += 1 }
    }

    private func prepareMenus() {
        populateProfile(status.profile, id: frontApp?.bundleIdentifier ?? "",
                        layouts: inputSources.entries.map { ($0.id, $0.name) },
                        editWords: { [weak self] in self?.wordsWindow.show(scope: $0) },
                        changed: { [weak self] in self?.applyRule() })
        prepareTools()
        let durations = status.durations
        durations.removeAllItems()
        for minutes in [5, 15, 60] {
            durations.addItem(CommandItem("\(minutes) мин") { [weak self] in
                self?.setPause(.until(Date().addingTimeInterval(Double(minutes * 60))))
            })
        }
        durations.addItem(CommandItem("До смены приложения") { [weak self] in
            guard let self, let pid = self.frontApp?.processIdentifier else { return }
            self.setPause(.application(pid))
        })
        durations.addItem(CommandItem("До ручного включения") { [weak self] in self?.setPause(.indefinite) })
        let menu = status.gestures
        menu.removeAllItems()
        let current = shared.read().bindings
        let pair = shared.read().manualPair
        let choices = menu.group("Дополнительная пара для выделения")
        choices.addItem(CommandItem("Выключено", checked: pair.isEmpty) { [weak self] in self?.setPair([]) })
        for (index, first) in inputSources.entries.enumerated() {
            for second in inputSources.entries.dropFirst(index + 1) {
                let ids = [first.id, second.id]
                choices.addItem(CommandItem(first.name + " ↔ " + second.name, checked: Set(ids) == Set(pair)) {
                    [weak self] in self?.setPair(ids)
                })
            }
        }
        menu.addItem(.separator())
        for gesture in Gesture.allCases {
            let actions = menu.group(gesture.title + " — " + current[gesture].title)
            for action in Binding.allCases {
                actions.addItem(CommandItem(action.title, checked: current[gesture] == action) { [weak self] in
                    var next = current
                    next.set(gesture, action)
                    let conflicts = Gesture.allCases.filter { $0 != gesture && current[$0] != next[$0] }
                    if !conflicts.isEmpty {
                        let alert = NSAlert()
                        alert.messageText = "Отключить " + conflicts.map(\.title).joined(separator: ", ") + "?"
                        alert.informativeText = "Одиночный и двойной Shift нельзя назначить одновременно."
                        alert.addButton(withTitle: "Переназначить")
                        alert.addButton(withTitle: "Отмена")
                        guard alert.runModal() == .alertFirstButtonReturn else { return }
                    }
                    self?.updateBindings(next)
                })
            }
        }
        menu.addItem(.separator())
        menu.addItem(CommandItem("Вернуть стандартные действия") { [weak self] in self?.updateBindings(Bindings()) })
    }
}

extension AppDelegate {
    private func prepareTools() {
        let tools = status.tools
        tools.removeAllItems()
        tools.addItem(CommandItem("Диагностика…") { [weak self] in self?.diagnostics() })
        let skip = shared.read().skipLongReselection
        tools.addItem(CommandItem("Не выделять повторно текст длиннее 256 символов", checked: skip) { [weak self] in
            UserDefaults.standard.set(!skip, forKey: "skipLongReselection")
            self?.shared.update { $0.skipLongReselection = !skip }
        })
        tools.addItem(CommandItem("Экспорт настроек…") {
            do {
                let data = try JSONEncoder().encode(SettingsArchive(.standard))
                _ = try SettingsArchive.parse(data)
                UserTools.export(data, name: "i18n-switcher.json", type: .json)
            } catch { UserTools.message("Ошибка экспорта", error.localizedDescription) }
        })
        tools.addItem(CommandItem("Импорт настроек…") { [weak self] in
            guard let self, UserTools.importSettings() else { return }
            Exclusions.reload()
            self.appLayouts = Settings.appLayouts
            self.shared.update {
                $0.autoSwitch = Settings.autoSwitch
                $0.midWord = Settings.midWord
                $0.strictField = Settings.strictField
                $0.bindings = Settings.bindings
                $0.skipLongReselection = UserDefaults.standard.bool(forKey: "skipLongReselection")
                $0.manualPair = UserDefaults.standard.stringArray(forKey: "manualPair") ?? []
                $0.appVersion += 1
            }
            NotificationCenter.default.post(name: WordExceptions.changed, object: nil)
            NotificationCenter.default.post(name: Exclusions.changed, object: nil)
            self.applyRule()
        })
        tools.addItem(.separator())
        tools.addItem(CommandItem("Открыть выпуски на GitHub…") {
            NSWorkspace.shared.open(UserTools.releases)
        })
    }

    private func diagnostics() {
        while true {
            let state = shared.read()
            let active = tap != nil && AXIsProcessTrusted()
            let header = "Перехват " + (active ? "активен" : "недоступен") +
                " · защищённый ввод " + (secureInput.blockingApp == nil ? "выключен" : "включён")
            let mode = state.paused ? pause.title : state.appMode.title
            let alert = NSAlert()
            alert.messageText = "i18n-switcher · " + AppVersion.version
            let view = NSTextField(wrappingLabelWithString: [header,
                "\(frontApp?.localizedName ?? "—") · \(inputSources.currentLabel) · \(mode)", "",
                metrics.snapshot(includeOutcome: true)].joined(separator: "\n"))
            view.frame = NSRect(x: 0, y: 0, width: 530, height: 245)
            view.isSelectable = true
            alert.accessoryView = view
            alert.addButton(withTitle: "Закрыть")
            alert.addButton(withTitle: "Проверить")
            alert.addButton(withTitle: "Экспорт сводки…")
            switch alert.runModal() {
            case .alertSecondButtonReturn:
                let layouts = state.layouts
                let ready = layouts.contains { $0.language == .russian } && layouts.contains { $0.language == .english }
                let test = Transforms.convertSelection("ghbdtn", first: .fixtureUS, second: .fixtureRussianPC)
                UserTools.message("Локальная проверка", header + "\nПара RU и EN " + (ready ? "есть" : "не найдена")
                                  + "\nТестовая строка   ghbdtn → " + test + "\n" + Detector.appSummary)
            case .alertThirdButtonReturn:
                let report = AppVersion.summary + "\n" + metrics.snapshot()
                UserTools.export(Data(report.utf8), name: "i18n-diagnostics.txt", type: .plainText)
            default: return
            }
        }
    }
}
