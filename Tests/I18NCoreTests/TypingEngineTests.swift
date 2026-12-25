import Foundation
import Testing
@testable import I18NCore

/// Simulated typing through the state machine with US (0) and Russian - PC (1) layouts.
struct TypingEngineTests {
    static let us = 0, ru = 1

    final class Recorder {
        var applied: [Replacement] = []
        var accept = true
    }

    struct Harness {
        var engine: TypingEngine
        let recorder = Recorder()
        var clock: UInt64 = 1_000_000_000
        var layout = TypingEngineTests.us

        init(english: KeyLayout = .fixtureUS, detector: Detector = .builtin) {
            engine = TypingEngine(detector: detector)
            engine.setLayouts([english, .fixtureRussianPC])
        }

        /// Types `text` in the current layout; returns which keys were swallowed. Dead keys are
        /// typed by the character they print alone: "'" is the key of "э" on U.S. International.
        @discardableResult
        mutating func type(_ text: String, shiftOnBoundary: Bool = false) -> [Bool] {
            let keyLayout = engine.layouts[layout]
            var swallowed: [Bool] = []
            for scalar in text.unicodeScalars {
                let stroke: KeyStroke
                if scalar == "\n" {
                    stroke = KeyStroke(keyCode: MacKey.returnKey, shift: false)
                } else {
                    stroke = (keyLayout.stroke(for: scalar) ?? keyLayout.deadStroke(for: scalar))!
                }
                let isBoundary = stroke.keyCode == MacKey.space || stroke.keyCode == MacKey.returnKey
                swallowed.append(press(stroke.keyCode, shift: stroke.shift || (isBoundary && shiftOnBoundary)))
            }
            return swallowed
        }

        @discardableResult
        mutating func press(_ keyCode: UInt16, shift: Bool = false, shortcut: Bool = false) -> Bool {
            clock += 80_000_000
            let recorder = self.recorder
            let event = KeyEventInfo(keyCode: keyCode, shift: shift, shortcutModifier: shortcut, timestamp: clock)
            let swallowed = engine.keyDown(event, layout: layout) { replacement in
                recorder.applied.append(replacement)
                return recorder.accept
            }
            if swallowed, let target = recorder.applied.last?.switchTo { layout = target }
            return swallowed
        }

        mutating func doubleShift() -> Bool {
            clock += 300_000_000
            let recorder = self.recorder
            let done = engine.fixLast(now: clock) { replacement in
                recorder.applied.append(replacement)
                return recorder.accept
            }
            if done, let target = recorder.applied.last?.switchTo { layout = target }
            return done
        }

        mutating func phrase() -> Bool {
            clock += 300_000_000
            let recorder = self.recorder
            let done = engine.fixPhrase(now: clock) { replacement in
                recorder.applied.append(replacement)
                return recorder.accept
            }
            if done, let target = recorder.applied.last?.switchTo { layout = target }
            return done
        }

        /// A key typed, then Right arrow: the buffer is empty, the field may be read.
        mutating func typedThenRightArrow() {
            press(0)
            press(MacKey.rightArrow)
        }

        /// Double Shift with an empty buffer: the platform read `before` from the field.
        mutating func doubleShift(fieldText before: String) -> Bool {
            clock += 300_000_000
            let recorder = self.recorder
            let done = engine.fixText(before, current: layout, now: clock) { replacement in
                recorder.applied.append(replacement)
                return recorder.accept
            }
            if done, let target = recorder.applied.last?.switchTo { layout = target }
            return done
        }
    }

    // MARK: Double Shift on the word read from the field

    /// An arrow key dropped the buffer: double Shift converts the word before the caret, the
    /// layout follows, and the keys typed next continue the converted word.
    @Test func doubleShiftConvertsTheWordBeforeTheCaret() {
        var h = Harness()
        h.layout = Self.ru
        h.type("щящ")
        h.press(MacKey.rightArrow)
        let buffered = h.doubleShift()
        #expect(!buffered)
        let converted = h.doubleShift(fieldText: "щящ")
        #expect(converted)
        #expect(h.recorder.applied == [Replacement(remove: 3, text: "ozo", boundary: nil, switchTo: Self.us)])
        #expect(h.layout == Self.us)
        // The converted word is the user's: typing on finishes it without auto-correction.
        h.type("n ")
        #expect(h.recorder.applied.count == 1)
    }

    /// Double Shift right after reads the buffer again and restores the word.
    @Test func doubleShiftAfterTheFieldWordRestoresIt() {
        var h = Harness()
        h.type("ghbdtn")
        h.press(MacKey.rightArrow)
        let converted = h.doubleShift(fieldText: "ghbdtn ")
        #expect(converted)
        #expect(h.recorder.applied == [Replacement(remove: 7, text: "привет ", boundary: nil, switchTo: Self.ru)])
        let restored = h.doubleShift()
        #expect(restored)
        #expect(h.recorder.applied.last == Replacement(remove: 7, text: "ghbdtn ", boundary: nil, switchTo: Self.us))
    }

    /// The letters choose the layout, not the active one; the last word only; an address converts
    /// whole.
    @Test(arguments: [
        ("привет ghbdtn", TypingEngineTests.ru, 6, "привет"),
        ("щящтюкг", TypingEngineTests.us, 7, "ozon.ru"),
        ("Ghbdtn", TypingEngineTests.ru, 6, "Привет"),
        ("руддщ", TypingEngineTests.us, 5, "hello"),
    ])
    func fieldWordIsReadOnItsLettersLayout(_ before: String, _ current: Int, _ remove: Int, _ text: String) {
        var h = Harness()
        h.layout = before.first == "п" || before.first == "G" ? Self.us : Self.ru
        h.type(String(before.split(separator: " ").last!))
        h.press(MacKey.rightArrow)
        h.layout = current
        let converted = h.doubleShift(fieldText: before)
        #expect(converted)
        #expect(h.recorder.applied.first?.remove == remove && h.recorder.applied.first?.text == text)
    }

