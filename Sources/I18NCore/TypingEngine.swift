/// macOS virtual key codes the engine cares about (ANSI positions).
public enum MacKey {
    public static let returnKey: UInt16 = 36
    public static let tab: UInt16 = 48
    public static let space: UInt16 = 49
    public static let delete: UInt16 = 51
    public static let escape: UInt16 = 53
    public static let capsLock: UInt16 = 57
    public static let keypadEnter: UInt16 = 76
    public static let leftArrow: UInt16 = 123
    public static let rightArrow: UInt16 = 124
    public static let end: UInt16 = 119
    /// Letter keys by position (ANSI): the same on every layout.
    public static let c: UInt16 = 8
    public static let t: UInt16 = 17
    public static let v: UInt16 = 9

    /// Shift, Control, Option, Command, Caps Lock, Fn.
    @inline(__always)
    public static func isModifier(_ code: UInt16) -> Bool { code >= 54 && code <= 63 }

    /// Keys that move the caret or focus: arrows, Home/End, Page Up/Down, Tab, Esc,
    /// Forward Delete, Help and F1–F20. The word context is lost after them.
    @inline(__always)
    public static func isNavigation(_ code: UInt16) -> Bool {
        code < 128 && navigation[Int(code)]
    }

    private static let navigation: [Bool] = {
        var table = [Bool](repeating: false, count: 128)
        let codes: [UInt16] = [
            48, 53, 114, 115, 116, 117, 119, 121, 123, 124, 125, 126,
            122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
        ]
        for code in codes { table[Int(code)] = true }
        return table
    }()
}

public enum Boundary: Sendable, Equatable {
    case space
    case enter
}

/// A key press as the platform layer sees it.
public struct KeyEventInfo: Sendable {
    public var keyCode: UInt16
    public var shift: Bool
    public var capsLock: Bool
    /// Command, Control or Option held: a shortcut, not typing.
    public var shortcutModifier: Bool
    /// Monotonic nanoseconds.
    public var timestamp: UInt64

    public init(keyCode: UInt16, shift: Bool = false, capsLock: Bool = false,
                shortcutModifier: Bool = false, timestamp: UInt64) {
        self.keyCode = keyCode
        self.shift = shift
        self.capsLock = capsLock
        self.shortcutModifier = shortcutModifier
        self.timestamp = timestamp
    }
}

/// What the platform must do: delete `remove` characters, type `text`, then press
/// `boundary` (the original boundary key is swallowed), and select layout `switchTo`.
public struct Replacement: Sendable, Equatable {
    public var remove: Int
    public var text: String
    public var boundary: Boundary?
    public var switchTo: Int?
    /// Shift+Left presses after the text: selects the converted selection again.
    public var selectBack: Int
    /// The app holds a dead key typed last ("`" of "dc`" for "всё"): a Space first makes it print
    /// its character, which `remove` counts. If a layout switch drops the key instead, the Space
    /// itself takes its place.
    public var commitDead: Bool

    public init(remove: Int, text: String, boundary: Boundary?, switchTo: Int?, selectBack: Int = 0,
                commitDead: Bool = false) {
        self.remove = remove
        self.text = text
        self.boundary = boundary
        self.switchTo = switchTo
        self.selectBack = selectBack
        self.commitDead = commitDead
    }
}

/// Word buffer state machine.
/// O(1) work per key; detection runs only at a word boundary.
public struct TypingEngine: Sendable {
    public static let lifetime: UInt64 = 15_000_000_000

    public let detector: Detector
    public var autoSwitch = true
    /// Convert a one-letter word typed on the same wrong layout together with the next word.
    public var convertsLeadingLetter = true
    /// Correct a word in the middle, as soon as its start can only be the other language
    /// (`Detector.switchesEarly`), instead of waiting for the space.
    public var correctsMidWord = false
    /// Keep the words of the line for "Последние слова"; off while no gesture runs the command.
    public var keepsPhrase = false
    /// The application is a terminal: "Последние слова" also takes options, paths and short
    /// commands typed on a Russian layout ("ды -дф" is "ls -la").
    public var commandLine = false
    /// Words the last manual action replaced or brought back, for the statistics.
    public private(set) var lastFixedWords = 0
    /// On the boundary after a correction in the middle, give back the punctuation the last keys
    /// meant on the old layout: "ujlf." switched after "ujl" is "года.", not "годаю".
    public var correctsPunctuationAfterSwitch = true
    /// Lower-cased words, as typed, that are never corrected automatically.
    public var exceptions: Set<String> = []
    public private(set) var layouts: [KeyLayout] = []
    /// Bumped on every context reset; lets the platform tie focus checks to a context.
    public private(set) var contextGeneration: UInt64 = 0

