import AppKit
import I18NCore

/// End-to-end check in a private window: posts key events tagged as test input, lets the
/// event tap correct them and compares the text. Run through scripts/self-test.sh.
/// Every key is posted only while the test window is key, so nothing reaches other apps.
/// Self-test trace: who did what, in order. Off outside the self-test.
final class TraceLog: @unchecked Sendable {
    var enabled = false
    private let lock = NSLock()
    private var lines: [String] = []
    private let start = monotonicNow()

    func add(_ line: @autoclosure () -> String) {
        guard enabled else { return }
        let ms = Double(monotonicNow() &- start) / 1_000_000
        let text = String(format: "%9.1f ", ms) + line()
        lock.lock()
        lines.append(text)
        lock.unlock()
    }

    func take() -> [String] {
        lock.lock()
        defer { lines.removeAll(); lock.unlock() }
        return lines
    }
}

/// The longest wait of a block queued to the main thread while it runs, in milliseconds:
/// a stall there delays the switch of the layout and, in the test, its own typing.
final class MainThreadWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var running = true
    private var worst: Double = 0
    private let done = DispatchSemaphore(value: 0)

    init() {
        Thread.detachNewThread { [self] in
            while lock.withLock({ running }) {
                let start = monotonicNow()
                DispatchQueue.main.sync {}
                let waited = Double(monotonicNow() &- start) / 1_000_000
                lock.withLock { worst = max(worst, waited) }
                Thread.sleep(forTimeInterval: 0.002)
            }
            done.signal()
        }
    }

    func stop() -> Double {
        lock.withLock { running = false }
        done.wait()
        return lock.withLock { worst }
    }
}

final class SelfTest: NSObject {
    static let trace = TraceLog()
    static let tag: Int64 = 0x4931_3854 // "I18T"
    /// Requests from the tap to the main thread, collected instead of acted on. Main thread only.
    static var notices: [TapNotice] = []
    static let reportURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/i18n-switcher/selftest.txt")

    private struct Aborted: Error { let reason: String }
    private enum Field { case text, secure, other }

    private let inputSources: InputSources
    private let shared: SharedState
    private let metrics: Metrics
    private let window: NSWindow
    private let textView: NSTextView
    private let secureField: NSSecureTextField
    /// A second plain field: where the focus goes in the focus scenarios.
    private let otherField: NSTextField
    private let source = CGEventSource(stateID: .privateState)
    private var lines: [String] = []
    private var failures = 0
    private var originalLayout: String?