    /// Nothing to convert: a character of no layout, an empty word, two spaces, digits only.
    @Test(arguments: ["", " ", "ghbdtn  ", "hello\u{301}", "ghb😀", "12345", "abc\n"])
    func fieldWordNeedsKeysOfOneLayout(_ before: String) {
        var h = Harness()
        h.typedThenRightArrow()
        let converted = h.doubleShift(fieldText: before)
        #expect(!converted)
    }

    /// Only Right arrow or End after typing: Left arrow goes into the word or before it, Tab and a
    /// click to another field, and a key typed since or the lifetime over leave nothing to read.
    @Test(arguments: [
        ([MacKey.rightArrow], true), ([MacKey.end], true), ([MacKey.leftArrow], false), ([MacKey.tab], false),
        ([125], false), ([MacKey.rightArrow, MacKey.space], false), ([MacKey.leftArrow, MacKey.rightArrow], false),
        ([MacKey.tab, MacKey.end], false), ([MacKey.rightArrow, MacKey.end], true),
    ] as [([UInt16], Bool)])
    func fieldWordNeedsRightArrowOrEnd(_ keys: [UInt16], _ readable: Bool) {
        var h = Harness()
        h.type("g")
        for key in keys { h.press(key) }
        #expect(h.engine.mayReadFieldWord(now: h.clock) == readable)
    }

    @Test func fieldWordIsNotReadAfterAClickOrTheLifetime() {
        var h = Harness()
        #expect(!h.engine.mayReadFieldWord(now: h.clock))
        h.press(MacKey.rightArrow)
        #expect(!h.engine.mayReadFieldWord(now: h.clock))
        h.typedThenRightArrow()
        #expect(h.engine.mayReadFieldWord(now: h.clock))
        #expect(!h.engine.mayReadFieldWord(now: h.clock + TypingEngine.lifetime + 1))
        h.engine.resetContext("щелчок мыши", now: h.clock)
        #expect(!h.engine.mayReadFieldWord(now: h.clock))
    }

    /// "Последние слова" in an app without automatic correction (Sublime Text, iTerm2).
    static func phrase(_ typed: String, autoSwitch: Bool = false) -> (Bool, Replacement?) {
        var h = Harness()
        h.engine.autoSwitch = autoSwitch
        h.engine.keepsPhrase = true
        h.type(typed)
        let done = h.phrase()
        return (done, done ? h.recorder.applied.last : nil)
    }

    @Test func phraseConvertsTheWordsTypedLast() {
        let (done, replacement) = Self.phrase("ghbdtn rfr ltkf")
        #expect(done)
        #expect(replacement == Replacement(remove: 15, text: "привет как дела", boundary: nil, switchTo: Self.ru))
    }

    @Test func phraseWorksAfterTheSpacesAndOnPunctuationKeys() {
        #expect(Self.phrase("ghbdtn rfr ltkf ").1?.text == "привет как дела ")
        #expect(Self.phrase("ghbdtn rfr ltkf ").1?.remove == 16)
        #expect(Self.phrase("lj,hsq ltym  ").1?.text == "добрый день  ")
        #expect(Self.phrase("lj,hsq ltym? .kf ").1?.text == "добрый день, юла ")
        #expect(Self.phrase("{jhjij? xnj 'nj").1?.text == "Хорошо, что это")
    }

    @Test func phraseStopsAtWordsTypedOnPurpose() {
        #expect(Self.phrase("ok ghbdtn rfr").1?.text == "привет как")
        #expect(Self.phrase("hello ghbdtn rfr").1?.text == "привет как")
        #expect(Self.phrase("z d ujhjl").1?.text == "я в город")
        #expect(Self.phrase("git commit -m ghbdtn rfr").1?.text == "привет как")
        #expect(Self.phrase("hello").1?.text == "руддщ")
        let words = (1...10).map { _ in "rfr" }.joined(separator: " ")
        #expect(Self.phrase(words).1?.remove == TypingEngine.phraseWords * 4 - 1)
    }

    @Test func phraseStopsAtAnotherLayoutLineOrBackspaceOverTheSpace() {
        var h = Harness()
        h.engine.autoSwitch = false
        h.engine.keepsPhrase = true
        h.type("ghbdtn ")
        h.layout = Self.ru
        h.type("как ")
        h.layout = Self.us
        h.type("ltkf")
        let done1 = h.phrase()
        #expect(done1)
        #expect(h.recorder.applied.last?.text == "дела")
        #expect(Self.phrase("ghbdtn\nrfr").1?.text == "как")

        var back = Harness()
        back.engine.autoSwitch = false
        back.engine.keepsPhrase = true
        back.type("ghbdtn rfr")
        for _ in 0..<4 { back.press(MacKey.delete) }
        back.type("q")
        let done2 = back.phrase()
        #expect(done2)
        #expect(back.recorder.applied.last?.remove == 1)
    }

    @Test func phraseSkipsWordsCorrectedAutomatically() {
        var h = Harness()
        h.engine.keepsPhrase = true
        h.type("ghbdtn ")
        #expect(h.layout == Self.ru)
        h.layout = Self.us
        h.type("ltkf")
        let done3 = h.phrase()
        #expect(done3)
        #expect(h.recorder.applied.last?.text == "дела")
    }