    private var counterpart: [Int?] = []
    /// Every key typed since the last boundary: letters, punctuation and symbols. Auto-correction
    /// takes it only while it is a word (`symbols` false); double Shift converts it in any case,
    /// so "\"" typed for "@" on ЙЦУКЕН, or a whole e-mail address, can be fixed by hand.
    private var strokes: [KeyStroke] = []
    private var wordLayout: Int?
    /// The token holds a key that is neither a letter nor ".,!?;:" in either layout.
    private var symbols = false
    /// A key without a character (Tab, Escape) or an over-long token: nothing to convert until the boundary.
    private var invalid = false
    /// The last key of the word is a dead key the app still holds: it shows nothing yet ("'" on
    /// U.S. International, "э" on ЙЦУКЕН). The next key either follows its character or combines
    /// with it ("é"); Space turns it into its character and is lost.
    private var deadPending = false
    private var previous: Recent?
    /// Words finished by a space on this line, as they are on screen, for "Последние слова".
    private var history: [Recent] = []
    /// The word before the current one, ended by exactly one space and left as typed. Survives
    /// while the next word is typed, so a one-letter word typed on the same wrong layout is
    /// converted together with it: "d Vjcrdt" -> "в Москве".
    private var earlier: Recent?
    /// The token before the current one, ended by one space, is a command-line option typed on an
    /// English layout ("-n", "--namespace"): an English token after it is its argument and stays,
    /// "kubectl -n ns" is not "kubectl -n ты".
    private var afterOption = false
    private var undo: Edit?
    private var lastInput: UInt64 = 0
    private var rejected: String?
    /// The word in the buffer was converted or restored by hand: auto-correction leaves it alone.
    private var manualWord = false
    /// The buffer was last dropped by Right arrow or End: the caret stayed in the field, after the
    /// text just typed.
    public private(set) var caretOrigin: UInt64?
    private var caretWord: String?
    public var caretDeadline: UInt64 { lastInput &+ Self.lifetime }
    /// The current word was switched to the other layout in the middle: from which layout, and the
    /// one-letter word converted with it.
    private struct MidSwitch: Sendable {
        var from: Int
        var leadTyped: String?
        var leadIntended: String?
    }
    private var midSwitch: MidSwitch?
    /// The current word can no longer be corrected in the middle (`MidWordDecision.never`).
    private var midWordClosed = false
    /// The current word in its layout and in the other one, reused on every key.
    private var midSource: [Unicode.Scalar] = []
    private var midTarget: [Unicode.Scalar] = []
    /// Why the buffer was last dropped, and when (event time): for diagnostics only.
    public private(set) var lastClear = "—"
    /// What happened to the last word that ended or was dropped, for the statistics; counted by
    /// `wordsFinished`. Never the word itself.
    public private(set) var lastOutcome = "—"
    public private(set) var wordsFinished = 0
    public private(set) var lastClearAt: UInt64 = 0
    /// The reason a word is dropped when its keys come in another layout than its first ones.
    public static let layoutChangedReason = "раскладка сменилась посреди слова"

    private struct Recent: Sendable {
        var strokes: [KeyStroke]
        var layout: Int
        var suffix: String
        var symbols = false
        /// Converted by hand: "Последние слова" takes it back without asking the dictionary.
        var manual = false
    }

    private struct Edit: Sendable {
        var before: String
        var after: String
        /// The corrected word as typed, for the exception list: `before` may also hold a leading letter.
        var word: String
        var strokes: [KeyStroke]
        var layout: Int
        var suffix: String
        var automatic: Bool
        /// The words of a converted phrase, as they were: an undo brings them all back.
        var phrase: [Recent] = []
        /// The words before one converted by double Shift, as they are on screen: "Последние
        /// слова" pressed right after it converts them too, and an undo keeps them.
        var prior: [Recent] = []
    }

    public init(detector: Detector) {
        self.detector = detector
        strokes.reserveCapacity(Detector.maximumWordLength)
        midSource.reserveCapacity(LanguageModel.prefixLimit)
        midTarget.reserveCapacity(LanguageModel.prefixLimit)
    }

    public var currentWordLength: Int { strokes.count }
    public var canUndo: Bool { undo != nil }

    /// The word whose automatic correction the user has just undone with double Shift, once.
    public mutating func takeRejected() -> String? {
        defer { rejected = nil }
        return rejected
    }

    /// Installs the enabled layouts; each one is paired with the first layout of the other language.
    public mutating func setLayouts(_ layouts: [KeyLayout]) {
        self.layouts = layouts
        counterpart = layouts.map { layout in
            guard let language = layout.language else { return nil }
            return layouts.firstIndex { $0.language == language.opposite }
        }
        resetContext("список раскладок обновлён")
    }

    /// Index of the layout a correction switches to.
    public func counterpart(of layout: Int) -> Int? {
        layout < counterpart.count ? counterpart[layout] : nil
    }

    /// Focus, caret or application changed.
    public mutating func resetContext(_ reason: String = "сброс контекста", now: UInt64 = 0) {
        resetText(reason, now: now)
        contextGeneration &+= 1
    }

    /// State of the buffer without its text, for a double Shift that found nothing.
    public func diagnosis(now: UInt64) -> String {
        func ago(_ time: UInt64) -> String { time == 0 ? "—" : "\((now &- time) / 1_000_000) мс назад" }
        return "слово \(strokes.count) зн.\(invalid ? " (без символа)" : symbols ? " (со знаками)" : ""), предыдущее \(previous.map { "\($0.strokes.count) зн." } ?? "нет"), слов в строке \(history.count), " +
            "последняя клавиша \(ago(lastInput)), сброс: \(lastClear) \(ago(lastClearAt))"
    }

    /// Drops the buffer after the idle lifetime so typed text does not linger in memory.
    public mutating func expire(now: UInt64) {
        if lastInput != 0 && now &- lastInput > Self.lifetime {
            resetText("пауза дольше 15 с", now: now)
            lastInput = 0
        }
    }

