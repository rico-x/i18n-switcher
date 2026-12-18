import Foundation
import Testing
@testable import I18NCore

struct DictionaryFileTests {
    let model = LanguageModel(language: .russian, words: "привет мир кластер сервер")

    @Test func roundTrip() throws {
        let decoded = try DictionaryFile.decode(DictionaryFile.encode(model), language: .russian)
        #expect(decoded.lexicon.count == 4)
        #expect(decoded.lexicon.contains("кластер"))
        #expect(!decoded.lexicon.contains("клaстер"))
        #expect(decoded.ngram.score("сервер") == model.ngram.score("сервер"))
        #expect(decoded.ngram.score("абвгд") == model.ngram.score("абвгд"))
    }

    @Test func rejectsBadFiles() {
        let data = DictionaryFile.encode(model)
        #expect(throws: DictionaryFile.Failure.wrongLanguage) { try DictionaryFile.decode(data, language: .english) }
        #expect(throws: DictionaryFile.Failure.truncated) { try DictionaryFile.decode(data.dropLast(4), language: .russian) }
        #expect(throws: DictionaryFile.Failure.notADictionary) {
            try DictionaryFile.decode(Data(repeating: 0, count: 64), language: .russian)
        }
    }
}

/// The dictionaries the app ships (Resources/dict, built by i18n-dict).
struct BundledDictionaryTests {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/dict")

    let detector: Detector

    init() throws {
        detector = try Detector.load(directory: Self.directory)
    }

    func token(_ typed: String, _ language: Language) -> String? {
        let (from, to): (KeyLayout, KeyLayout) = language == .english
            ? (.fixtureUS, .fixtureRussianPC) : (.fixtureRussianPC, .fixtureUS)
        guard let strokes = from.strokes(for: typed), let target = to.scalars(strokes) else { return nil }
        return detector.correctToken(source: Array(typed.unicodeScalars), from: language, target: target, to: language.opposite)
    }

    @Test func sizes() {
        #expect(detector.model(.english).lexicon.count > 40_000)
        #expect(detector.model(.russian).lexicon.count > 40_000)
    }

    @Test(arguments: [
        ("gkjoflm.", Language.english, "площадью"),
        ("ujlf/", .english, "года."),
        ("njuj?", .english, "того,"),
        ("rkfcnth", .english, "кластер"),
        ("ыфшвю", .russian, "said."),
        ("еру", .russian, "the"),
        ("ыыр", .russian, "ssh"),
        // The period key from the US position stays a period unless the letter makes a known form.
        ("ujlf.", .english, "года."),
        ("jy.", .english, "он."),
        ("[jrrt.", .english, "хоккею"),
        ("cnf;", .english, "стаж"),
        ("vbht.", .english, "мире."),
        ("ljhjub.", .english, "дороги."),
        ("cenm.", .english, "сутью"),
        // Addresses and file names typed on the Russian layout.
        ("ьщыюкг", .russian, "mos.ru"),
        ("нфтвучюкг", .russian, "yandex.ru"),
        ("цццюу1юкг", .russian, "www.e1.ru"),
        ("кузщкеюзва", .russian, "report.pdf"),
        ("Пщщпдуюсщь", .russian, "Google.com"),
    ])
    func corrects(_ typed: String, _ language: Language, _ expected: String) {
        #expect(token(typed, language) == expected)
    }

    /// Forms in "ю" of known words that the subtitle list lacks, and words that only look like them.
    @Test(arguments: [
        ("хоккею", true), ("николаю", true), ("неделю", true), ("участию", true), ("площадью", true), ("сутью", true),
        ("годаю", false), ("лучшею", false), ("этою", false), ("игратью", false), ("удалосью", false), ("денью", false),
        ("мирею", false), ("дорогию", false), ("женщиню", false),
    ])
    func knowsRussianFormsInYu(_ word: String, _ known: Bool) {
        #expect(detector.isKnownForm(word, language: .russian) == known)
    }

    /// Correct words that collide with a word of the other language stay as typed.
    @Test(arguments: [("руку", Language.russian), ("рук", .russian), ("csh", .english), ("kubectl", .english),
                      ("the", .english), ("Windows", .english),
                      // "ю" inside a word: "pl.c", "k.rc", "rf.ne" are no addresses.
                      ("плюс", .russian), ("люкс", .russian), ("каюту", .russian), ("mos.ru", .english)])
    func preserves(_ typed: String, _ language: Language) {
        #expect(token(typed, language) == nil)
    }