    @Test func phraseConvertsBackAndUndoes() {
        var h = Harness()
        h.engine.autoSwitch = false
        h.engine.keepsPhrase = true
        h.type("ghbdtn rfr ltkf")
        let done4 = h.phrase()
        #expect(done4)
        let done5 = h.phrase()
        #expect(done5)
        #expect(h.recorder.applied.last == Replacement(remove: 15, text: "ghbdtn rfr ltkf", boundary: nil, switchTo: Self.us))
        let done6 = h.phrase()
        #expect(done6)
        let done7 = h.doubleShift()
        #expect(done7)
        #expect(h.recorder.applied.last == Replacement(remove: 15, text: "ghbdtn rfr ltkf", boundary: nil, switchTo: Self.us))
        let done8 = h.phrase()
        #expect(done8)
        #expect(h.recorder.applied.last?.text == "привет как дела")
    }

    /// Double Shift converts the last word only; "Последние слова" right after it does the rest.
    @Test(arguments: ["", " "]) func phraseAfterDoubleShiftConvertsTheWordsBefore(_ space: String) {
        var h = Harness()
        h.engine.autoSwitch = false
        h.engine.keepsPhrase = true
        h.type("ghbdtn rfr ltkf" + space)
        let one = h.doubleShift()
        #expect(one)
        #expect(h.recorder.applied.last?.text == "дела" + space)
        #expect(h.engine.lastFixedWords == 1)
        let rest = h.phrase()
        #expect(rest)
        #expect(h.recorder.applied.last == Replacement(remove: 15 + space.count, text: "привет как дела" + space,
                                                       boundary: nil, switchTo: Self.ru))
        #expect(h.engine.lastFixedWords == 2)
        let back = h.phrase()
        #expect(back)
        #expect(h.recorder.applied.last?.text == "ghbdtn rfr ltkf" + space)
        let again = h.phrase()
        #expect(again)
        let undone = h.doubleShift()
        #expect(undone)
        #expect(h.recorder.applied.last?.text == "ghbdtn rfr ltkf" + space)
        #expect(h.engine.lastFixedWords == 3)
    }

    @Test func undoOfDoubleShiftKeepsTheWordsBefore() {
        var h = Harness()
        h.engine.autoSwitch = false
        h.engine.keepsPhrase = true
        h.type("ghbdtn rfr ltkf")
        let one = h.doubleShift(), undone = h.doubleShift(), all = h.phrase()
        #expect(one && undone && all)
        #expect(h.recorder.applied.last?.text == "привет как дела")
    }

    /// The words before the one converted were typed on purpose: only that word goes back.
    @Test func phraseAfterDoubleShiftLeavesOtherWords() {
        var h = Harness()
        h.engine.autoSwitch = false
        h.engine.keepsPhrase = true
        h.type("hello ghbdtn")
        let one = h.doubleShift(), back = h.phrase()
        #expect(one && back)
        #expect(h.recorder.applied.last?.text == "ghbdtn")
        // Typed on after double Shift: the word it converted is not taken back with the new ones.
        var next = Harness()
        next.engine.autoSwitch = false
        next.engine.keepsPhrase = true
        next.type("ghbdtn ")
        let first = next.doubleShift()
        next.type("руддщ")
        let second = next.phrase()
        #expect(first && second)
        #expect(next.recorder.applied.last?.text == "hello")
    }

    /// The app's dictionaries: "ты" is a Russian word, "ns" is no English one.
    static func command(_ typed: String, terminal: Bool = true) throws -> String? {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var h = Harness(detector: try Detector.load(directory: root.appendingPathComponent("Resources/dict")))
        h.engine.autoSwitch = false
        h.engine.keepsPhrase = true
        h.engine.commandLine = terminal
        h.layout = Self.ru
        h.type(typed)
        return h.phrase() ? h.recorder.applied.last?.text : nil
    }

    @Test(arguments: [("лгиусед пуе зщвы -т ты", "kubectl get pods -n ns"),
                      ("лгиусед -т ты пуе зщвы", "kubectl -n ns get pods"),
                      ("ды -дф", "ls -la"), ("св .мфк.дщп", "cd /var/log"), ("ды ащдвук", "ls folder"),
                      ("руфв -т 20 ашду", "head -n 20 file")])
    func phraseTakesOptionsAndShortCommandsInATerminal(_ typed: String, _ text: String) throws {
        #expect(try Self.command(typed) == text)
    }

    @Test func terminalPhraseStopsAtRussianWords() throws {
        #expect(try Self.command("привет ды -дф") == "ls -la")
        #expect(try Self.command("-ь привет ьфшт") == "main")
        // Elsewhere options and symbols still stop the phrase.
        #expect(try Self.command("лгиусед пуе зщвы -т ты", terminal: false) == "ns")
    }

    @Test func phraseKeepsNoWordsWhenNoGestureRunsIt() {
        var h = Harness()
        h.engine.autoSwitch = false
        h.type("ghbdtn rfr ltkf")
        let done = h.phrase()
        #expect(done)
        #expect(h.recorder.applied.last?.text == "дела")
    }

    @Test func phraseNeedsRecentTyping() {
        var h = Harness()
        h.engine.autoSwitch = false
        h.engine.keepsPhrase = true
        let done9 = h.phrase()
        #expect(!done9)
        h.type("ghbdtn rfr")
        h.clock += TypingEngine.lifetime + 1
        let done10 = h.phrase()
        #expect(!done10)
        h.type("ltkf")
        h.press(MacKey.leftArrow)
        let done11 = h.phrase()
        #expect(!done11)
    }

    @Test func staleCaretDoesNotAuthorizeAnotherField() {
        var h = Harness()
        h.type("abc")
        h.engine.resetContext("click", now: h.clock)
        h.press(MacKey.end)
        #expect(!h.engine.mayReadFieldWord(now: h.clock))
        h.type("abc")
        h.press(MacKey.end)
        let changed = h.doubleShift(fieldText: "different")
        #expect(!changed)
        #expect(h.recorder.applied.isEmpty)
    }

    @Test func correctsOnSpaceAndSwitchesLayout() {
        var h = Harness()
        let swallowed = h.type("ghbdtn ")
        #expect(swallowed.last == true)
        #expect(h.recorder.applied == [Replacement(remove: 6, text: "привет", boundary: .space, switchTo: Self.ru)])
        #expect(h.layout == Self.ru)
    }

    // MARK: Dead keys (U.S. International: "'" and "`" are the keys of "э" and "ё")

    /// A dead key before a key it does not combine with prints its character: "'nfg" is "этап".
    @Test(arguments: [("'nfg ", 4, "этап"), ("\"nfg ", 4, "Этап"), ("'nj ", 3, "это")])
    func deadKeyBeforeALetterIsALetter(_ typed: String, _ remove: Int, _ text: String) {
        var h = Harness(english: .fixtureUSInternational)
        h.type(typed)
        #expect(h.recorder.applied == [Replacement(remove: remove, text: text, boundary: .space, switchTo: Self.ru)])
    }

    /// A dead key last in the word takes the Space and prints its character instead: the
    /// replacement first makes it print, then removes it with the word.
    @Test func deadKeyBeforeTheSpaceIsCommittedFirst() {
        var h = Harness(english: .fixtureUSInternational)
        let swallowed = h.type("dc` ")
        #expect(swallowed.last == true)
        #expect(h.recorder.applied == [Replacement(remove: 3, text: "всё", boundary: .space, switchTo: Self.ru, commitDead: true)])
    }

    /// Left as typed, the Space went to the dead key: no word before it for double Shift.
    @Test func spaceTakenByADeadKeyEndsNothing() {
        var h = Harness(english: .fixtureUSInternational)
        h.type("xyz` ")
        #expect(h.recorder.applied.isEmpty)
        let fixed = h.doubleShift()
        #expect(!fixed)
    }

    /// "'" and "e" give "é": one character for two keys, so the word is not corrected.
    @Test func combiningDeadKeyDropsTheWord() {
        var h = Harness(english: .fixtureUSInternational)
        h.type("'aatrn ")
        #expect(h.recorder.applied.isEmpty)
        h.type("ghbdtn ")
        #expect(h.recorder.applied.count == 1)
    }

    /// Backspace takes a dead key back before it printed anything.
    @Test func backspaceDropsAWaitingDeadKey() {
        var h = Harness(english: .fixtureUSInternational)
        h.type("'")
        h.press(MacKey.delete)
        h.type("ghbdtn ")
        #expect(h.recorder.applied == [Replacement(remove: 6, text: "привет", boundary: .space, switchTo: Self.ru)])
    }

    /// Double Shift on a word ending in a waiting dead key commits it first.
    @Test func doubleShiftCommitsAWaitingDeadKey() {
        var h = Harness(english: .fixtureUSInternational)
        h.type("dc`")
        let fixed = h.doubleShift()
        #expect(fixed)
        #expect(h.recorder.applied == [Replacement(remove: 3, text: "всё", boundary: nil, switchTo: Self.ru, commitDead: true)])
    }

    /// Switched in the middle on the key after a waiting dead key: the dead key is committed and
    /// removed with the start ("gj'" is three characters once the Space made "'" print).
    @Test func midWordSwitchAfterADeadKey() throws {
        var h = Harness(english: .fixtureUSInternational, detector: try Detector.load(directory: BundledDictionaryTests.directory))
        h.engine.correctsMidWord = true
        h.type("gj'n")
        #expect(h.recorder.applied == [Replacement(remove: 3, text: "поэт", boundary: nil, switchTo: Self.ru, commitDead: true)])
    }

    @Test func correctsOnEnter() {
        var h = Harness()
        h.type("ghbdtn\n")
        #expect(h.recorder.applied == [Replacement(remove: 6, text: "привет", boundary: .enter, switchTo: Self.ru)])
    }

    @Test func continuesInNewLayout() {
        var h = Harness()
        h.type("ghbdtn ")
        h.type("как ")
        #expect(h.recorder.applied.count == 1)
        h.layout = Self.ru
        h.type("ьщктштп ")
        #expect(h.recorder.applied.last?.text == "morning")
        #expect(h.recorder.applied.last?.switchTo == Self.us)
    }

    @Test func doubleShiftUndoesCorrection() {
        var h = Harness()
        h.type("ghbdtn ")
        let r1 = h.doubleShift()
        #expect(r1)
        #expect(h.recorder.applied.last == Replacement(remove: 7, text: "ghbdtn ", boundary: nil, switchTo: Self.us))
    }

    @Test func doubleShiftConvertsCurrentWord() {
        var h = Harness()
        h.type("ghbdtn")
        let r2 = h.doubleShift()
        #expect(r2)
        #expect(h.recorder.applied.last == Replacement(remove: 6, text: "привет", boundary: nil, switchTo: Self.ru))
        // A second double Shift restores the original.
        let r3 = h.doubleShift()
        #expect(r3)
        #expect(h.recorder.applied.last == Replacement(remove: 6, text: "ghbdtn", boundary: nil, switchTo: Self.us))
    }

    @Test func doubleShiftConvertsUnknownPreviousWord() {
        var h = Harness()
        h.type("ker ")
        #expect(h.recorder.applied.isEmpty)
        let r4 = h.doubleShift()
        #expect(r4)
        #expect(h.recorder.applied.last == Replacement(remove: 4, text: "лук ", boundary: nil, switchTo: Self.ru))
    }

    @Test func shiftOnBoundarySkips() {
        var h = Harness()
        h.type("ghbdtn ", shiftOnBoundary: true)
        #expect(h.recorder.applied.isEmpty)
    }

    @Test func digitsAndSymbolsInvalidateWord() {
        var h = Harness()
        h.type("ghbdtn123 ")
        h.type("a@ghbdtn ")
        #expect(h.recorder.applied.isEmpty)
    }

    @Test func backspaceEditsWord() {
        var h = Harness()
        h.type("ghbdtnn")
        h.press(MacKey.delete)
        h.type(" ")
        #expect(h.recorder.applied.last?.text == "привет")
    }

    @Test func navigationAndShortcutsResetWord() {
        var h = Harness()
        h.type("ghb")
        h.press(123) // left arrow
        h.type("dtn ")
        h.type("ghb")
        h.press(8, shortcut: true) // Cmd+C
        h.type("dtn ")
        #expect(h.recorder.applied.isEmpty)
    }

    @Test func layoutChangeMidWordResets() {
        var h = Harness()
        h.type("ghb")
        h.layout = Self.ru
        h.type("вет ")
        #expect(h.recorder.applied.isEmpty)
    }

    @Test func idleLifetimeDropsWord() {
        var h = Harness()
        h.type("ghbdtn")
        h.clock += TypingEngine.lifetime + 1
        let r5 = h.doubleShift()
        #expect(!r5)
    }

    @Test func rejectedReplacementKeepsPreviousWord() {
        var h = Harness()
        h.recorder.accept = false
        let swallowed = h.type("ghbdtn ")
        #expect(swallowed.last == false)
        h.recorder.accept = true
        let r6 = h.doubleShift()
        #expect(r6)
        #expect(h.recorder.applied.last == Replacement(remove: 7, text: "привет ", boundary: nil, switchTo: Self.ru))
    }

    @Test func autoSwitchOffStillAllowsManualFix() {
        var h = Harness()
        h.engine.autoSwitch = false
        h.type("ghbdtn ")
        #expect(h.recorder.applied.isEmpty)
        let r7 = h.doubleShift()
        #expect(r7)
    }
}