    /// Handles a key press. `layout` is the index of the active layout or nil if it is not one of `layouts`.
    /// `apply` performs a replacement and reports success.
    /// - Returns: true if the platform must swallow this key (it was re-sent as part of the replacement).
    public mutating func keyDown(_ event: KeyEventInfo, layout: Int?,
                                 apply: (Replacement) -> Bool) -> Bool {
        let code = event.keyCode
        if MacKey.isModifier(code) { return false }
        if event.shortcutModifier || MacKey.isNavigation(code) {
            var candidate: (UInt64, String)?
            if !event.shortcutModifier && !event.shift && (code == MacKey.rightArrow || code == MacKey.end),
               lastInput != 0, event.timestamp &- lastInput <= Self.lifetime {
                if let caretOrigin, let caretWord {
                    candidate = (caretOrigin, caretWord)
                } else if !invalid, !deadPending, !strokes.isEmpty, let wordLayout,
                          let typed = layouts[wordLayout].scalars(strokes) {
                    candidate = (contextGeneration, String(scalars: typed))
                } else if let previous, let typed = layouts[previous.layout].scalars(previous.strokes) {
                    candidate = (contextGeneration, String(scalars: typed))
                }
            }
            resetContext(event.shortcutModifier ? "сочетание клавиш (kc \(code))" : "клавиша навигации (kc \(code))",
                         now: event.timestamp)
            caretOrigin = candidate?.0
            caretWord = candidate?.1
            return false
        }
        caretOrigin = nil
        caretWord = nil
        if lastInput != 0 && event.timestamp &- lastInput > Self.lifetime {
            resetText("пауза дольше 15 с", now: event.timestamp)
        }
        lastInput = event.timestamp
        undo = nil

        guard let layout, layout < layouts.count, layouts[layout].language != nil else {
            resetText("раскладка не из списка", now: event.timestamp)
            return false
        }
        if let wordLayout, wordLayout != layout {
            resetText(Self.layoutChangedReason, now: event.timestamp)
        }

        if code == MacKey.space || code == MacKey.returnKey || code == MacKey.keypadEnter {
            return finishWord(code == MacKey.space ? .space : .enter, layout: layout,
                              shift: event.shift, apply: apply)
        }
        previous = nil
        // The previous key is a dead key the app holds until this one.
        let waiting = deadPending
        deadPending = false

        if code == MacKey.delete {
            // Back over the space: the option, if it was one, is being edited again, and the words
            // before the caret are no longer the ones typed.
            if strokes.isEmpty {
                afterOption = false
                history.removeAll()
            }
            if !invalid && !strokes.isEmpty {
                strokes.removeLast()
                if symbols { symbols = containsSymbols(strokes, layout: layout) }
            }
            if strokes.isEmpty {
                earlier = nil
                midSwitch = nil
            }
            midWordClosed = false
            return false
        }
        if invalid { return false }

        let stroke = KeyStroke(keyCode: code, shift: event.shift, capsLock: event.capsLock)
        // The app prints one character for the two keys ("'" and "e" give "é"): the text no longer
        // follows the keys.
        let combined = waiting && strokes.last.map { layouts[layout].combines($0, stroke) } == true
        guard !combined, strokes.count < Detector.maximumWordLength, layouts[layout].scalar(stroke) != nil else {
            invalid = true
            strokes.removeAll(keepingCapacity: true)
            return false
        }
        if !symbols && !isWordCharacter(stroke, layout: layout) { symbols = true }
        wordLayout = layout
        strokes.append(stroke)
        if correctsMidWord && !midWordClosed && autoSwitch && !symbols && !manualWord && midSwitch == nil
            && strokes.count >= detector.midWord.minimumLength,
           switchMidWord(layout: layout, commitDead: waiting, apply: apply) {
            // A dead key pressed now went into the replacement and never reached the app.
            return true
        }
        deadPending = layouts[layout].isDead(stroke)
        return false
    }

    /// Replaces the start of the word typed so far, with the key just pressed, by the other
    /// layout's characters and switches the layout; the rest of the word follows on it.
    private mutating func switchMidWord(layout: Int, commitDead: Bool, apply: (Replacement) -> Bool) -> Bool {
        guard strokes.count <= LanguageModel.prefixLimit, let other = counterpart[layout],
              let from = layouts[layout].language, let to = layouts[other].language,
              !(afterOption && from == .english) else {
            midWordClosed = true
            return false
        }
        midSource.removeAll(keepingCapacity: true)
        midTarget.removeAll(keepingCapacity: true)
        for stroke in strokes {
            guard let typed = layouts[layout].scalar(stroke), let intended = layouts[other].scalar(stroke) else {
                midWordClosed = true
                return false
            }
            midSource.append(typed)
            midTarget.append(intended)
        }
        switch detector.midWordDecision(source: midSource, from: from, target: midTarget, to: to) {
        case .never:
            midWordClosed = true
            return false
        case .notYet:
            return false
        case .switchNow:
            break
        }
        let recent = Recent(strokes: strokes, layout: layout, suffix: "")
        guard let rendered = render(recent), !blocksMidWord(rendered.source) else {
            midWordClosed = true
            return false
        }
        // The key just pressed has not reached the app: it is part of the new text.
        var remove = strokes.count - 1
        var text = String(scalars: rendered.target)
        let lead = leadingLetter(earlier, before: recent, rendered: rendered)
        if let (_, intended) = lead {
            remove += 2
            text = intended + " " + text
        }
        guard apply(Replacement(remove: remove, text: text, boundary: nil, switchTo: rendered.targetLayout,
                                commitDead: commitDead)) else {
            return false
        }
        midSwitch = MidSwitch(from: layout, leadTyped: lead?.0, leadIntended: lead?.1)
        wordLayout = rendered.targetLayout
        earlier = nil
        undo = nil
        return true
    }

    /// The start typed so far begins, or is begun by, a word the user keeps as typed.
    private func blocksMidWord(_ source: [Unicode.Scalar]) -> Bool {
        guard !exceptions.isEmpty else { return false }
        let start = String(scalars: source).lowercased()
        return exceptions.contains { $0.hasPrefix(start) || start.hasPrefix($0) }
    }

