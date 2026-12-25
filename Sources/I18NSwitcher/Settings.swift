import AppKit

enum Settings {
    private static let defaults = UserDefaults.standard

    static func register() {
        defaults.register(defaults: [
            "autoSwitch": true,
            "strictField": true,
            "acceptSynthetic": false,
            "optionTap": true,
            "shiftChord": true,
            "caseHotkey": true,
            "translitHotkey": true,
            "learnFromUndo": true,
            "menuBarStyle": MenuBarStyle.letters.rawValue,
            "layoutPerApp": true,
            "midWord": true,
            "cursorFlag": true,
            "cursorFlagSmall": false,
            "cursorFlagHideTyping": false,
            "cursorFlagEditableOnly": false,
        ])
    }

    enum MenuBarStyle: String, CaseIterable {
        case letters, flag, flagName, icon, hidden

        var title: String {
            switch self {
            case .letters: return "Буквы — EN, RU"
            case .flag: return "Флаг"
            case .flagName: return "Флаг и название раскладки"
            case .icon: return "Значок приложения"
            case .hidden: return "Скрыть"
            }
        }
    }

    static var menuBarStyle: MenuBarStyle {
        get { MenuBarStyle(rawValue: defaults.string(forKey: "menuBarStyle") ?? "") ?? .letters }
        set { defaults.set(newValue.rawValue, forKey: "menuBarStyle") }
    }

    /// Correct a word in the middle, after a few letters, instead of waiting for the space.
    static var midWord: Bool {
        get { defaults.bool(forKey: "midWord") }
        set { defaults.set(newValue, forKey: "midWord") }
    }

    /// Each application gets back the layout it was last used with.
    static var layoutPerApp: Bool {
        get { defaults.bool(forKey: "layoutPerApp") }
        set { defaults.set(newValue, forKey: "layoutPerApp") }
    }

    /// Bundle id → input source id last used in that application.
    static var appLayouts: [String: String] {
        get { defaults.dictionary(forKey: "appLayouts") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "appLayouts") }
    }

    /// Style to return to when the app is opened again after "hide".
    static var menuBarStyleBeforeHide: MenuBarStyle {
        get {
            let style = MenuBarStyle(rawValue: defaults.string(forKey: "menuBarStyleBeforeHide") ?? "") ?? .flag
            return style == .hidden ? .flag : style
        }
        set { defaults.set(newValue.rawValue, forKey: "menuBarStyleBeforeHide") }
    }

    static var cursorIndicator: CursorIndicator.Options {
        get {
            CursorIndicator.Options(enabled: defaults.bool(forKey: "cursorFlag"),
                                    small: defaults.bool(forKey: "cursorFlagSmall"),
                                    hideWhileTyping: defaults.bool(forKey: "cursorFlagHideTyping"),
                                    editableOnly: defaults.bool(forKey: "cursorFlagEditableOnly"))
        }
        set {
            defaults.set(newValue.enabled, forKey: "cursorFlag")
            defaults.set(newValue.small, forKey: "cursorFlagSmall")
            defaults.set(newValue.hideWhileTyping, forKey: "cursorFlagHideTyping")
            defaults.set(newValue.editableOnly, forKey: "cursorFlagEditableOnly")
        }
    }

    static var bindings: Bindings {
        get {
            if let data = defaults.data(forKey: "bindings"),
               let value = try? JSONDecoder().decode(Bindings.self, from: data), value.valid { return value }
            return Bindings(legacy: defaults)
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "bindings") }
    }

    static var learnFromUndo: Bool {
        get { defaults.bool(forKey: "learnFromUndo") }
        set { defaults.set(newValue, forKey: "learnFromUndo") }
    }

    /// Running in the App Sandbox: Accessibility of other apps is closed, fallbacks are used.
    static let sandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil

    static var autoSwitch: Bool {
        get { defaults.bool(forKey: "autoSwitch") }
        set { defaults.set(newValue, forKey: "autoSwitch") }
    }

    /// Correct only when Accessibility confirms an editable text field.
    static var strictField: Bool {
        get { defaults.bool(forKey: "strictField") }
        set { defaults.set(newValue, forKey: "strictField") }
    }

    /// Treat keys posted by other programs as typing (testing, remote control).
    static var acceptSynthetic: Bool {
        get { defaults.bool(forKey: "acceptSynthetic") }
        set { defaults.set(newValue, forKey: "acceptSynthetic") }
    }
}