struct LeadingLetterTests {
    typealias H = TypingEngineTests.Harness

    @Test func convertsLetterBeforeCorrectedWord() {
        var h = H()
        h.type("d ghbdtn ")
        #expect(h.recorder.applied == [Replacement(remove: 8, text: "в привет", boundary: .space, switchTo: TypingEngineTests.ru)])
    }

    @Test func russianLetterBeforeEnglishWord() {
        var h = H()
        h.layout = TypingEngineTests.ru
        h.type("ш ерштл ")
        #expect(h.recorder.applied == [Replacement(remove: 7, text: "i think", boundary: .space, switchTo: TypingEngineTests.us)])
    }

    @Test func keepsWordsOfTheTypedLanguage() {
        var h = H()
        h.type("a ghbdtn ")
        #expect(h.recorder.applied.map(\.text) == ["привет"])
        #expect(h.recorder.applied.first?.remove == 6)
    }

    @Test func onlyRightBeforeTheWord() {
        var h = H()
        h.type("d  ghbdtn ")
        #expect(h.recorder.applied.map(\.remove) == [6])
    }

    @Test func undoRestoresBothAndReportsTheWord() {
        var h = H()
        h.type("d ghbdtn ")
        let undone = h.doubleShift()
        #expect(undone)
        #expect(h.recorder.applied.last == Replacement(remove: 9, text: "d ghbdtn ", boundary: nil, switchTo: TypingEngineTests.us))
        #expect(h.engine.takeRejected() == "ghbdtn")
    }