    /// Manual action (double Shift): undo the last correction, otherwise convert the
    /// current word or the word before the last space.
    public mutating func fixLast(now: UInt64, apply: (Replacement) -> Bool) -> Bool {
        if lastInput == 0 || now &- lastInput > Self.lifetime {
            if lastInput != 0 { resetText("пауза дольше 15 с", now: now) }
            return false
        }

        // A word switched in the middle and still being typed: back to the layout it was typed on.
        if let mid = midSwitch, !strokes.isEmpty, !invalid,
           let original = layouts[mid.from].scalars(strokes) {
            var remove = strokes.count
            var text = String(scalars: original)
            if let typed = mid.leadTyped {
                remove += 2
                text = typed + " " + text
            }
            guard apply(Replacement(remove: remove, text: text, boundary: nil, switchTo: mid.from,
                                    commitDead: deadPending)) else { return false }
            rejected = Self.exceptionKey(original)
            let typed = strokes
            lastFixedWords = mid.leadTyped == nil ? 1 : 2
            resetText("отмена исправления посреди слова", now: now)
            keep(Recent(strokes: typed, layout: mid.from, suffix: ""))
            return true
        }

        if let edit = undo {
            let replacement = Replacement(remove: edit.after.count + edit.suffix.count,
                                          text: edit.before + edit.suffix, boundary: nil, switchTo: edit.layout)
            guard apply(replacement) else { return false }
            if edit.automatic { rejected = Self.exceptionKey(edit.word.unicodeScalars) }
            lastFixedWords = edit.phrase.isEmpty ? (edit.before.contains(" ") ? 2 : 1) : edit.phrase.count
            resetText("отмена исправления", now: now)
            // The restored word stays a word: double Shift converts it again, also after a space.
            if edit.phrase.isEmpty {
                let word = Recent(strokes: edit.strokes, layout: edit.layout, suffix: edit.suffix,
                                  symbols: containsSymbols(edit.strokes, layout: edit.layout))
                if edit.prior.isEmpty { keep(word) } else { restore(edit.prior + [word]) }
            } else {
                restore(edit.phrase)
            }
            return true
        }

        let recent: Recent?
        var commitDead = false
        if !strokes.isEmpty && !invalid, let wordLayout {
            recent = Recent(strokes: strokes, layout: wordLayout, suffix: "", symbols: symbols)
            commitDead = deadPending
        } else {
            recent = previous
        }
        guard let recent, let rendered = render(recent) else { return false }

        let source = String(scalars: rendered.source)
        let converted = detector.convertToken(source: rendered.source, from: rendered.from,
                                              target: rendered.target, to: rendered.to)
        guard converted != source else { return false }
        let replacement = Replacement(remove: recent.strokes.count + recent.suffix.count,
                                      text: converted + recent.suffix, boundary: nil, switchTo: rendered.targetLayout,
                                      commitDead: commitDead)
        guard apply(replacement) else { return false }
        // `history` ends with the word itself when the caret is after its space.
        let prior = recent.suffix.isEmpty ? history : Array(history.dropLast())
        lastFixedWords = 1
        resetText("исправлено ⇧⇧", now: now)
        keep(Recent(strokes: recent.strokes, layout: rendered.targetLayout, suffix: recent.suffix,
                    symbols: containsSymbols(recent.strokes, layout: rendered.targetLayout)))
        undo = Edit(before: source, after: converted, word: source, strokes: recent.strokes, layout: recent.layout,
                    suffix: recent.suffix, automatic: false, prior: prior)
        return true
    }

    /// Only Right arrow or End dropped the buffer, within its lifetime: the word before the caret
    /// is most likely the one just typed, and double Shift may read it from the field. After a
    /// click, Tab, the Left arrow (into the word or before it) or another app it is not.
    public func mayReadFieldWord(now: UInt64) -> Bool {
        caretOrigin != nil && lastInput != 0 && now &- lastInput <= Self.lifetime
    }

    /// Double Shift with nothing in the buffer: converts the word that ends at the caret, given the
    /// field's text before it ("щящ", "→", ⇧⇧ is "ozo"), if `mayReadFieldWord`.
    /// The word may be followed by one space. It is read on the layout whose language its letters
    /// are, without letters on `current`; every character must be a key of that layout.
    public mutating func fixText(_ before: String, current: Int?, now: UInt64,
                                 apply: (Replacement) -> Bool) -> Bool {
        guard mayReadFieldWord(now: now) else { return false }
        var scalars = Array(before.unicodeScalars)
        var suffix = ""
        if scalars.last == " " {
            suffix = " "
            scalars.removeLast()
        }
        var start = scalars.endIndex
        while start > scalars.startIndex && !scalars[start - 1].properties.isWhitespace { start -= 1 }
        let word = scalars[start...]
        guard !word.isEmpty, word.count <= Detector.maximumWordLength, String(scalars: word) == caretWord else { return false }

        let letter = word.first { $0.properties.isAlphabetic }
        var order = Array(layouts.indices)
        if let current, let index = order.firstIndex(of: current) { order.swapAt(0, index) }
        for index in order {
            let layout = layouts[index]
            if let letter {
                guard layout.language?.isLetter(letter) == true else { continue }
            } else if index != current {
                continue
            }
            var strokes: [KeyStroke] = []
            for scalar in word {
                guard let stroke = layout.stroke(for: scalar) ?? layout.deadStroke(for: scalar) else { break }
                strokes.append(stroke)
            }
            guard strokes.count == word.count else { continue }
            let recent = Recent(strokes: strokes, layout: index, suffix: suffix,
                                symbols: containsSymbols(strokes, layout: index))
            // The keys must give back what the field shows.
            guard let rendered = render(recent), rendered.source.elementsEqual(word) else { continue }
            let source = String(scalars: rendered.source)
            let converted = detector.convertToken(source: rendered.source, from: rendered.from,
                                                  target: rendered.target, to: rendered.to)
            guard converted != source,
                  apply(Replacement(remove: strokes.count + suffix.count, text: converted + suffix, boundary: nil,
                                    switchTo: rendered.targetLayout)) else { return false }
            lastFixedWords = 1
            resetText("исправлено ⇧⇧ по тексту поля", now: now)
            lastInput = now
            keep(Recent(strokes: strokes, layout: rendered.targetLayout, suffix: suffix,
                        symbols: containsSymbols(strokes, layout: rendered.targetLayout)))
            undo = Edit(before: source, after: converted, word: source, strokes: strokes, layout: index,
                        suffix: suffix, automatic: false)
            return true
        }
        return false
    }