/// Words never corrected automatically, lower-cased as typed. Main thread only.
/// Manual words are the user's own list (the whole list from before learned words were kept
/// apart). Learned words come from an undone correction (Settings.learnFromUndo); they can be
/// forgotten in one go without touching the manual ones. Both are plain text in the settings.
enum WordExceptions {
    static let changed = Notification.Name("local.i18n-switcher.words")
    /// Tests swap in a suite of their own.
    nonisolated(unsafe) static var defaults = UserDefaults.standard
    static var manual: [String] { WordList().manual }
    static var learned: [String] { WordList().learned }
    static var words: Set<String> { WordList().words }
    static func add(_ word: String) { WordList().add(word) }
    static func learn(_ word: String) { WordList().learn(word) }
    static func remove(_ words: [String]) { WordList().remove(words) }
    static func forgetLearned() { WordList().forgetLearned() }
}

struct WordList {
    var scope = ""
    var defaults = WordExceptions.defaults
    private var manualKey: String { scope.isEmpty ? "wordExceptions" : "manual." + scope }
    private var learnedKey: String { scope.isEmpty ? "learnedWords" : "learned." + scope }

    var manual: [String] { load(manualKey).sorted() }
    /// Learned words that are not also manual.
    var learned: [String] { load(learnedKey).subtracting(load(manualKey)).sorted() }
    /// Everything auto-correction skips.
    var words: Set<String> { load(manualKey).union(load(learnedKey)) }

    /// Adds a word by hand; a learned one becomes manual.
    func add(_ word: String) {
        guard let word = normalized(word) else { return }
        var manual = load(manualKey), learned = load(learnedKey)
        let added = manual.insert(word).inserted
        let moved = learned.remove(word) != nil
        guard added || moved else { return }
        save(manual: manual, learned: learned)
    }

    /// Remembers a word whose correction the user undid, unless it is already listed.
    func learn(_ word: String) {
        guard let word = normalized(word), !load(manualKey).contains(word) else { return }
        var learned = load(learnedKey)
        guard learned.insert(word).inserted else { return }
        save(manual: load(manualKey), learned: learned)
    }

    func remove(_ removed: [String]) {
        save(manual: load(manualKey).subtracting(removed), learned: load(learnedKey).subtracting(removed))
    }

    /// Drops every learned word; the manual list stays.
    func forgetLearned() {
        save(manual: load(manualKey), learned: [])
    }

    private func normalized(_ word: String) -> String? {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return word.isEmpty || word.contains(" ") ? nil : word
    }

    private func load(_ key: String) -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }

    private func save(manual: Set<String>, learned: Set<String>) {
        defaults.set(manual.sorted(), forKey: manualKey)
        if learned.isEmpty {
            defaults.removeObject(forKey: learnedKey)
        } else {
            defaults.set(learned.sorted(), forKey: learnedKey)
        }
        NotificationCenter.default.post(name: WordExceptions.changed, object: nil)
    }
}

/// What i18n-switcher does in an application.
enum AppMode: String, CaseIterable, Sendable {
    case normal
    case manualOnly = "manual"
    case off

    var title: String {
        switch self {
        case .normal: "Работает полностью"
        case .manualOnly: "Только ручное исправление"
        case .off: "Отключено полностью"
        }
    }
}

/// When words are corrected in an application that works fully.
enum CorrectionTiming: String, CaseIterable, Sendable {
    /// As the general setting «Не дожидаясь пробела» says.
    case general
    /// At the space or Enter only, whatever the general setting.
    case boundaryOnly = "boundary"

    var title: String {
        switch self {
        case .general: "Как в общих настройках"
        case .boundaryOnly: "Только на границе слова"
        }
    }
}