    /// Abbreviations with their period stay: "vs." is not "мы.", "шт." is not "in.". Without the
    /// period they are corrected as any other word.
    @Test(arguments: [("vs.", Language.english), ("Jr.", .english), ("etc.", .english), ("e.g.", .english),
                      ("шт.", .russian), ("Св.", .russian), ("гр.", .russian), ("руб.,", .russian)])
    func keepsAbbreviations(_ typed: String, _ language: Language) {
        #expect(token(typed, language) == nil)
    }

    @Test func abbreviationsNeedThePeriod() {
        #expect(token("vs", .english) == "мы")
        #expect(token("vs,", .english) == "мы,")
    }

    @Test(arguments: ["name@example.com", "file.exe", "max_value", "v2", "/etc/hosts", "fix/input", "C:\\Users", "README.md"])
    func technicalTokens(_ token: String) {
        #expect(detector.isTechnical(Array(token.unicodeScalars)))
    }

    @Test(arguments: ["ujlf/", "hello", "don't", "ghbdtn,", "привет", "Hello!", "e.g."])
    func wordsAreNotTechnical(_ token: String) {
        #expect(!detector.isTechnical(Array(token.unicodeScalars)))
    }

    /// Fragments and abbreviations that are common words typed on the wrong layout are not English words.
    @Test(arguments: ["ns", "lf", "vs", "ll", "re"])
    func dropsCollidingFragments(_ word: String) {
        #expect(!detector.model(.english).lexicon.contains(word))
    }
}

/// Correction in the middle of a word with the shipped dictionaries, typed into a simulated field.
struct MidWordTests {
    static let us = 0, ru = 1
    var engine: TypingEngine
    var layout = MidWordTests.us
    var text: [Unicode.Scalar] = []
    var clock: UInt64 = 1_000_000_000
    /// Index of the key that triggered each replacement, or -1 for a boundary or double Shift.
    var corrections: [(key: Int, replacement: Replacement)] = []

    init() throws {
        engine = TypingEngine(detector: try Detector.load(directory: BundledDictionaryTests.directory))
        engine.setLayouts([.fixtureUS, .fixtureRussianPC])
        engine.correctsMidWord = true
    }

    var shown: String { String(String.UnicodeScalarView(text)) }

    private mutating func edit(_ replacement: Replacement, key: Int) -> Bool {
        text.removeLast(min(replacement.remove, text.count))
        text.append(contentsOf: replacement.text.unicodeScalars)
        if replacement.boundary == .space { text.append(" ") }
        if let target = replacement.switchTo { layout = target }
        corrections.append((key, replacement))
        return true
    }

    /// Types the keys of `typed` as they are on `on`, whatever layout is selected meanwhile.
    mutating func type(_ typed: String, on: Int) {
        let keys = engine.layouts[on]
        for (index, scalar) in typed.unicodeScalars.enumerated() {
            let stroke = keys.stroke(for: scalar)!
            clock += 80_000_000
            var pending: Replacement?
            let swallowed = engine.keyDown(KeyEventInfo(keyCode: stroke.keyCode, shift: stroke.shift, timestamp: clock),
                                           layout: layout) { pending = $0; return true }
            if let pending { _ = edit(pending, key: stroke.keyCode == MacKey.space ? -1 : index) }
            if !swallowed { text.append(engine.layouts[layout].scalar(stroke)!) }
        }
    }

    mutating func doubleShift() -> Bool {
        clock += 300_000_000
        var pending: Replacement?
        guard engine.fixLast(now: clock, apply: { pending = $0; return true }), let pending else { return false }
        return edit(pending, key: -1)
    }

    @Test(arguments: [("ghbdtn ", "привет "), ("rkfcnth ", "кластер "), ("ntcnbhjdfybt ", "тестирование "),
                      ("руддщ ", "hello "), ("цщкдв ", "world ")])
    mutating func correctsBeforeTheSpace(_ typed: String, _ expected: String) {
        let from = typed.unicodeScalars.first!.value < 0x80 ? Self.us : Self.ru
        layout = from
        type(typed, on: from)
        #expect(shown == expected)
        #expect(corrections.count == 1)
        #expect(corrections.first.map { $0.key >= 3 && $0.key < typed.unicodeScalars.count - 1 } == true)
        #expect(layout != from)
    }

    @Test(arguments: ["hello ", "kubectl ", "the ", "Windows ", "nginx ", "systemctl ", "привет ", "кластер ", "Кутузова "])
    mutating func leavesWordsAsTyped(_ typed: String) {
        layout = typed.unicodeScalars.first!.value < 0x80 ? Self.us : Self.ru
        type(typed, on: layout)
        #expect(shown == typed)
        #expect(corrections.isEmpty)
    }