    /// Words "Последние слова" converts at most: the current one and those before it on the line.
    public static let phraseWords = 8

    /// Manual action ("Последние слова"): converts the words typed last on one layout, the current
    /// one included, from the keys, without reading the field. The caret may stand after the last
    /// word or after its spaces. The words run back to a line break, a click, a caret move, an
    /// automatic correction or a 15 s pause, at most `phraseWords`. A word of another layout stops
    /// them, as do digits or symbols ("-m", "2") and a word of the typed language that is none in
    /// the other ("ok", "the"): those were typed on purpose. Converting again, or double Shift,
    /// brings the phrase back. Right after double Shift converted the last word, the words before
    /// it are converted and that word stays.
    public mutating func fixPhrase(now: UInt64, apply: (Replacement) -> Bool) -> Bool {
        if lastInput == 0 || now &- lastInput > Self.lifetime {
            if lastInput != 0 { resetText("пауза дольше 15 с", now: now) }
            return false
        }
        guard !invalid, midSwitch == nil else { return false }
        if let edit = undo, !edit.automatic, !edit.prior.isEmpty,
           let done = fixPhrase(after: edit, now: now, apply: apply) { return done }
        var words = history
        if !strokes.isEmpty, let wordLayout {
            words.append(Recent(strokes: strokes, layout: wordLayout, suffix: "", symbols: symbols, manual: manualWord))
        }
        guard let last = words.last, let rendered = render(last) else { return false }
        let run = phraseRun(words)
        var source = "", converted = "", remove = 0
        for token in run {
            guard let parts = render(token) else { return false }
            source += String(scalars: parts.source) + token.suffix
            converted += detector.convertToken(source: parts.source, from: parts.from,
                                               target: parts.target, to: parts.to) + token.suffix
            remove += token.strokes.count + token.suffix.count
        }
        guard converted != source else { return false }
        let commitDead = !strokes.isEmpty && deadPending
        guard apply(Replacement(remove: remove, text: converted, boundary: nil, switchTo: rendered.targetLayout,
                                commitDead: commitDead)) else { return false }
        let target = rendered.targetLayout
        lastFixedWords = run.count
        resetText("исправлены последние слова", now: now)
        restore(run.map {
            Recent(strokes: $0.strokes, layout: target, suffix: $0.suffix,
                   symbols: containsSymbols($0.strokes, layout: target), manual: true)
        })
        undo = Edit(before: String(source.dropLast(last.suffix.count)), after: String(converted.dropLast(last.suffix.count)),
                    word: String(scalars: rendered.source), strokes: last.strokes, layout: last.layout,
                    suffix: last.suffix, automatic: false,
                    phrase: run.map { var word = $0; word.manual = true; return word })
        return true
    }

    /// "Последние слова" right after double Shift converted the last word: the words before it
    /// follow. nil if none of them belongs to the phrase.
    private mutating func fixPhrase(after edit: Edit, now: UInt64, apply: (Replacement) -> Bool) -> Bool? {
        guard let target = counterpart(of: edit.layout) else { return nil }
        let last = Recent(strokes: edit.strokes, layout: edit.layout, suffix: edit.suffix,
                          symbols: containsSymbols(edit.strokes, layout: edit.layout))
        let run = phraseRun(edit.prior + [last])
        guard run.count > 1 else { return nil }
        var source = "", converted = "", remove = edit.after.count + edit.suffix.count
        for token in run.dropLast() {
            guard let parts = render(token) else { return nil }
            source += String(scalars: parts.source) + token.suffix
            converted += detector.convertToken(source: parts.source, from: parts.from,
                                               target: parts.target, to: parts.to) + token.suffix
            remove += token.strokes.count + token.suffix.count
        }
        guard apply(Replacement(remove: remove, text: converted + edit.after + edit.suffix, boundary: nil,
                                switchTo: target)) else { return false }
        lastFixedWords = run.count - 1
        resetText("исправлены последние слова", now: now)
        restore(run.map {
            Recent(strokes: $0.strokes, layout: target, suffix: $0.suffix,
                   symbols: containsSymbols($0.strokes, layout: target), manual: true)
        })
        undo = Edit(before: source + edit.before, after: converted + edit.after, word: edit.word,
                    strokes: edit.strokes, layout: edit.layout, suffix: edit.suffix, automatic: false,
                    phrase: run.map { var word = $0; word.manual = true; return word })
        return true
    }