/// Per-application rules, edited in the Exclusions window and from the menu. A key ending in
/// "*" matches a bundle id prefix. Main thread only.
enum Exclusions {
    static let changed = Notification.Name("local.i18n-switcher.exclusions")
    /// Tests swap in a suite of their own; the rules are read again from it.
    nonisolated(unsafe) static var defaults = UserDefaults.standard {
        didSet { reload() }
    }
    private static let rulesKey = "appRules"
    private static let gamesKey = "excludeGames"

    /// "Последние слова" takes options and short commands here, whatever the mode.
    static let terminals: [String] = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "com.github.wez.wezterm",
        "net.kovidgoyal.kitty", "io.alacritty", "dev.warp.Warp-Stable", "co.zeit.hyper", "com.raphaelamorim.rio",
    ]

    /// The starting list: automatic correction off, double Shift still works.
    static let builtin: [String] = terminals + [
        // Code editors and IDEs
        "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92",
        "com.sublimetext.4", "dev.zed.Zed", "com.panic.Nova", "com.jetbrains.*", "com.google.android.studio*",
        // Remote desktops and virtual machines
        "com.apple.ScreenSharing", "com.microsoft.rdc.macos", "com.parallels.desktop.console", "com.utmapp.UTM",
        "com.vmware.fusion", "com.philandro.anydesk", "com.teamviewer.TeamViewer", "com.p5sys.jump.mac.viewer",
        // Password managers
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "org.keepassxc.keepassxc",
        "com.apple.Passwords",
    ]

    /// Remote desktops and virtual machines pass key codes, not characters, to the other side.
    static let builtinKeycode: [String] = [
        "com.apple.ScreenSharing", "com.microsoft.rdc.macos", "com.parallels.desktop.console", "com.utmapp.UTM",
        "com.vmware.fusion", "com.philandro.anydesk", "com.teamviewer.TeamViewer", "com.p5sys.jump.mac.viewer",
        "com.citrix.receiver.icaviewer.mac",
    ]
    private static let keycodeKey = "keycodeApps"
    private static let timingKey = "appTimings"

    nonisolated(unsafe) private(set) static var rules: [String: AppMode] = load()
    /// Apps that get text as key presses in the target layout, not as Unicode strings.
    nonisolated(unsafe) private(set) static var keycodeApps: Set<String> = loadKeycodeApps()

    /// When words are corrected, for apps that differ from the general setting. A mode other than
    /// «Работает полностью» comes first: there is no automatic correction to time.
    nonisolated(unsafe) private(set) static var timings: [String: CorrectionTiming] = loadTimings()

    private static func loadKeycodeApps() -> Set<String> {
        Set(defaults.stringArray(forKey: keycodeKey) ?? builtinKeycode)
    }

    private static func loadTimings() -> [String: CorrectionTiming] {
        (defaults.dictionary(forKey: timingKey) as? [String: String] ?? [:]).compactMapValues(CorrectionTiming.init(rawValue:))
    }

    static func reload() {
        rules = load()
        keycodeApps = loadKeycodeApps()
        timings = loadTimings()
        gameCache = [:]
    }

    /// The app's own timing, then the longest prefix entry's, then the general setting.
    static func timing(forKey key: String) -> CorrectionTiming {
        timings[key] ?? prefixTiming(for: key) ?? .general
    }

    static func timing(for app: NSRunningApplication) -> CorrectionTiming {
        app.bundleIdentifier.map(timing(forKey:)) ?? .general
    }

    static func prefixTiming(for id: String) -> CorrectionTiming? {
        guard !id.hasSuffix("*") else { return nil }
        let prefixes = timings.filter { $0.key.hasSuffix("*") && id.hasPrefix(String($0.key.dropLast())) }
        return prefixes.max(by: { $0.key.count < $1.key.count })?.value
    }

    /// Keeps the list short: a choice equal to what applies without an entry drops the entry.
    static func setTiming(_ timing: CorrectionTiming, for key: String) {
        if timing == prefixTiming(for: key) ?? .general {
            timings[key] = nil
        } else {
            timings[key] = timing
        }
        saveTimings()
    }

    private static func saveTimings() {
        defaults.set(timings.mapValues(\.rawValue), forKey: timingKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func setKeycode(_ enabled: Bool, for key: String) {
        if enabled { keycodeApps.insert(key) } else { keycodeApps.remove(key) }
        defaults.set(keycodeApps.sorted(), forKey: keycodeKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func usesKeycodes(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier else { return false }
        return keycodeApps.contains(id)
    }
    nonisolated(unsafe) private static var gameCache: [String: Bool] = [:]

    private static func load() -> [String: AppMode] {
        guard let stored = defaults.dictionary(forKey: rulesKey) as? [String: String] else {
            return Dictionary(uniqueKeysWithValues: builtin.map { ($0, AppMode.manualOnly) })
        }
        return stored.compactMapValues(AppMode.init(rawValue:))
    }

    private static func save() {
        defaults.set(rules.mapValues(\.rawValue), forKey: rulesKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func setMode(_ mode: AppMode, for key: String) {
        rules[key] = mode
        save()
    }

    /// Drops the app's own mode, so a prefix entry or the game category applies again. The
    /// key-code flag and the timing are separate choices and stay.
    static func clearMode(for key: String) {
        guard rules.removeValue(forKey: key) != nil else { return }
        save()
    }

    /// Removes whole rows: the mode, the key-code flag and the timing.
    static func removeRules(_ keys: [String]) {
        for key in keys {
            rules[key] = nil
            keycodeApps.remove(key)
            timings[key] = nil
        }
        defaults.set(keycodeApps.sorted(), forKey: keycodeKey)
        defaults.set(timings.mapValues(\.rawValue), forKey: timingKey)
        save()
    }

    /// Puts back the built-in entries the user removed; changed modes stay.
    static func restoreBuiltin() {
        for key in builtin where rules[key] == nil { rules[key] = .manualOnly }
        keycodeApps.formUnion(builtinKeycode)
        defaults.set(keycodeApps.sorted(), forKey: keycodeKey)
        save()
    }

    static var excludeGames: Bool {
        get { defaults.object(forKey: gamesKey) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: gamesKey)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    static func mode(for app: NSRunningApplication) -> AppMode {
        guard let id = app.bundleIdentifier else { return .normal }
        return rules[id] ?? defaultMode(for: app)
    }

    /// The mode without an entry of its own: a prefix entry, then the game category.
    static func defaultMode(for app: NSRunningApplication) -> AppMode {
        guard let id = app.bundleIdentifier else { return .normal }
        if let mode = prefixMode(for: id) { return mode }
        return excludeGames && isGame(app, id: id) ? .manualOnly : .normal
    }

    /// The mode of the longest prefix entry ("com.jetbrains.*") that covers a bundle id.
    static func prefixMode(for id: String) -> AppMode? {
        guard !id.hasSuffix("*") else { return nil }
        let prefixes = rules.filter { $0.key.hasSuffix("*") && id.hasPrefix(String($0.key.dropLast())) }
        return prefixes.max(by: { $0.key.count < $1.key.count })?.value
    }

    /// Name and icon for a rule key.
    static func display(_ key: String) -> (name: String, detail: String, icon: NSImage?) {
        if key.hasSuffix("*") {
            return ("Все приложения \(key.dropLast())…", key, NSImage(named: NSImage.multipleDocumentsName))
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: key) else {
            return (key, "не установлено", nil)
        }
        let name = FileManager.default.displayName(atPath: url.path)
        return (name.hasSuffix(".app") ? String(name.dropLast(4)) : name, key, NSWorkspace.shared.icon(forFile: url.path))
    }

    /// Games declare an `LSApplicationCategoryType` of public.app-category.*games.
    private static func isGame(_ app: NSRunningApplication, id: String) -> Bool {
        if let cached = gameCache[id] { return cached }
        var game = false
        if let url = app.bundleURL, let info = Bundle(url: url)?.infoDictionary,
           let category = info["LSApplicationCategoryType"] as? String {
            game = category.hasPrefix("public.app-category.") && category.hasSuffix("games")
        }
        gameCache[id] = game
        return game
    }
}