    @Test func russianPeriodKeyIsPartOfTheWord() {
        var h = H()
        h.type("ghbdtn/ ")
        #expect(h.recorder.applied == [Replacement(remove: 7, text: "привет.", boundary: .space, switchTo: TypingEngineTests.ru)])
    }
}

struct RepeatedDoubleShiftTests {
    @Test func previousWordInManualMode() {
        var h = TypingEngineTests.Harness()
        h.engine.autoSwitch = false
        h.type("ghbdtn ")
        let done = h.doubleShift()
        #expect(done)
        #expect(h.recorder.applied.last == Replacement(remove: 7, text: "привет ", boundary: nil, switchTo: TypingEngineTests.ru))
    }

    /// The case from Sublime: fix, undo, space, double Shift again.
    @Test func wordSurvivesUndoAndSpace() {
        var h = TypingEngineTests.Harness()
        h.engine.autoSwitch = false
        h.type("ghbdtn")
        let fixed = h.doubleShift()
        let undone = h.doubleShift()
        h.type(" ")
        let again = h.doubleShift()
        #expect(fixed && undone && again)
        #expect(h.recorder.applied.last == Replacement(remove: 7, text: "привет ", boundary: nil, switchTo: TypingEngineTests.ru))
        #expect(h.layout == TypingEngineTests.ru)
    }