    init(inputSources: InputSources, shared: SharedState, metrics: Metrics) {
        self.inputSources = inputSources
        self.shared = shared
        self.metrics = metrics
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 260), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.title = "i18n-switcher — самопроверка, не трогайте клавиатуру"
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: NSRect(x: 20, y: 110, width: 480, height: 130))
        textView = NSTextView(frame: scroll.bounds)
        textView.isRichText = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        scroll.documentView = textView
        secureField = NSSecureTextField(frame: NSRect(x: 20, y: 25, width: 480, height: 24))
        otherField = NSTextField(frame: NSRect(x: 20, y: 68, width: 480, height: 24))
        window.contentView?.addSubview(scroll)
        window.contentView?.addSubview(otherField)
        window.contentView?.addSubview(secureField)
        super.init()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.modifierFlags.contains(.command) {
                Self.trace.add("app   keyDown kc=\(event.keyCode) chars=\(event.charactersIgnoringModifiers ?? "-") ⌘")
            }
            return event
        }
    }

    func run(completion: @escaping (Int32) -> Void) {
        originalLayout = inputSources.currentID
        window.center()
        window.level = .floating
        showWindow()

        Thread.detachNewThread { [self] in
            var code: Int32
            do {
                try scenarios()
                code = failures == 0 ? 0 : 1
            } catch let error as Aborted {
                lines.append("ПРЕРВАНО: \(error.reason)")
                lines.append(contentsOf: Self.trace.take().suffix(30).map { "       " + $0 })
                code = 4
            } catch {
                lines.append("ПРЕРВАНО: \(error)")
                code = 4
            }
            lines.insert(code == 0 ? "ИТОГ: OK" : code == 4 ? "ИТОГ: ПРЕРВАНО" : "ИТОГ: ОШИБКИ (\(failures))", at: 0)
            DispatchQueue.main.async { [self] in
                if let originalLayout { inputSources.select(id: originalLayout) }
                window.orderOut(nil)
                var report = lines.joined(separator: "\n")
                if let stats = metrics.report() { report += "\n\n" + stats }
                try? FileManager.default.createDirectory(at: Self.reportURL.deletingLastPathComponent(),
                                                         withIntermediateDirectories: true)
                try? report.write(to: Self.reportURL, atomically: true, encoding: .utf8)
                completion(code)
            }
        }
    }

    /// Set by the app: the cursor indicator's own check and the current layout label.
    var indicatorProbe: (() -> (iBeam: Bool, arrow: Bool, hand: Bool, label: String, layout: String))?
    var indicatorTypingTest: (begin: () -> Bool, end: () -> Bool)?

    private func indicatorTypingCheck() throws {
        guard let test = indicatorTypingTest else { return }
        try prepare(.text, layout: .english)
        let shown = DispatchQueue.main.sync { test.begin() }
        Thread.sleep(forTimeInterval: 0.2)
        try type("a")
        Thread.sleep(forTimeInterval: 0.4)
        let hidden = DispatchQueue.main.sync { test.end() }
        let ok = shown && hidden
        if !ok { failures += 1 }
        lines.append("\(ok ? "OK  " : "FAIL") Флаг у курсора прячется при печати" + (ok ? "" : ": показан=\(shown) спрятан=\(hidden)"))
    }

    private func indicatorCheck() {
        guard let probe = indicatorProbe else { return }
        let state = DispatchQueue.main.sync { probe() }
        let ok = state.iBeam && !state.arrow && !state.hand && state.label == state.layout
        if !ok { failures += 1 }
        lines.append("\(ok ? "OK  " : "FAIL") Флаг у курсора: I-beam распознан, флаг \(state.label) по раскладке"
            + (ok ? "" : ": iBeam=\(state.iBeam) arrow=\(state.arrow) hand=\(state.hand) раскладка \(state.layout)"))
    }

    // MARK: Scenarios

    private func scenarios() throws {
        try bringToFront()
        lines.append("Раскладки: " + inputSources.entries.map(\.id).joined(separator: ", "))
        let others = Self.otherKeyboardTaps()
        lines.append("Другие активные перехватчики клавиш: " + (others.isEmpty ? "нет" : others.joined(separator: ", ")))
        lines.append("")
        // The scenarios below check the space; the middle of a word has its own ones.
        shared.update { $0.midWord = false }

        try check("Автоисправление EN→RU", from: .english, expected: "привет ", layout: .russian) {
            try type("ghbdtn ")
        }
        try check("Автоисправление RU→EN", from: .russian, expected: "good ", layout: .english) {
            try type("пщщв ")
        }
        try check("Заглавная буква", from: .english, expected: "Привет ", layout: .russian) {
            try type("Ghbdtn ")
        }
        try check("Пунктуация и Enter", from: .english, expected: "привет,\n", layout: .russian) {
            try type("ghbdtn,\n")
        }
        try check("Ручная смена раскладки сразу после исправления", from: .english, expected: "привет xyz ",
                  layout: .english) {
            try type("ghbdtn ")
            try waitText("привет ")
            // As ⌃Space or the menu would: the next keys are the user's English, not rewritten.
            DispatchQueue.main.sync { inputSources.select(language: .english) }
            try waitFor(seconds: 1, "раскладка EN не включилась") { self.systemLayout()?.language == .english }
            try type("xyz ")
            Thread.sleep(forTimeInterval: 0.3)
        }
        try check("Известное слово не трогается", from: .english, expected: "hello ", layout: .english) {
            try type("hello ")
        }
        indicatorCheck()
        try indicatorTypingCheck()
        try check("Точка ЙЦУКЕН (клавиша /) в конце слова", from: .english, expected: "года. ", layout: .russian) {
            try type("ujlf/ ")
        }
        try check("Однобуквенное слово перед исправленным EN→RU", from: .english, expected: "в порядке ", layout: .russian) {
            try type("d gjhzlrt ")
        }
        try check("Однобуквенное слово перед исправленным RU→EN", from: .russian, expected: "i think ", layout: .english) {
            try type("ш ерштл ")
        }
        try check("Короткая аббревиатура не трогается", from: .english, expected: "KB ", layout: .english) {
            try type("KB ")
        }
        try check("Shift на пробеле пропускает слово", from: .english, expected: "ghbdtn ", layout: .english) {
            try type("ghbdtn")
            try press(MacKey.space, shift: true)
        }
        try check("⇧⇧ отменяет исправление", from: .english, expected: "ghbdtn ", layout: .english) {
            try type("ghbdtn ")
            _ = try? waitText("привет ")
            try doubleShift()
        }
        try check("⇧⇧ исправляет текущее слово", from: .english, expected: "привет", layout: .russian) {
            try type("ghbdtn")
            try doubleShift()
        }
        try check("⇧⇧ меняет спецсимвол: \" на ЙЦУКЕН → @", from: .russian, expected: "@", layout: .english) {
            try type("\"")
            try doubleShift()
        }
        try check("⇧⇧ меняет слово со знаками: адрес почты", from: .russian, expected: "vasya@mail.ru", layout: .english) {
            try type("мфынф\"ьфшдюкг")
            try doubleShift()
        }
        try symbolsCheck(from: .russian)
        try symbolsCheck(from: .english)
        try check("Возвращённое ⇧⇧ слово не исправляется на пробеле", from: .english, expected: "ghbdtn ",
                  layout: .english) {
            try type("ghbdtn")
            try doubleShift()
            try waitText("привет")
            try doubleShift()
            try waitText("ghbdtn")
            try type(" ")
            Thread.sleep(forTimeInterval: 0.3)
        }
        try check("⇧⇧ без слова переключает раскладку", from: .english, expected: "", layout: .russian) {
            try doubleShift()
        }
        if FocusProbe.disabled {
            lines.append("—    ⇧⇧ после стрелки: в песочнице текст поля не читается, сценарии пропущены")
        } else {
            // The arrow drops the word buffer; ⇧⇧ reads the word before the caret from the field.
            try check("⇧⇧ после стрелки меняет слово перед курсором", from: .russian, expected: "ozon.ru", layout: .english) {
                try type("щящ")
                try waitText("щящ")
                try press(124)
                try doubleShift()
                try waitText("ozo")
                try type("n.ru")
            }
            try check("⇧⇧ после стрелки внутрь слова только переключает", from: .english, expected: "ghbdtn", layout: .russian) {
                try type("ghbdtn")
                try waitText("ghbdtn")
                try press(123)
                try doubleShift()
            }
        }
        try check("⇧⇧ меняет выделенный текст", from: .english, expected: "привет мир", layout: .russian) {
            try select("ghbdtn vbh")
            try doubleShift()
        }
        try check("Повторный ⇧⇧ возвращает выделенный текст", from: .english, expected: "ghbdtn vbh",
                  layout: .english) {
            try select("ghbdtn vbh")
            try doubleShift()
            try waitText("привет мир")
            let selected = DispatchQueue.main.sync { textView.selectedRange().length }
            Self.trace.add("test  выделено после замены: \(selected)")
            try doubleShift()
        }
        try customGestures()
        try gestureScenarios()
        try selectionScenarios()
        try clipboardScenarios()
        try keycodeScenarios()
        try midWordScenarios()
        try deadKeyScenarios()
        try focusScenarios()
        setMode(.manualOnly)
        try check("Без автоисправления: слово не трогается", from: .english, expected: "ghbdtn ", layout: .english) {
            try type("ghbdtn ")
            Thread.sleep(forTimeInterval: 0.3)
        }
        try check("Без автоисправления: ⇧⇧ работает", from: .english, expected: "привет", layout: .russian) {
            try type("ghbdtn")
            try doubleShift()
        }
        try check("Без автоисправления: ⇧⇧ после пробела", from: .english, expected: "привет ", layout: .russian) {
            try type("ghbdtn ")
            try doubleShift()
        }
        try check("Без автоисправления: ⇧⇧, отмена, пробел, ⇧⇧", from: .english, expected: "привет ",
                  layout: .russian) {
            try type("ghbdtn")
            try doubleShift()
            try waitText("привет")
            try doubleShift()
            try waitText("ghbdtn")
            try type(" ")
            try doubleShift()
        }
        setMode(.off)
        try check("Отключено: ⇧⇧ не работает", from: .english, expected: "ghbdtn", layout: .english) {
            try type("ghbdtn")
            try doubleShift()
            Thread.sleep(forTimeInterval: 0.3)
        }
        setMode(.normal)
        try check("Поле пароля не трогается", from: .english, field: .secure, expected: "ghbdtn ", layout: .english) {
            try type("ghbdtn ")
            Thread.sleep(forTimeInterval: 0.3)
        }

        lines.append("")
        try burst(name: "Быстрый набор без пауз", rounds: 100, delay: 0)
        try burst(name: "Быстрый набор, 8 мс между клавишами", rounds: 30, delay: 0.008)
        shared.update { $0.keycodeTyping = true }
        try burst(name: "Быстрый набор кодами клавиш", rounds: 30, delay: 0)
        shared.update { $0.keycodeTyping = false }
        shared.update { $0.midWord = true }
        try burst(name: "Быстрый набор без пауз, исправление посреди слова", rounds: 100, delay: 0)
        try burst(name: "Быстрый набор, 8 мс, исправление посреди слова", rounds: 30, delay: 0.008)
        shared.update { $0.keycodeTyping = true }
        try burst(name: "Быстрый набор кодами клавиш, исправление посреди слова", rounds: 30, delay: 0)
        shared.update {
            $0.keycodeTyping = false
            $0.midWord = false
        }
        lines.append("")
        try emojiCheck()
    }

    /// The menu item: ⌃⌘Space reaches the frontmost app (here the test window, whose Edit menu has
    /// Emoji & Symbols as every app's has) and the palette opens. Last, because the picker takes the focus.
    private func emojiCheck() throws {
        try prepare(.text, layout: .english)
        let before = KeyboardTools.emojiWindowCount()
        DispatchQueue.main.sync { KeyboardTools.showEmoji(after: 0.05) }
        let opened = (try? waitFor(seconds: 3, "") { KeyboardTools.emojiWindowCount() > before }) != nil
        if !opened { failures += 1 }
        lines.append("\(opened ? "OK  " : "FAIL") Меню → «Эмодзи и символы»: панель открылась в активном приложении")
        guard opened else { return }
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: MacKey.escape, keyDown: down) else { continue }
            event.setIntegerValueField(.eventSourceUserData, value: Self.tag << 32)
            event.post(tap: .cghidEventTap)
        }
        _ = try? waitFor(seconds: 1, "") { KeyboardTools.emojiWindowCount() <= before }
    }

    /// Correction after a few letters, before the space.
    private func midWordScenarios() throws {
        shared.update { $0.midWord = true }
        defer { shared.update { $0.midWord = false } }
        try check("Посреди слова: EN→RU до пробела", from: .english, expected: "привет", layout: .russian) {
            try type("ghbdtn")
        }
        try check("Посреди слова: RU→EN до пробела", from: .russian, expected: "hello", layout: .english) {
            try type("руддщ")
        }
        try check("Посреди слова: пробел после исправленного слова", from: .english, expected: "привет мир ",
                  layout: .russian) {
            try type("ghbdtn vbh ")
        }
        try check("Посреди слова: однобуквенное слово перед ним", from: .english, expected: "в порядке ",
                  layout: .russian) {
            try type("d gjhzlrt ")
        }
        try check("Посреди слова: известные слова не трогаются", from: .english, expected: "hello kubectl nginx ",
                  layout: .english) {
            try type("hello kubectl nginx ")
            Thread.sleep(forTimeInterval: 0.3)
        }
        try check("Посреди слова: ⇧⇧ до пробела возвращает как набрано", from: .english, expected: "ghbdtn ",
                  layout: .english) {
            try type("ghbdt")
            try waitText("приве")
            try doubleShift()
            try waitText("ghbdt")
            try type("n ")
            Thread.sleep(forTimeInterval: 0.3)
        }
        try check("Посреди слова: ⇧⇧ после пробела отменяет", from: .english, expected: "ghbdtn ", layout: .english) {
            try type("ghbdtn ")
            _ = try? waitText("привет ")
            try doubleShift()
        }
        try check("Посреди слова: имя файла возвращается на границе", from: .english, expected: "rkfcnth.exe ",
                  layout: .english) {
            try type("rkfcnth.exe ")
            Thread.sleep(forTimeInterval: 0.3)
        }
        // An app set to «Только на границе слова»: nothing happens before the space, so ⇧⇧ converts
        // the start typed so far instead of undoing a switch.
        do {
            shared.update { $0.boundaryOnly = true }
            defer { shared.update { $0.boundaryOnly = false } }
            try check("Только на границе слова: до пробела не исправляется", from: .english, expected: "кластер ",
                      layout: .russian) {
                try type("rkfcn")
                Thread.sleep(forTimeInterval: 0.3)
                try doubleShift()
                try waitText("класт")
                try type("ер ") // the layout is Russian now: the T and H keys
                Thread.sleep(forTimeInterval: 0.3)
            }
        }
        shared.update { state in
            state.wordExceptions = ["ghbdtn"]
            state.exceptionsVersion += 1
        }
        try check("Посреди слова: слово-исключение не трогается", from: .english, expected: "ghbdtn ",
                  layout: .english) {
            try type("ghbdtn ")
            Thread.sleep(forTimeInterval: 0.3)
        }
        shared.update { state in
            state.wordExceptions = []
            state.exceptionsVersion += 1
        }
    }

    /// ⌃⌥C and ⌃⌥T on the selection; the layout stays.
    private func selectionScenarios() throws {
        try check("⌃⌥C: «пРИВЕТ» → «Привет»", from: .russian, expected: "Привет", layout: .russian) {
            try select("пРИВЕТ")
            try controlOption(MacKey.c)
        }
        try check("Повторный ⌃⌥C: строчные → Как в предложении → ПРОПИСНЫЕ", from: .english,
                  expected: "HELLO. WORLD", layout: .english) {
            try select("hello. world")
            try controlOption(MacKey.c)
            try waitText("Hello. World")
            try controlOption(MacKey.c)
        }
        try check("⌃⌥T: «privet kak dela» → «привет как дела»", from: .english, expected: "привет как дела",
                  layout: .english) {
            try select("privet kak dela")
            try controlOption(MacKey.t)
        }
        try check("Повторный ⌃⌥T возвращает латиницу", from: .english, expected: "Privet, mir!", layout: .english) {
            try select("Privet, mir!")
            try controlOption(MacKey.t)
            try waitText("Привет, мир!")
            try controlOption(MacKey.t)
        }
        try check("⌃⌥C без выделения ничего не печатает", from: .english, expected: "ab", layout: .english) {
            try type("ab")
            try controlOption(MacKey.c)
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    /// Control and Option held, a key pressed, both released, as a person types ⌃⌥C.
    private func controlOption(_ key: UInt16) throws {
        try modifier(59, flags: [.maskControl], down: true)
        try modifier(58, flags: [.maskControl, .maskAlternate], down: true)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { continue }
            event.flags = [.maskControl, .maskAlternate]
            event.setIntegerValueField(.eventSourceUserData, value: Self.tag << 32)
            event.post(tap: .cghidEventTap)
        }
        Thread.sleep(forTimeInterval: 0.04)
        try modifier(58, flags: [.maskControl], down: false)
        try modifier(59, flags: [], down: false)
    }

    private func customGestures() throws {
        let saved = shared.read()
        shared.update {
            $0.bindings.set(.option, .toggle)
            $0.bindings.set(.p, .phrase)
            $0.autoSwitch = false
            $0.appVersion += 1
        }
        defer {
            shared.update {
                $0.bindings = saved.bindings
                $0.appVersion += 1
                $0.autoSwitch = saved.autoSwitch
            }
        }
        try check("Одиночный ⌥ только меняет язык", from: .english, expected: "ghbdtn", layout: .russian) {
            try type("ghbdtn")
            try optionTap()
        }
        try check("⌃⌥P исправляет три последних слова", from: .english, expected: "привет как дела", layout: .russian) {
            try type("ghbdtn rfr ltkf")
            try waitText("ghbdtn rfr ltkf")
            try controlOption(35)
        }
        try check("⌃⌥P после пробела, слова с б и ю", from: .english, expected: "добрый день, юла ", layout: .russian) {
            try type("lj,hsq ltym? .kf ")
            try waitText("lj,hsq ltym? .kf ")
            try controlOption(35)
        }
        try check("⌃⌥P не трогает английское слово перед фразой", from: .english, expected: "hello привет как", layout: .russian) {
            try type("hello ghbdtn rfr")
            try waitText("hello ghbdtn rfr")
            try controlOption(35)
        }
    }

    /// Single Option, both Shifts, word exceptions and learning from an undo.
    private func gestureScenarios() throws {
        try check("⌥ исправляет текущее слово", from: .english, expected: "привет", layout: .russian) {
            try type("ghbdtn")
            try optionTap()
        }
        try check("⌥ меняет выделенный текст", from: .english, expected: "привет мир", layout: .russian) {
            try select("ghbdtn vbh")
            try optionTap()
        }
        try check("⌥ в сочетании (⌥+клавиша) не срабатывает", from: .english, expected: "ghbdtn", layout: .english) {
            try type("ghbdtn")
            try optionTap(withKey: 0x7B)
            Thread.sleep(forTimeInterval: 0.3)
        }
        clearNotices()
        try check("Левый + правый ⇧ не считается ⇧⇧", from: .english, expected: "ghbdtn", layout: .english) {
            try type("ghbdtn")
            try shiftChord()
            Thread.sleep(forTimeInterval: 0.3)
        }
        expectNotice("Левый + правый ⇧ переключает автоисправление") {
            if case .toggleAutoSwitch = $0 { return true }
            return false
        }

        shared.update { state in
            state.wordExceptions = ["ghbdtn"]
            state.exceptionsVersion += 1
        }
        try check("Слово-исключение не исправляется", from: .english, expected: "Ghbdtn ", layout: .english) {
            try type("Ghbdtn ")
            Thread.sleep(forTimeInterval: 0.3)
        }
        try check("Слово-исключение: ⇧⇧ работает", from: .english, expected: "привет", layout: .russian) {
            try type("ghbdtn")
            try doubleShift()
        }
        shared.update { state in
            state.wordExceptions = []
            state.exceptionsVersion += 1
        }
        clearNotices()
        try check("Отмена исправления ⇧⇧", from: .english, expected: "ghbdtn, ", layout: .english) {
            try type("ghbdtn, ")
            _ = try? waitText("привет, ")
            try doubleShift()
        }
        expectNotice("Отменённое слово запоминается без пунктуации") {
            if case .rejected("ghbdtn", _) = $0 { return true }
            return false
        }
    }

    /// Text typed as key presses in the target layout, as for remote desktops and VMs.
    private func keycodeScenarios() throws {
        shared.update { $0.keycodeTyping = true }
        defer { shared.update { $0.keycodeTyping = false } }
        try check("Коды клавиш: автоисправление EN→RU", from: .english, expected: "Привет, ", layout: .russian) {
            try type("Ghbdtn, ")
        }
        try check("Коды клавиш: автоисправление RU→EN", from: .russian, expected: "good ", layout: .english) {
            try type("пщщв ")
        }
        try check("Коды клавиш: ⇧⇧ меняет выделенный текст", from: .english, expected: "привет мир", layout: .russian) {
            try select("ghbdtn vbh")
            try doubleShift()
        }
    }

    private func clearNotices() {
        DispatchQueue.main.sync { Self.notices.removeAll() }
    }

    private func expectNotice(_ name: String, _ matches: @escaping (TapNotice) -> Bool) {
        let deadline = Date().addingTimeInterval(1)
        var found = false
        while !found && Date() < deadline {
            found = DispatchQueue.main.sync { Self.notices.contains(where: matches) }
            if !found { Thread.sleep(forTimeInterval: 0.01) }
        }
        let seen = DispatchQueue.main.sync { Self.notices.map { "\($0)" }.joined(separator: ", ") }
        if !found { failures += 1 }
        lines.append("\(found ? "OK  " : "FAIL") \(name)" + (found ? "" : ": запросы \(seen.isEmpty ? "нет" : seen)"))
    }

    /// "ghbdtn rfr ltkf " typed as one burst: the keys after the first space must land in
    /// the new layout, in order, with nothing lost.
    private func burst(name: String, rounds: Int, delay: TimeInterval) throws {
        let expected = "привет как дела "
        // No tracing here: it would slow the tap and spoil the timings.
        Self.trace.enabled = false
        defer { Self.trace.enabled = true }
        var failed = 0
        var samples: [String] = []
        var durations: [Double] = []
        var slow: [String] = []
        for round in 1...rounds {
            try prepare(.text, layout: .english)
            var callsBefore = 0
            metrics.update { callsBefore = $0.switchCallCount }
            let watchdog = MainThreadWatchdog()
            let started = Date()
            try type("ghbdtn rfr ltkf ", delay: delay)
            let typed = Date()
            let ok = (try? waitText(expected, timeout: 1.5)) != nil
            let stall = watchdog.stop()
            if ok {
                let duration = Date().timeIntervalSince(started) * 1000
                durations.append(duration)
                let waited = Date().timeIntervalSince(typed) * 1000
                if waited > 50 && slow.count < 5 {
                    var calls: [UInt64] = []
                    metrics.update { calls = Array($0.switchCalls.suffix(min($0.switchCallCount - callsBefore, $0.switchCalls.count))) }
                    let longest = Double(calls.max() ?? 0) / 1_000_000
                    slow.append(String(format: "раунд %d: %.0f мс, из них набор %.0f, ожидание текста %.0f; "
                        + "главный поток не отвечал до %.0f мс, смена раскладки (%d) держала его до %.0f мс", round,
                        duration, typed.timeIntervalSince(started) * 1000, waited, stall, calls.count, longest))
                }
            } else {
                failed += 1
                let actual = text()
                if samples.count < 5 && !samples.contains(actual) { samples.append(actual) }
            }
        }
        failures += failed
        durations.sort()
        let median = durations.isEmpty ? 0 : durations[durations.count / 2]
        let worst = durations.last ?? 0
        lines.append("\(failed == 0 ? "OK  " : "FAIL") \(name): \(rounds - failed)/\(rounds) верно, " +
                     String(format: "до готового текста медиана %.1f мс, максимум %.1f мс", median, worst))
        for sample in samples { lines.append("       получено: \(sample.debugDescription)") }
        for line in slow { lines.append("       " + line) }
    }

    /// Every key whose character differs between the two layouts (plain and with Shift), typed alone
    /// in `from`, must turn into the other layout's character on ⇧⇧.
    private func symbolsCheck(from: Language) throws {
        let name = "⇧⇧ все знаки \(from.shortName)→\(from.opposite.shortName)"
        let layouts: (KeyLayout, KeyLayout)? = DispatchQueue.main.sync {
            guard let source = inputSources.entries.first(where: { $0.layout.language == from })?.layout,
                  let target = inputSources.entries.first(where: { $0.layout.language == from.opposite })?.layout
            else { return nil }
            return (source, target)
        }
        guard let (source, target) = layouts else {
            failures += 1
            lines.append("FAIL \(name): нет пары раскладок")
            return
        }
        let pairs = KeyLayout.symbolPairs(from: source, to: target)
        try prepare(.text, layout: from)
        var failed: [String] = []
        for pair in pairs {
            if currentLanguage() != from {
                DispatchQueue.main.sync { inputSources.select(language: from) }
                try waitFor(seconds: 1, "раскладка \(from.shortName) не включилась") { self.currentLanguage() == from }
            }
            // Right arrow: each key is a token of its own.
            try press(124)
            let before = text()
            try press(pair.stroke.keyCode, shift: pair.stroke.shift)
            let typed = (try? waitFor(seconds: 0.5, "") { self.text() == before + String(pair.source) }) != nil
            try doubleShift()
            let converted = typed && (try? waitFor(seconds: 1, "") { self.text() == before + String(pair.target) }) != nil
            if !converted {
                let got = String(text().dropFirst(before.count))
                failed.append("\(pair.source)→\(pair.target) (получено \(got.debugDescription))")
                try prepare(.text, layout: from)
            }
        }
        if !failed.isEmpty { failures += 1 }
        lines.append("\(failed.isEmpty ? "OK  " : "FAIL") \(name): \(pairs.count - failed.count)/\(pairs.count)")
        lines.append("       " + pairs.map { "\($0.source)→\($0.target)" }.joined(separator: " "))
        if !failed.isEmpty { lines.append("       не вышло: " + failed.joined(separator: ", ")) }
    }

    private func check(_ name: String, from layout: Language, field: Field = .text, expected: String,
                       layout expectedLayout: Language, body: () throws -> Void) throws {
        try prepare(field, layout: layout)
        _ = Self.trace.take()
        try body()
        let textOK = (try? waitText(expected, field: field)) != nil
        let actualLayout = currentLanguage()
        let layoutOK = (try? waitFor(seconds: 1, "") { self.currentLanguage() == expectedLayout }) != nil
        let ok = textOK && layoutOK
        if !ok { failures += 1 }
        var line = "\(ok ? "OK  " : "FAIL") \(name)"
        if !textOK { line += ": ожидалось \(expected.debugDescription), получено \(text(field).debugDescription)" }
        if !layoutOK { line += ": раскладка \(actualLayout?.shortName ?? "?") вместо \(expectedLayout.shortName)" }
        lines.append(line)
        let trace = Self.trace.take()
        if !ok { lines.append(contentsOf: trace.map { "       " + $0 }) }
    }

    // MARK: Dead keys

    /// U.S. International and the like: "'", "\"" and "`" are dead keys there and "э", "Э", "ё"
    /// on ЙЦУКЕН. Skipped when the English layout has none.
    private func deadKeyScenarios() throws {
        guard let english = inputSources.entries.first(where: { $0.layout.language == .english })?.layout,
              english.isDead(KeyStroke(keyCode: 39, shift: false)) else {
            lines.append("—    Мёртвые клавиши: в английской раскладке их нет, сценарии пропущены")
            return
        }
        try check("Мёртвая клавиша в начале слова", from: .english, expected: "этап ", layout: .russian) {
            try type("'nfg ")
        }
        try check("Мёртвая клавиша с Shift", from: .english, expected: "Этап ", layout: .russian) {
            try type("\"nfg ")
        }
        try check("Мёртвая клавиша перед пробелом", from: .english, expected: "всё ", layout: .russian) {
            try type("dc` ")
        }
        try checkUntouched("Мёртвая клавиша, буква с ударением не трогается", from: .english) {
            try type("'aatrn ")
        }
        shared.update { $0.keycodeTyping = true }
        try check("Коды клавиш: мёртвая клавиша перед пробелом", from: .english, expected: "всё ", layout: .russian) {
            try type("dc` ")
        }
        try check("Коды клавиш: RU→EN с апострофом", from: .russian, expected: "don't ", layout: .english) {
            try type("вщтэе ")
        }
        shared.update { $0.keycodeTyping = false }
        shared.update { $0.midWord = true }
        defer { shared.update { $0.midWord = false } }
        try check("Посреди слова: мёртвая клавиша перед переключением", from: .english, expected: "поэт ", layout: .russian) {
            try type("gj'n ")
        }
        try check("Посреди слова: запятая с английской клавиши", from: .english, expected: "привет, ", layout: .russian) {
            try type("ghbdtn, ")
        }
    }

    /// For input the test cannot reproduce in its field: its keys carry their own characters, so
    /// the field does not compose a dead key with the next one ("á"). The tap must not replace
    /// anything or switch the layout.
    private func checkUntouched(_ name: String, from layout: Language, body: () throws -> Void) throws {
        try prepare(.text, layout: layout)
        _ = Self.trace.take()
        try body()
        Thread.sleep(forTimeInterval: 0.3)
        let trace = Self.trace.take()
        let applied = trace.contains { $0.contains("tap   apply") }
        let actualLayout = currentLanguage()
        let ok = !applied && actualLayout == layout
        if !ok { failures += 1 }
        var line = "\(ok ? "OK  " : "FAIL") \(name)"
        if applied { line += ": была замена" }
        if actualLayout != layout { line += ": раскладка \(actualLayout?.shortName ?? "?") вместо \(layout.shortName)" }
        lines.append(line)
        if !ok { lines.append(contentsOf: trace.map { "       " + $0 }) }
    }

    // MARK: Focus

    /// The focus moves after a word: by a click into another field, or to another app and back.
    /// The word stays where it was typed, and the new field gets neither a Backspace nor the text
    /// of a replacement begun in the old one.
    private func focusScenarios() throws {
        try focusCheck("Щелчок в другое поле: слово из прежнего не исправляется", old: ["ghbdtn"], new: "abc ",
                       layout: .english) {
            try type("ghbdtn")
            try click(otherField)
            try type(" ")
        }
        try focusCheck("Щелчок в другое поле: ⇧⇧ не трогает прежнее слово", old: ["ghbdtn"], new: "abc",
                       layout: .russian) {
            try type("ghbdtn")
            try click(otherField)
            try doubleShift()
        }
        try focusCheck("После щелчка и End ⇧⇧ не изменяет другое поле", old: ["abc"], new: "abc",
                       layout: .russian) {
            try type("abc")
            try click(otherField)
            try press(MacKey.end)
            try doubleShift()
        }
        try focusCheck("Другое приложение и обратно: слово не продолжается", old: ["ghbdtn "], new: "abc",
                       layout: .english) {
            try type("ghbdtn")
            try visitFinder()
            try type(" ")
        }
        try clickRace("Щелчок сразу после исправляющего пробела", keycodes: false)
        try clickRace("Щелчок сразу после исправляющего пробела, коды клавиш", keycodes: true)
    }

    /// The old field ends with one of `old`, the other field (it starts with "abc") with `new`.
    private func focusCheck(_ name: String, old allowed: [String], new expected: String, layout expectedLayout: Language,
                            body: () throws -> Void) throws {
        try prepare(.text, layout: .english)
        DispatchQueue.main.sync { otherField.stringValue = "abc" }
        _ = Self.trace.take()
        try body()
        Thread.sleep(forTimeInterval: 0.3)
        let oldOK = (try? waitFor(seconds: 1, "") { allowed.contains(self.text()) }) != nil
        let newOK = text(.other) == expected
        let layoutOK = (try? waitFor(seconds: 1, "") { self.currentLanguage() == expectedLayout }) != nil
        let ok = oldOK && newOK && layoutOK
        if !ok { failures += 1 }
        var line = "\(ok ? "OK  " : "FAIL") \(name)"
        if !oldOK { line += ": в прежнем поле \(text().debugDescription)" }
        if !newOK { line += ": в новом поле \(text(.other).debugDescription) вместо \(expected.debugDescription)" }
        if !layoutOK { line += ": раскладка \(currentLanguage()?.shortName ?? "?") вместо \(expectedLayout.shortName)" }
        lines.append(line)
        let trace = Self.trace.take()
        if !ok { lines.append(contentsOf: trace.map { "       " + $0 }) }
    }

    /// A click lands while the correction of the word before is on its way, at several delays
    /// after the space. The replacement finishes in the old field or not at all; the new field
    /// keeps "abc".
    private func clickRace(_ name: String, keycodes: Bool) throws {
        shared.update { $0.keycodeTyping = keycodes }
        defer { shared.update { $0.keycodeTyping = false } }
        let delays: [TimeInterval] = [0, 0, 0, 0.0005, 0.001, 0.002, 0.004, 0.008, 0.016, 0.03]
        var outcomes: [String: Int] = [:]
        var wrong: [String] = []
        for delay in delays {
            try prepare(.text, layout: .english)
            DispatchQueue.main.sync { otherField.stringValue = "abc" }
            _ = Self.trace.take()
            try type("ghbdtn")
            try press(MacKey.space)
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            try click(otherField, waitForFocus: false)
            Thread.sleep(forTimeInterval: 0.4)
            let old = text(), new = text(.other)
            outcomes[old, default: 0] += 1
            if new != "abc" || !["привет ", "ghbdtn ", "ghbdtn"].contains(old) {
                wrong.append("\(Int(delay * 1_000_000)) мкс: прежнее \(old.debugDescription), новое \(new.debugDescription)")
                if wrong.count == 1 { lines.append(contentsOf: Self.trace.take().suffix(40).map { "       " + $0 }) }
            }
        }
        let ok = wrong.isEmpty
        if !ok { failures += 1 }
        let seen = outcomes.sorted { $0.value > $1.value }.map { "\($0.key.debugDescription) \($0.value)" }
            .joined(separator: ", ")
        lines.append("\(ok ? "OK  " : "FAIL") \(name): \(delays.count - wrong.count)/\(delays.count), "
            + "в прежнем поле \(seen)" + (ok ? "" : "; " + wrong.joined(separator: "; ")))
    }

    /// A left click in the middle of `view`, through the event stream as a mouse would send it.
    private func click(_ view: NSView, waitForFocus: Bool = true) throws {
        try ensureFocus()
        let point: CGPoint = DispatchQueue.main.sync {
            let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
            let top = NSScreen.screens.first?.frame.maxY ?? rect.maxY
            return CGPoint(x: rect.midX, y: top - rect.midY)
        }
        Self.trace.add("test  click \(Int(point.x)),\(Int(point.y))")
        for kind in [CGEventType.leftMouseDown, .leftMouseUp] {
            guard let event = CGEvent(mouseEventSource: source, mouseType: kind, mouseCursorPosition: point,
                                      mouseButton: .left) else { continue }
            event.setIntegerValueField(.eventSourceUserData, value: Self.tag << 32)
            event.post(tap: .cghidEventTap)
        }
        guard waitForFocus else { return }
        try waitFor(seconds: 1, "щелчок не перевёл фокус в другое поле") {
            DispatchQueue.main.sync { self.otherField.currentEditor() != nil }
        }
        Thread.sleep(forTimeInterval: 0.05)
    }

    /// Finder comes to the front, then the test window again; nothing is typed in Finder.
    private func visitFinder() throws {
        let finder = DispatchQueue.main.sync {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        }
        guard let finder else { throw Aborted(reason: "Finder не запущен") }
        func finderIsActive() -> Bool {
            DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication?.processIdentifier == finder.processIdentifier }
        }
        // The active app hands over the activation; the sandbox has no Accessibility for other apps.
        DispatchQueue.main.sync {
            if #available(macOS 14, *) {
                NSApp.yieldActivation(to: finder)
                _ = finder.activate(from: .current, options: [])
            } else {
                _ = finder.activate(options: [])
            }
        }
        if (try? waitFor(seconds: 1, "") { finderIsActive() }) == nil {
            let element = AXUIElementCreateApplication(finder.processIdentifier)
            AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            try waitFor(seconds: 2, "Finder не стал активным") { finderIsActive() }
        }
        Thread.sleep(forTimeInterval: 0.1)
        try bringToFront()
        Thread.sleep(forTimeInterval: 0.1)
    }

    // MARK: Input

    private func prepare(_ field: Field, layout: Language) throws {
        DispatchQueue.main.sync {
            textView.string = ""
            secureField.stringValue = ""
            otherField.stringValue = ""
            window.makeFirstResponder(field == .text ? textView : field == .secure ? secureField : otherField)
        }
        DispatchQueue.main.sync { inputSources.select(language: layout) }
        try waitFor(seconds: 1, "раскладка \(layout.shortName) не включилась") { self.currentLanguage() == layout }
        // Right arrow resets the word context in the tap, as moving the caret would.
        try press(124)
        Thread.sleep(forTimeInterval: 0.05)
    }

    /// Types the physical keys of `text` in the current layout; later keys keep their key codes
    /// even if a correction switches the layout, as a person's fingers would.
    private func type(_ text: String, delay: TimeInterval = 0.03) throws {
        guard let layout = currentLayout() else { throw Aborted(reason: "нет текущей раскладки") }
        var strokes: [KeyStroke] = []
        for scalar in text.unicodeScalars {
            if scalar == "\n" {
                strokes.append(KeyStroke(keyCode: MacKey.returnKey, shift: false))
            } else if let stroke = layout.stroke(for: scalar) ?? layout.deadStroke(for: scalar) {
                strokes.append(stroke)
            } else {
                throw Aborted(reason: "в раскладке \(layout.id) нет клавиши для «\(scalar)»")
            }
        }
        for stroke in strokes {
            try press(stroke.keyCode, shift: stroke.shift)
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        }
    }

    private func press(_ keyCode: UInt16, shift: Bool = false) throws {
        try ensureFocus()
        // Characters come from the layout the system has reported, as the window server would produce
        // them: right after the tap switches, still the previous one.
        let value = systemLayout()?.scalarValue(KeyStroke(keyCode: keyCode, shift: shift)) ?? 0
        Self.trace.add("test  press kc=\(keyCode)\(shift ? "⇧" : "") ch=\(Self.show(value)) shared=\(currentLanguage()?.shortName ?? "?")")
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { continue }
            event.flags = shift ? .maskShift : []
            if value != 0 && value <= 0xFFFF {
                var character = UniChar(value)
                event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &character)
            }
            event.setIntegerValueField(.eventSourceUserData, value: Self.tag << 32)
            event.post(tap: .cghidEventTap)
        }
    }

    private func doubleShift() throws {
        for _ in 0..<2 {
            for down in [true, false] {
                try ensureFocus()
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 56, keyDown: down) else { continue }
                event.type = .flagsChanged
                event.flags = down ? .maskShift : []
                event.setIntegerValueField(.eventSourceUserData, value: Self.tag << 32)
                event.post(tap: .cghidEventTap)
                Thread.sleep(forTimeInterval: 0.04)
            }
            Thread.sleep(forTimeInterval: 0.06)
        }
    }

    /// Option pressed and released alone, or with a key in between (a ⌥ shortcut).
    private func optionTap(withKey key: UInt16? = nil) throws {
        try modifier(58, flags: [.maskAlternate], down: true)
        if let key {
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { continue }
                event.flags = .maskAlternate
                event.setIntegerValueField(.eventSourceUserData, value: Self.tag << 32)
                event.post(tap: .cghidEventTap)
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        try modifier(58, flags: [], down: false)
    }

    /// Left Shift, right Shift, both released.
    private func shiftChord() throws {
        let left = CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x02)
        let both = CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x06)
        let right = CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x04)
        try modifier(56, flags: left, down: true)
        try modifier(60, flags: both, down: true)
        try modifier(56, flags: right, down: false)
        try modifier(60, flags: [], down: false)
    }

    private func modifier(_ keyCode: UInt16, flags: CGEventFlags, down: Bool) throws {
        try ensureFocus()
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { return }
        event.type = .flagsChanged
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: Self.tag << 32)
        event.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.04)
    }

    // MARK: Helpers

    private func showWindow() {
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
    }

    /// Cooperative activation (macOS 14+) may refuse a request from an app the user did not
    /// click; the accessibility "frontmost" attribute is honoured for a trusted process. It is
    /// set from this thread: an AX call to our own app from the main thread would wait on itself.
    private func bringToFront() throws {
        let me = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        for _ in 0..<6 {
            DispatchQueue.main.sync { showWindow() }
            if isFocused() { return }
            AXUIElementSetAttributeValue(me, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            DispatchQueue.main.sync { showWindow() }
            if (try? waitFor(seconds: 0.5, "") { self.isFocused() }) != nil { return }
        }
        let front = DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?" }
        throw Aborted(reason: "окно теста не получило фокус (активно приложение \(front))")
    }

    private func isFocused() -> Bool {
        DispatchQueue.main.sync { NSApp.isActive && window.isKeyWindow }
    }

    private func ensureFocus() throws {
        guard !isFocused() else { return }
        let front = DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?" }
        throw Aborted(reason: "окно теста потеряло фокус (активно \(front)), ввод остановлен")
    }

    private func text(_ field: Field = .text) -> String {
        DispatchQueue.main.sync {
            switch field {
            case .text: textView.string
            case .secure: secureField.stringValue
            case .other: otherField.stringValue
            }
        }
    }

    @discardableResult
    private func waitText(_ expected: String, field: Field = .text, timeout: TimeInterval = 1.5) throws -> Bool {
        try waitFor(seconds: timeout, "текст не совпал") { self.text(field) == expected }
        return true
    }

    private func waitFor(seconds: TimeInterval, _ reason: String, _ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.005)
        }
        if condition() { return }
        throw Aborted(reason: reason)
    }

    private func currentLayout() -> KeyLayout? {
        let state = shared.read()
        guard let index = state.current, index < state.layouts.count else { return nil }
        return state.layouts[index]
    }

    private func currentLanguage() -> Language? { currentLayout()?.language }

    /// The layout the system last reported, not the one the tap has just asked for.
    private func systemLayout() -> KeyLayout? {
        let state = shared.read()
        guard let index = state.systemCurrent, index < state.layouts.count else { return nil }
        return state.layouts[index]
    }

    /// The path for apps that hide the selection from Accessibility (Sublime Text). The user's
    /// clipboard is saved before and put back after.
    private func clipboardScenarios() throws {
        let marker = "i18n-switcher: буфер до проверки \(UUID().uuidString)"
        guard let users = DispatchQueue.main.sync(execute: { () -> Clipboard.Saved? in
            let board = NSPasteboard.general
            guard let saved = Clipboard.save(board), board.changeCount == saved.version else { return nil }
            let own = board.clearContents()
            guard board.changeCount == own, board.setString(marker, forType: .string) else { return nil }
            return saved
        }) else { throw Aborted(reason: "не удалось сохранить буфер до проверки") }
        FocusProbe.forceClipboard = true
        defer {
            FocusProbe.forceClipboard = false
            let restored = DispatchQueue.main.sync {
                let board = NSPasteboard.general
                let version = board.changeCount
                return board.string(forType: .string) == marker &&
                    Clipboard.restore(users, to: board, replacing: version)
            }
            if !restored {
                failures += 1
                lines.append("FAIL Буфер обмена изменился или не удалось вернуть исходные данные")
            }
        }
        try check("Буфер обмена: ⇧⇧ меняет выделенный текст", from: .english, expected: "привет мир",
                  layout: .russian) {
            try select("ghbdtn vbh")
            try doubleShift()
        }
        try check("Буфер обмена: ⇧⇧ в русской раскладке", from: .russian, expected: "hello world",
                  layout: .english) {
            try select("руддщ цщкдв")
            try doubleShift()
        }
        try check("Буфер обмена: ⇧⇧ без выделения только переключает", from: .english, expected: "",
                  layout: .russian) {
            try doubleShift()
            Thread.sleep(forTimeInterval: 0.4)
        }
        try check("Буфер обмена: ⌃⌥C меняет регистр", from: .english, expected: "Hello World", layout: .english) {
            try select("hELLO wORLD")
            try controlOption(MacKey.c)
        }
        try check("Буфер обмена: ⌃⌥T", from: .russian, expected: "Privet", layout: .russian) {
            try select("Привет")
            try controlOption(MacKey.t)
        }
        try plainPasteScenario(marker: marker)
        try check("Буфер обмена: строка с переводом строки не трогается", from: .english, expected: "ghbdtn\n",
                  layout: .russian) {
            try select("ghbdtn\n")
            try doubleShift()
            Thread.sleep(forTimeInterval: 0.4)
        }
        let kept = DispatchQueue.main.sync { NSPasteboard.general.string(forType: .string) } == marker
        if !kept { failures += 1 }
        lines.append("\(kept ? "OK  " : "FAIL") Буфер обмена: содержимое восстановлено")
    }

    /// ⌃⌥V into a rich text view: the text comes without its bold font, and the clipboard gets its
    /// formats back. The test's own marker is put back in the clipboard after.
    private func plainPasteScenario(marker: String) throws {
        let bold = "жирный текст"
        let written = DispatchQueue.main.sync { () -> Bool in
            textView.isRichText = true
            let range = NSRange(location: 0, length: (bold as NSString).length)
            guard let rtf = NSAttributedString(string: bold, attributes: [.font: NSFont.boldSystemFont(ofSize: 20)])
                .rtf(from: range, documentAttributes: [:]) else { return false }
            let item = NSPasteboardItem()
            item.setData(rtf, forType: .rtf)
            item.setString(bold, forType: .string)
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.writeObjects([item])
        }
        defer { DispatchQueue.main.sync { textView.isRichText = false } }
        guard written else { throw Aborted(reason: "не удалось записать в буфер текст с форматированием") }
        try check("Буфер обмена: ⌃⌥V вставляет текст", from: .english, expected: bold, layout: .english) {
            try controlOption(MacKey.v)
        }
        let plain = DispatchQueue.main.sync { () -> Bool in
            guard let storage = textView.textStorage, storage.length > 0,
                  let font = storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { return false }
            return !font.fontDescriptor.symbolicTraits.contains(.bold)
        }
        // The text view has read the text: the formats come back soon after, not at the longest wait.
        var restored = false
        let deadline = Date().addingTimeInterval(KeyboardTap.plainPasteAfterRead + 1)
        while !restored && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
            restored = DispatchQueue.main.sync {
                NSPasteboard.general.pasteboardItems?.first?.types.contains(.rtf) == true
            }
        }
        let ok = plain && restored
        if !ok { failures += 1 }
        var line = "\(ok ? "OK  " : "FAIL") Буфер обмена: ⌃⌥V без жирного шрифта, форматы вернулись"
        if !plain { line += ": вставлен жирный текст" }
        if !restored { line += ": в буфере нет RTF" }
        lines.append(line)
        DispatchQueue.main.sync {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(marker, forType: .string)
        }
    }

    /// Puts `text` into the text view and selects all of it, as a person would with the mouse.
    private func select(_ text: String) throws {
        DispatchQueue.main.sync {
            textView.string = text
            textView.setSelectedRange(NSRange(location: 0, length: (text as NSString).length))
        }
        Thread.sleep(forTimeInterval: 0.05)
    }

    private func setMode(_ mode: AppMode) {
        shared.update { $0.appMode = mode }
    }

    /// Processes whose active (not listen-only) taps see key presses: another layout switcher
    /// among them corrects the same words and spoils the results.
    static func otherKeyboardTaps() -> [String] {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else { return [] }
        var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
        guard CGGetEventTapList(count, &taps, &count) == .success else { return [] }
        let own = ProcessInfo.processInfo.processIdentifier
        var names: [String] = []
        for tap in taps.prefix(Int(count)) where tap.enabled && tap.options == .defaultTap
            && tap.eventsOfInterest & (CGEventMask(1) << CGEventType.keyDown.rawValue) != 0 {
            let pid = pid_t(tap.tappingProcess)
            guard pid != own else { continue }
            let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)"
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    static func show(_ value: UInt32) -> String {
        guard value >= 0x20, let scalar = Unicode.Scalar(value) else { return String(format: "U+%04X", value) }
        return "«\(Character(scalar))»"
    }
}