    /// The last word and those before it that belong to the phrase, at most `phraseWords`.
    private func phraseRun(_ words: [Recent]) -> [Recent] {
        guard let last = words.last else { return [] }
        var start = words.count - 1
        while start > 0, words.count - start < Self.phraseWords,
              joinsPhrase(words[start - 1], layout: last.layout)
                || joinsCommand(words[start - 1], after: start > 1 ? words[start - 2] : nil, layout: last.layout) {
            start -= 1
        }
        return Array(words[start...])
    }

    /// In a terminal, a token typed on a Russian layout belongs to the command unless it holds a
    /// Russian word that is none in English: "ды" is "ls", "-т" is "-n", ".мфк" is "/var". A short
    /// word after an option is its argument, a Russian word or not: "-т ты" is "-n ns".
    private func joinsCommand(_ word: Recent, after before: Recent?, layout: Int) -> Bool {
        guard commandLine, word.layout == layout, let parts = render(word), parts.from == .russian else { return false }
        if let before, before.layout == layout, word.strokes.count <= 3, isRussianOption(before) { return true }
        let from = detector.model(.russian), to = detector.model(.english)
        var start = 0
        while start < parts.source.count {
            guard Language.russian.isLetter(parts.source[start]) else { start += 1; continue }
            var end = start
            while end < parts.source.count && Language.russian.isLetter(parts.source[end]) { end += 1 }
            // One letter tells nothing: "-с" is "-c".
            if end - start > 1, from.lexicon.contains(String(scalars: parts.source[start..<end]).lowercased()),
               !to.lexicon.contains(String(scalars: parts.target[start..<end]).lowercased()) { return false }
            start = end
        }
        return true
    }

    /// One or two hyphens, then a Russian letter: "-т", "--тфьуызфсу".
    private func isRussianOption(_ token: Recent) -> Bool {
        guard let scalars = layouts[token.layout].scalars(token.strokes) else { return false }
        let hyphens = scalars.prefix { $0 == "-" }.count
        return (1...2).contains(hyphens) && hyphens < scalars.count && Language.russian.isLetter(scalars[hyphens])
    }

    /// A word before the last one belongs to the phrase: same layout, no digits or symbols, not a
    /// word of its own language that is none in the other ("hello"), and not a word with vowels
    /// that has none on the other layout ("ok" is "щл"; "d" for "в" has none either way).
    private func joinsPhrase(_ word: Recent, layout: Int) -> Bool {
        guard word.layout == layout else { return false }
        if word.manual { return true }
        guard !word.symbols, let parts = render(word) else { return false }
        let source = String(scalars: parts.source[..<Detector.trailingPunctuationStart(parts.source)]).lowercased()
        let target = String(scalars: parts.target[..<Detector.trailingPunctuationStart(parts.target)]).lowercased()
        let from = detector.model(parts.from), to = detector.model(parts.to)
        if to.lexicon.contains(target) { return true }
        return !from.lexicon.contains(source) && (to.hasVowel(target) || !from.hasVowel(source))
    }

    /// Puts converted words back: the ones before the caret on the line, the last one as the
    /// current word or the word before the space.
    private mutating func restore(_ words: [Recent]) {
        guard let last = words.last else { return }
        history = last.suffix.isEmpty ? Array(words.dropLast()) : words
        keep(last)
    }

    /// Puts a word converted by hand back into the buffer, in the layout it now shows: as the
    /// current word if the caret is right after it, otherwise as the word before the space.
    private mutating func keep(_ word: Recent) {
        if word.suffix.isEmpty {
            strokes = word.strokes
            wordLayout = word.layout
            symbols = word.symbols
            manualWord = true
        } else {
            previous = word
        }
    }

    // MARK: Private

    private mutating func finishWord(_ boundary: Boundary, layout: Int, shift: Bool,
                                     apply: (Replacement) -> Bool) -> Bool {
        let waiting = deadPending
        deadPending = false
        let replaced = finishWord(boundary, layout: layout, shift: shift, commitDead: waiting, apply: apply)
        if waiting && boundary == .space && !replaced {
            // The Space went to the dead key ("'" without a space): what follows is no new word.
            previous = nil
            history.removeAll()
            earlier = nil
            afterOption = false
            undo = nil
        }
        return replaced
    }