    @Test mutating func doubleShiftInTheMiddleRestoresTheWord() {
        type("ghbdt", on: Self.us)
        #expect(layout == Self.ru)
        #expect(doubleShift())
        #expect(shown == "ghbdt")
        #expect(layout == Self.us)
        // Typed on as the user wants: nothing after the switch and its undo.
        type("n ", on: Self.us)
        #expect(shown == "ghbdtn ")
        #expect(corrections.count == 2)
    }

    @Test mutating func doubleShiftAfterTheSpaceRestoresTheWord() {
        type("ghbdtn ", on: Self.us)
        #expect(shown == "привет ")
        #expect(doubleShift())
        #expect(shown == "ghbdtn ")
        #expect(layout == Self.us)
        #expect(engine.takeRejected() == "ghbdtn")
    }

    @Test mutating func oneLetterWordBeforeIt() {
        type("d Vjcrdt ", on: Self.us)
        #expect(shown == "в Москве ")
        #expect(layout == Self.ru)
    }

    @Test mutating func exceptionsAreNotCorrectedEarly() {
        engine.exceptions = ["ghbdtn"]
        type("ghbdtn ", on: Self.us)
        #expect(shown == "ghbdtn ")
        #expect(corrections.isEmpty)
    }

    @Test func lowercasedHashMatchesTheLexicon() {
        for word in ["Привет", "ЁЛКА", "hello", "Don't", "ÉCOLE", "straße", "Ωmega", "🙂x"] {
            #expect(Lexicon.lowercasedHash(Array(word.unicodeScalars)) == Lexicon.hash(word.lowercased()), "\(word)")
        }
    }

    @Test func decisionsSettleEarly() {
        let detector = engine.detector
        func decide(_ typed: String, _ from: KeyLayout, _ to: KeyLayout) -> Detector.MidWordDecision {
            let strokes = from.strokes(for: typed)!
            return detector.midWordDecision(source: from.scalars(strokes)!, from: from.language!,
                                            target: to.scalars(strokes)!, to: to.language!)
        }
        #expect(decide("hell", .fixtureUS, .fixtureRussianPC) == .never)
        #expect(decide("ghb", .fixtureUS, .fixtureRussianPC) == .notYet)
        #expect(decide("ghbd", .fixtureUS, .fixtureRussianPC) == .switchNow)
        #expect(decide("вщтэ", .fixtureRussianPC, .fixtureUS) == .notYet) // "don'"
        #expect(decide("ghBD", .fixtureUS, .fixtureRussianPC) == .never)
    }

    /// A word switched in the middle that ends as an address, a file name or an identifier goes
    /// back as typed at the boundary, with its layout; double Shift then converts it by hand.
    @Test(arguments: ["ghbdtn.exe ", "ghbdtn@example.com ", "ghbdtn_123 ", "ghbdtn/src "])
    mutating func technicalTokenGoesBackAtTheBoundary(_ typed: String) {
        type(typed, on: Self.us)
        #expect(shown == typed)
        #expect(layout == Self.us)
        #expect(corrections.count == 2)
        #expect(corrections.last?.replacement.boundary == .space)
    }

    @Test mutating func technicalTokenCanBeConvertedByHand() {
        type("ghbdtn.exe ", on: Self.us)
        #expect(doubleShift())
        #expect(shown == "приветюучу ")
    }

    /// The other way the token is English and stays converted: "руддщ123" is "hello123".
    @Test mutating func englishIdentifierStaysConverted() {
        layout = Self.ru
        type("руддщ123 ", on: Self.ru)
        #expect(shown == "hello123 ")
        #expect(layout == Self.us)
    }

    /// Keys after the switch type what the new layout has for them, also at the end of the word.
    /// While the word is typed the keys after the switch print the new layout; on the space the
    /// last ones are read as typed, as a correction on the boundary would read them.
    @Test mutating func keysAfterTheSwitchFollowTheNewLayout() {
        type("ghbdtn,", on: Self.us)
        #expect(shown == "приветб")
        type(" ", on: Self.ru)
        #expect(shown == "привет, ")
    }

    @Test mutating func punctuationAfterTheSwitchCanStayALetter() {
        engine.correctsPunctuationAfterSwitch = false
        type("ghbdtn, ", on: Self.us)
        #expect(shown == "приветб ")
    }

    /// A word known with the letter keeps it: "площадью", "люблю".
    @Test mutating func knownWordAfterTheSwitchKeepsTheLetter() {
        type("gkjoflm. ", on: Self.us)
        #expect(shown == "площадью ")
    }

    @Test mutating func offByDefault() {
        engine.correctsMidWord = false
        type("ghbdtn", on: Self.us)
        #expect(corrections.isEmpty)
        type(" ", on: Self.us)
        #expect(shown == "привет ")
    }
}