    @Test func doubleShiftTogglesIndefinitely() {
        var h = TypingEngineTests.Harness()
        h.type("ghbdtn")
        let results = (0..<4).map { _ in h.doubleShift() }
        #expect(results == [true, true, true, true])
        #expect(h.recorder.applied.map(\.text) == ["привет", "ghbdtn", "привет", "ghbdtn"])
    }

    @Test func fixedWordAfterSpaceTogglesBack() {
        var h = TypingEngineTests.Harness()
        h.engine.autoSwitch = false
        h.type("ghbdtn ")
        let fixed = h.doubleShift()
        h.type("") // nothing typed in between
        let undone = h.doubleShift()
        let again = h.doubleShift()
        #expect(fixed && undone && again)
        #expect(h.recorder.applied.map(\.text) == ["привет ", "ghbdtn ", "привет "])
    }

    @Test func restoredWordIsNotAutoCorrected() {
        var h = TypingEngineTests.Harness()
        h.type("ghbdtn")
        let fixed = h.doubleShift()
        let undone = h.doubleShift()
        let swallowed = h.type(" ")
        #expect(fixed && undone)
        #expect(swallowed == [false])
        #expect(h.recorder.applied.count == 2)
    }

    @Test func typingContinuesAfterFix() {
        var h = TypingEngineTests.Harness()
        h.type("ghbdtn")
        let fixed = h.doubleShift()
        h.type("ик")
        let again = h.doubleShift()
        #expect(fixed && again)
        #expect(h.recorder.applied.last?.remove == 8)
        #expect(h.recorder.applied.last?.text == "ghbdtnbr")
    }
}

struct WordExceptionTests {
    @Test func exceptionIsNotCorrected() {
        var h = TypingEngineTests.Harness()
        h.engine.exceptions = ["ghbdtn"]
        let swallowed = h.type("ghbdtn ")
        #expect(swallowed.last == false)
        #expect(h.recorder.applied.isEmpty)
    }

    @Test func exceptionMatchesWithTrailingPunctuation() {
        var h = TypingEngineTests.Harness()
        h.engine.exceptions = ["ghbdtn"]
        h.type("Ghbdtn! ")
        #expect(h.recorder.applied.isEmpty)
    }

    @Test func manualFixStillWorksOnException() {
        var h = TypingEngineTests.Harness()
        h.engine.exceptions = ["ghbdtn"]
        h.type("ghbdtn")
        let done = h.doubleShift()
        #expect(done)
        #expect(h.recorder.applied.last?.text == "привет")
    }

    @Test func undoOfAutomaticCorrectionIsReportedOnce() {
        var h = TypingEngineTests.Harness()
        h.type("ghbdtn ")
        let undone = h.doubleShift()
        #expect(undone)
        let first = h.engine.takeRejected()
        let second = h.engine.takeRejected()
        #expect(first == "ghbdtn")
        #expect(second == nil)
    }

    @Test func exceptionKeyDropsTrailingPunctuation() {
        #expect(TypingEngine.exceptionKey("Ghbdtn,!".unicodeScalars) == "ghbdtn")
        #expect(TypingEngine.exceptionKey("ok".unicodeScalars) == "ok")
        #expect(TypingEngine.exceptionKey("...".unicodeScalars) == "")
    }

    @Test func undoReportsWordWithoutPunctuation() {
        var h = TypingEngineTests.Harness()
        h.type("ghbdtn, ")
        #expect(h.recorder.applied.first?.text == "привет,")
        let undone = h.doubleShift()
        #expect(undone)
        let rejected = h.engine.takeRejected()
        #expect(rejected == "ghbdtn")
    }

    @Test func undoOfManualFixIsNotReported() {
        var h = TypingEngineTests.Harness()
        h.type("ghbdtn")
        let fixed = h.doubleShift()
        let undone = h.doubleShift()
        #expect(fixed && undone)
        let rejected = h.engine.takeRejected()
        #expect(rejected == nil)
    }
}

struct GestureDetectorTests {
    @Test func singleOptionTap() {
        var d = SingleTapDetector()
        let down = d.flagsChanged(pressed: true, otherModifiers: false, now: 0)
        let up = d.flagsChanged(pressed: false, otherModifiers: false, now: 100_000_000)
        #expect(!down && up)
    }

    @Test func optionHeldForShortcutIsNoTap() {
        var d = SingleTapDetector()
        _ = d.flagsChanged(pressed: true, otherModifiers: false, now: 0)
        d.interrupt()
        let up = d.flagsChanged(pressed: false, otherModifiers: false, now: 100_000_000)
        #expect(!up)
    }

    /// ⌃⌥V with ⌃ let go first: the ⌥ still held is no fresh press, and letting it go is no tap.
    @Test func optionLeftOverFromAShortcutIsNoTap() {
        var d = SingleTapDetector()
        _ = d.flagsChanged(pressed: false, otherModifiers: true, now: 0)
        _ = d.flagsChanged(pressed: true, otherModifiers: true, now: 10_000_000)
        d.interrupt()
        _ = d.flagsChanged(pressed: true, otherModifiers: false, now: 200_000_000)
        let up = d.flagsChanged(pressed: false, otherModifiers: false, now: 300_000_000)
        #expect(!up)
        // The next real tap still counts.
        _ = d.flagsChanged(pressed: true, otherModifiers: false, now: 1_000_000_000)
        let tap = d.flagsChanged(pressed: false, otherModifiers: false, now: 1_100_000_000)
        #expect(tap)
    }