    private mutating func finishWord(_ boundary: Boundary, layout: Int, shift: Bool, commitDead: Bool,
                                     apply: (Replacement) -> Bool) -> Bool {
        // Shift held on the boundary key skips the word.
        let eligible = !invalid && !strokes.isEmpty && !shift
        if !strokes.isEmpty {
            wordsFinished &+= 1
            if !eligible { lastOutcome = shift ? "не исправляется: Shift на границе слова" : "не исправляется: клавиша вне слова" }
        }
        let suffix = boundary == .space ? " " : ""
        let recent = eligible ? Recent(strokes: strokes, layout: wordLayout ?? layout, suffix: suffix, symbols: symbols,
                                       manual: manualWord) : nil
        // The line as typed: a word and its space, another space after it, anything else ends it.
        if !keepsPhrase {
            // Nothing kept.
        } else if boundary == .space, let recent {
            history.append(recent)
            if history.count > Self.phraseWords { history.removeFirst() }
        } else if boundary == .space && strokes.isEmpty && !invalid && !history.isEmpty {
            history[history.count - 1].suffix += " "
        } else {
            history.removeAll()
        }
        let argument = afterOption
        afterOption = boundary == .space && recent.map(isOption) == true
        previous = boundary == .space ? recent : nil
        let lead = earlier
        earlier = boundary == .space && recent?.symbols == false ? recent : nil
        strokes.removeAll(keepingCapacity: true)
        wordLayout = nil
        symbols = false
        invalid = false
        let manual = manualWord
        manualWord = false
        let mid = midSwitch
        midSwitch = nil
        midWordClosed = false

        // Switched in the middle: decided already, and the keys after the switch typed what the new
        // layout has for them. Double Shift after the space restores the word as typed.
        if let mid, let recent {
            lastOutcome = "исправлено посреди слова"
            history.removeAll()
            guard let original = layouts[mid.from].scalars(recent.strokes),
                  let shown = layouts[recent.layout].scalars(recent.strokes) else { return false }
            let word = String(scalars: original)
            // Ended as an address, a file name or an identifier: back as typed ("ghbdtn.exe" is not
            // "приветюучу"). Only English tokens, "руддщ123" is "hello123", and only when the
            // converted one is no word: "gk.cs" is "плюсы".
            if layouts[mid.from].language == .english && detector.isTechnical(original),
               let to = layouts[recent.layout].language,
               !detector.model(to).lexicon.contains(String(scalars: shown[..<Detector.trailingPunctuationStart(shown)]).lowercased()) {
                var remove = recent.strokes.count, text = word
                if let typed = mid.leadTyped {
                    remove += 2
                    text = typed + " " + text
                }
                guard apply(Replacement(remove: remove, text: text, boundary: boundary, switchTo: mid.from,
                                        commitDead: commitDead)) else { return false }
                lastOutcome = "возвращено на границе слова: адрес, имя файла или идентификатор"
                previous = boundary == .space
                    ? Recent(strokes: recent.strokes, layout: mid.from, suffix: suffix,
                             symbols: containsSymbols(recent.strokes, layout: mid.from)) : nil
                earlier = nil
                return true
            }
            // The last keys printed letters of the new layout, but read as typed they are the
            // punctuation of the old one, as a correction on the boundary would read them: "ujlf."
            // switched after "ujl" shows "годаю" and becomes "года.".
            var shownText = String(scalars: shown)
            if correctsPunctuationAfterSwitch, let fix = punctuationAfterSwitch(original: original, shown: shown,
                                                                              from: mid.from, to: recent.layout) {
                guard apply(Replacement(remove: fix.remove, text: fix.text, boundary: boundary, switchTo: nil,
                                        commitDead: commitDead)) else { return false }
                lastOutcome = "исправлено посреди слова, знак на конце возвращён"
                shownText = String(shownText.unicodeScalars.dropLast(fix.remove)) + fix.text
                previous = nil
                earlier = nil
                if boundary == .space {
                    var before = word, after = shownText
                    if let typed = mid.leadTyped, let intended = mid.leadIntended {
                        before = typed + " " + before
                        after = intended + " " + after
                    }
                    if Self.canUndo(after) {
                        undo = Edit(before: before, after: after, word: word, strokes: recent.strokes,
                                    layout: mid.from, suffix: suffix, automatic: true)
                    }
                }
                return true
            }
            if boundary == .space {
                var before = word, after = shownText
                if let typed = mid.leadTyped, let intended = mid.leadIntended {
                    before = typed + " " + before
                    after = intended + " " + after
                }
                if Self.canUndo(after) {
                    undo = Edit(before: before, after: after, word: word, strokes: recent.strokes,
                                layout: mid.from, suffix: suffix, automatic: true)
                }
            }
            return false
        }

        // Only words are corrected automatically; a token with symbols waits for double Shift.
        guard let recent else { return false }
        guard autoSwitch else { lastOutcome = "оставлено: автоисправление выключено"; return false }
        guard !manual else { lastOutcome = "оставлено: слово возвращено ⇧⇧"; return false }
        guard let rendered = render(recent) else { lastOutcome = "оставлено: нет пары в другой раскладке"; return false }
        if recent.symbols && !(rendered.from == .russian && rendered.to == .english && Detector.isAddress(rendered.target[...])) {
            lastOutcome = "оставлено: со знаками, только ⇧⇧"
            return false
        }
        guard !isException(rendered.source) else { lastOutcome = "оставлено: слово-исключение"; return false }
        guard !(argument && rendered.from == .english) else {
            lastOutcome = "оставлено: аргумент после ключа командной строки"
            return false
        }
        guard let corrected = detector.correctToken(source: rendered.source, from: rendered.from,
                                                    target: rendered.target, to: rendered.to) else {
            lastOutcome = "оставлено: словарь и модель за набранное"
            return false
        }

        let word = String(scalars: rendered.source)
        var before = word, after = corrected, remove = recent.strokes.count
        if let (typed, intended) = leadingLetter(lead, before: recent, rendered: rendered) {
            before = typed + " " + word
            after = intended + " " + corrected
            remove += 2
        }
        let replacement = Replacement(remove: remove, text: after, boundary: boundary, switchTo: rendered.targetLayout,
                                      commitDead: commitDead)
        guard apply(replacement) else { lastOutcome = "не исправлено: замена отклонена"; return false }
        lastOutcome = "исправлено"
        previous = nil
        history.removeAll()
        earlier = nil
        if boundary == .space && Self.canUndo(after) {
            undo = Edit(before: before, after: after, word: word, strokes: recent.strokes,
                        layout: recent.layout, suffix: suffix, automatic: true)
        }
        return true
    }

