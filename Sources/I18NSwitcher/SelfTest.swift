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

final class SelfTest: NSObject {
    static let trace = TraceLog()
    static let tag: Int64 = 0x4931_3854 // "I18T"
    /// Requests from the tap to the main thread, collected instead of acted on. Main thread only.
    static var notices: [TapNotice] = []
    static let reportURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/i18n-switcher/selftest.txt")

    private struct Aborted: Error { let reason: String }
    private enum Field { case text, secure }

    private let inputSources: InputSources
    private let shared: SharedState
    private let metrics: Metrics
    private let window: NSWindow
    private let textView: NSTextView
    private let secureField: NSSecureTextField
    private let source = CGEventSource(stateID: .privateState)
    private var lines: [String] = []
    private var failures = 0
    private var originalLayout: String?

    init(inputSources: InputSources, shared: SharedState, metrics: Metrics) {
        self.inputSources = inputSources
        self.shared = shared
        self.metrics = metrics
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 220), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.title = "i18n-switcher — самопроверка, не трогайте клавиатуру"
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: NSRect(x: 20, y: 70, width: 480, height: 130))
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
        window.contentView?.addSubview(scroll)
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
        try gestureScenarios()
        try selectionScenarios()
        try clipboardScenarios()
        try keycodeScenarios()
        try midWordScenarios()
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
            if case .rejected("ghbdtn") = $0 { return true }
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
        for _ in 0..<rounds {
            try prepare(.text, layout: .english)
            let started = Date()
            try type("ghbdtn rfr ltkf ", delay: delay)
            let ok = (try? waitText(expected, timeout: 1.5)) != nil
            if ok {
                durations.append(Date().timeIntervalSince(started) * 1000)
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

    // MARK: Input

    private func prepare(_ field: Field, layout: Language) throws {
        DispatchQueue.main.sync {
            textView.string = ""
            secureField.stringValue = ""
            window.makeFirstResponder(field == .text ? textView : secureField)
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
            } else if let stroke = layout.stroke(for: scalar) {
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
        DispatchQueue.main.sync { field == .text ? textView.string : secureField.stringValue }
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