    @Test func slowOptionIsNoTap() {
        var d = SingleTapDetector()
        _ = d.flagsChanged(pressed: true, otherModifiers: false, now: 0)
        let up = d.flagsChanged(pressed: false, otherModifiers: false, now: 400_000_000)
        #expect(!up)
    }

    @Test func bothShiftsMakeChord() {
        var d = ShiftChordDetector()
        let a = d.flagsChanged(left: true, right: false, otherModifiers: false)
        let b = d.flagsChanged(left: true, right: true, otherModifiers: false)
        let c = d.flagsChanged(left: false, right: true, otherModifiers: false)
        let done = d.flagsChanged(left: false, right: false, otherModifiers: false)
        #expect(!a && !b && !c && done)
    }

    @Test func oneShiftIsNoChord() {
        var d = ShiftChordDetector()
        _ = d.flagsChanged(left: true, right: false, otherModifiers: false)
        let done = d.flagsChanged(left: false, right: false, otherModifiers: false)
        #expect(!done)
    }

    @Test func typingWithBothShiftsIsNoChord() {
        var d = ShiftChordDetector()
        _ = d.flagsChanged(left: true, right: false, otherModifiers: false)
        d.interrupt()
        _ = d.flagsChanged(left: true, right: true, otherModifiers: false)
        let done = d.flagsChanged(left: false, right: false, otherModifiers: false)
        #expect(!done)
    }
}

struct KeySequencerTests {
    func key(_ code: UInt16) -> HeldKey { HeldKey(keyCode: code, down: true, flags: 0, autorepeat: false) }

    @Test func passesWhenIdle() {
        var s = KeySequencer()
        let r8 = s.user(key(1))
        #expect(r8)
        #expect(s.isIdle)
    }

    @Test func holdsKeysUntilInjectionPasses() {
        var s = KeySequencer()
        s.injected(count: 3)
        let r9 = s.user(key(1))
        #expect(!r9)
        let r10 = s.user(key(2))
        #expect(!r10)
        s.injectedSeen(); s.injectedSeen()
        let r11 = s.takeFlush()
        #expect(r11.isEmpty)
        s.injectedSeen()
        let flushed = s.takeFlush()
        #expect(flushed.map(\.keyCode) == [1, 2])
        #expect(s.replayPending == 2)
        // A new user key waits behind the replays.
        let r12 = s.user(key(3))
        #expect(!r12)
        let r13 = s.replaySeen(flushed[0])
        #expect(r13)
        let r14 = s.replaySeen(flushed[1])
        #expect(r14)
        let r15 = s.takeFlush()
        #expect(r15.map(\.keyCode) == [3])
    }

    @Test func replayBehindNewInjectionIsHeldInOrder() {
        var s = KeySequencer()
        s.injected(count: 1)
        _ = s.user(key(1)) // space that will trigger a new correction
        _ = s.user(key(2))
        s.injectedSeen()
        let flushed = s.takeFlush()
        let r16 = s.replaySeen(flushed[0])
        #expect(r16)
        s.injected(count: 2) // replayed space caused another replacement
        _ = s.user(key(3))
        let r17 = s.replaySeen(flushed[1])
        #expect(!r17)
        s.injectedSeen(); s.injectedSeen()
        let r18 = s.takeFlush()
        #expect(r18.map(\.keyCode) == [2, 3])
    }

    @Test func restoredKeyGoesOutBeforeLaterKeys() {
        var s = KeySequencer()
        _ = s.user(key(49)) // the space that a replacement consumed
        var trigger = key(49)
        trigger.sequence = s.lastSequence
        s.injected(count: 4)
        _ = s.user(key(1))
        _ = s.user(key(2))
        s.cancelInjection(discardHeld: false)
        s.restore(trigger)
        #expect(s.takeFlush().map(\.keyCode) == [49, 1, 2])
    }

    @Test func restoreAfterDiscardIsIgnored() {
        var s = KeySequencer()
        _ = s.user(key(49))
        var trigger = key(49)
        trigger.sequence = s.lastSequence
        s.injected(count: 2)
        _ = s.user(key(1))
        s.cancelInjection(discardHeld: true)
        s.restore(trigger)
        #expect(s.takeFlush().isEmpty)
    }

    @Test func clickDropsTheRestOfAReplacementInFlight() {
        var s = KeySequencer()
        s.injected(count: 4)
        _ = s.user(key(1)) // typed in the old field, held behind the replacement
        let first = s.injectedSeen() // reached the old field before the click
        #expect(first)
        s.discardInFlight()
        #expect(!s.isIdle)
        let rest = (0..<3).map { _ in s.injectedSeen() }
        #expect(rest == [false, false, false])
        #expect(s.isIdle)
        #expect(s.takeFlush().isEmpty)
        let typed = s.user(key(2)) // the new field
        #expect(typed)
        s.injected(count: 2) // the next replacement passes again
        let next = s.injectedSeen()
        #expect(next)
    }

    @Test func timeoutForgetsDroppedEvents() {
        var s = KeySequencer()
        s.injected(count: 3)
        s.discardInFlight()
        s.timeout()
        #expect(s.isIdle)
        s.injected(count: 1)
        let next = s.injectedSeen()
        #expect(next)
    }

    @Test func timeoutReleasesHeldKeys() {
        var s = KeySequencer()
        s.injected(count: 4)
        _ = s.user(key(1))
        s.timeout()
        let r19 = s.takeFlush()
        #expect(r19.map(\.keyCode) == [1])
    }
}