    /// Trailing letters of a word switched in the middle that the boundary correction reads as the
    /// punctuation of the layout it was typed on: what to remove and what to type instead.
    private func punctuationAfterSwitch(original: [Unicode.Scalar], shown: [Unicode.Scalar],
                                        from: Int, to: Int) -> (remove: Int, text: String)? {
        guard let fromLanguage = layouts[from].language, let toLanguage = layouts[to].language,
              original.count == shown.count else { return nil }
        // Keys that are punctuation where they were typed and letters where they landed: ". , ;"
        // on US are "ю б ж" on ЙЦУКЕН.
        var keys = 0
        while keys < original.count, Punctuation.isSentence(original[original.count - 1 - keys]),
              toLanguage.isLetter(shown[shown.count - 1 - keys]) {
            keys += 1
        }
        guard keys > 0, let read = detector.correctToken(source: original, from: fromLanguage, target: shown, to: toLanguage)
        else { return nil }
        let reading = Array(read.unicodeScalars)
        guard reading.count == shown.count, reading != shown,
              reading[..<(shown.count - keys)] == shown[..<(shown.count - keys)] else { return nil }
        var start = shown.count - keys
        while start < shown.count && reading[start] == shown[start] { start += 1 }
        return (shown.count - start, String(scalars: reading[start...]))
    }

    /// A one-letter word right before the corrected one, typed on the same layout, that is a word
    /// of the target language and not of the typed one: "d" before "Vjcrdt" is "в", "ш" before
    /// "ерштл" is "i". "a" and "I" stay: "ф" and "ш" are not Russian words.
    private func leadingLetter(_ lead: Recent?, before word: Recent, rendered: Rendered) -> (String, String)? {
        guard convertsLeadingLetter, let lead, !lead.symbols, lead.strokes.count == 1, lead.layout == word.layout, lead.suffix == " ",
              let letter = render(lead), letter.targetLayout == rendered.targetLayout,
              let typed = letter.source.first, let intended = letter.target.first,
              letter.from.isLetter(typed), letter.to.isLetter(intended) else { return nil }
        let typedText = String(typed), intendedText = String(intended)
        guard !detector.model(letter.from).lexicon.contains(typedText.lowercased()),
              detector.model(letter.to).lexicon.contains(intendedText.lowercased()) else { return nil }
        return (typedText, intendedText)
    }

    /// A command-line option typed on an English layout: one or two hyphens, then a letter
    /// ("-n", "-A", "--all-namespaces"). A lone "-" or "-5" is not one.
    private func isOption(_ token: Recent) -> Bool {
        guard layouts[token.layout].language == .english, let scalars = layouts[token.layout].scalars(token.strokes) else {
            return false
        }
        var index = 0
        while index < min(2, scalars.count) && scalars[index] == "-" { index += 1 }
        return index > 0 && index < scalars.count && Language.english.isLetter(scalars[index])
    }

    /// The typed word, without trailing punctuation, is on the exception list.
    private func isException(_ source: [Unicode.Scalar]) -> Bool {
        !exceptions.isEmpty && exceptions.contains(Self.exceptionKey(source))
    }

    /// Lower-cased word as typed, trailing non-letters dropped: "Ghbdtn," and "ghbdtn" match.
    public static func exceptionKey<C: BidirectionalCollection>(_ scalars: C) -> String where C.Element == Unicode.Scalar {
        var end = scalars.endIndex
        while end > scalars.startIndex {
            let previous = scalars.index(before: end)
            if scalars[previous].properties.isAlphabetic { break }
            end = previous
        }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars[..<end])
        return String(view).lowercased()
    }

    private struct Rendered {
        var source: [Unicode.Scalar]
        var target: [Unicode.Scalar]
        var from: Language
        var to: Language
        var targetLayout: Int
    }

    private func render(_ recent: Recent) -> Rendered? {
        guard recent.layout < layouts.count, let targetLayout = counterpart[recent.layout],
              let from = layouts[recent.layout].language, let to = layouts[targetLayout].language,
              let source = layouts[recent.layout].scalars(recent.strokes),
              let target = layouts[targetLayout].scalars(recent.strokes) else { return nil }
        return Rendered(source: source, target: target, from: from, to: to, targetLayout: targetLayout)
    }

    @inline(__always)
    private func isWordCharacter(_ stroke: KeyStroke, layout: Int) -> Bool {
        guard let scalar = layouts[layout].scalar(stroke), let language = layouts[layout].language else { return false }
        if language.isLetter(scalar) || Punctuation.isSentence(scalar) { return true }
        // A key that types a letter or ".,!?;:" in the other layout: [ ] ; ' , . ` on US, and / & ^ $
        // there, which are . ? : ; on ЙЦУКЕН ("ujlf/" is "года.").
        guard let other = counterpart[layout], let otherScalar = layouts[other].scalar(stroke),
              let otherLanguage = layouts[other].language else { return false }
        return otherLanguage.isLetter(otherScalar) || Punctuation.isSentence(otherScalar)
    }

    private func containsSymbols(_ strokes: [KeyStroke], layout: Int) -> Bool {
        strokes.contains { !isWordCharacter($0, layout: layout) }
    }

    private mutating func resetText(_ reason: String = "сброс", now: UInt64 = 0) {
        if !strokes.isEmpty {
            lastOutcome = "сброшено: " + reason
            wordsFinished &+= 1
        }
        lastClear = reason
        lastClearAt = now
        manualWord = false
        caretOrigin = nil
        caretWord = nil
        midSwitch = nil
        midWordClosed = false
        strokes.removeAll(keepingCapacity: true)
        wordLayout = nil
        symbols = false
        invalid = false
        deadPending = false
        previous = nil
        history.removeAll(keepingCapacity: true)
        earlier = nil
        afterOption = false
        undo = nil
    }

    /// Text that one Backspace per character can remove reliably.
    static func canUndo(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            if scalar.value > 0xFFFF { return false }
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark, .format: return false
            default: continue
            }
        }
        return true
    }
}