struct ShiftTapDetectorTests {
    @Test func detectsDoubleTap() {
        var d = ShiftTapDetector()
        let ms: UInt64 = 1_000_000
        let r20 = d.flagsChanged(shift: true, otherModifiers: false, now: 0)
        #expect(!r20)
        let r21 = d.flagsChanged(shift: false, otherModifiers: false, now: 80 * ms)
        #expect(!r21)
        let r22 = d.flagsChanged(shift: true, otherModifiers: false, now: 160 * ms)
        #expect(!r22)
        let r23 = d.flagsChanged(shift: false, otherModifiers: false, now: 240 * ms)
        #expect(r23)
    }

    @Test func keyBetweenTapsCancels() {
        var d = ShiftTapDetector()
        let ms: UInt64 = 1_000_000
        _ = d.flagsChanged(shift: true, otherModifiers: false, now: 0)
        _ = d.flagsChanged(shift: false, otherModifiers: false, now: 80 * ms)
        d.interrupt()
        _ = d.flagsChanged(shift: true, otherModifiers: false, now: 160 * ms)
        let r24 = d.flagsChanged(shift: false, otherModifiers: false, now: 240 * ms)
        #expect(!r24)
    }

    @Test func slowTapsIgnored() {
        var d = ShiftTapDetector()
        let ms: UInt64 = 1_000_000
        _ = d.flagsChanged(shift: true, otherModifiers: false, now: 0)
        _ = d.flagsChanged(shift: false, otherModifiers: false, now: 500 * ms)
        _ = d.flagsChanged(shift: true, otherModifiers: false, now: 600 * ms)
        let r25 = d.flagsChanged(shift: false, otherModifiers: false, now: 650 * ms)
        #expect(!r25)
    }
}

/// Double Shift converts what was typed with symbols too; auto-correction still takes only words.
struct SymbolTokenTests {
    typealias H = TypingEngineTests.Harness

    @Test func quoteOnRussianBecomesAt() {
        var h = H()
        h.layout = TypingEngineTests.ru
        h.type("\"")
        let fixed = h.doubleShift()
        #expect(fixed)
        #expect(h.recorder.applied == [Replacement(remove: 1, text: "@", boundary: nil, switchTo: TypingEngineTests.us)])
    }

    @Test func wholeAddress() {
        var h = H()
        h.layout = TypingEngineTests.ru
        h.type("мфынф\"ьфшдюкг")
        let fixed = h.doubleShift()
        #expect(fixed)
        #expect(h.recorder.applied.last?.text == "vasya@mail.ru")
        #expect(h.recorder.applied.last?.remove == 13)
    }

    @Test func afterSpace() {
        var h = H()
        h.layout = TypingEngineTests.ru
        h.type("\" ")
        #expect(h.recorder.applied.isEmpty)
        let fixed = h.doubleShift()
        #expect(fixed)
        #expect(h.recorder.applied == [Replacement(remove: 2, text: "@ ", boundary: nil, switchTo: TypingEngineTests.us)])
    }

    @Test func symbolsAreNotCorrectedAutomatically() {
        var h = H()
        h.type("ghbdtn2 ")
        h.type("ghbdtn@ ")
        #expect(h.recorder.applied.isEmpty)
    }

    @Test func deletingTheSymbolMakesItAWordAgain() {
        var h = H()
        h.type("ghbdtn2")
        h.press(MacKey.delete)
        h.type(" ")
        #expect(h.recorder.applied.map(\.text) == ["привет"])
    }

    @Test func secondDoubleShiftRestores() {
        var h = H()
        h.layout = TypingEngineTests.ru
        h.type("\"")
        _ = h.doubleShift()
        let undone = h.doubleShift()
        #expect(undone)
        #expect(h.recorder.applied.last == Replacement(remove: 1, text: "\"", boundary: nil, switchTo: TypingEngineTests.ru))
        #expect(h.engine.takeRejected() == nil)
    }
}

/// Every key whose character differs between US and Russian - PC, typed alone in either layout,
/// is converted by double Shift to the other layout's character.
struct AllSymbolsTests {
    @Test(arguments: [TypingEngineTests.us, TypingEngineTests.ru])
    func everySymbolKey(from layout: Int) {
        let probe = TypingEngineTests.Harness()
        let other = 1 - layout
        let pairs = KeyLayout.symbolPairs(from: probe.engine.layouts[layout], to: probe.engine.layouts[other])
        #expect(pairs.count >= 15)
        var failed: [String] = []
        for pair in pairs {
            var h = TypingEngineTests.Harness()
            h.layout = layout
            h.press(pair.stroke.keyCode, shift: pair.stroke.shift)
            let fixed = h.doubleShift()
            let expected = Replacement(remove: 1, text: String(pair.target), boundary: nil, switchTo: other)
            if !fixed || h.recorder.applied.last != expected {
                failed.append("\(pair.source)→\(pair.target): \(h.recorder.applied.last?.text ?? "нет замены")")
            }
        }
        #expect(failed.isEmpty, "\(failed)")
    }

    @Test func lonePunctuationIsConverted() {
        var h = TypingEngineTests.Harness()
        h.type(".")
        let fixed = h.doubleShift()
        #expect(fixed)
        #expect(h.recorder.applied.last?.text == "ю")
    }

    @Test func punctuationAfterAWordStays() {
        var h = TypingEngineTests.Harness()
        h.type("ghbdtn,")
        _ = h.doubleShift()
        #expect(h.recorder.applied.last?.text == "привет,")
    }
}
