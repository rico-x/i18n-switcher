import Testing
@testable import I18NCore

/// Detector decisions on words rendered from keystrokes.
struct DetectorTests {
    let detector = Detector.builtin

    func layouts(_ language: Language) -> (KeyLayout, KeyLayout) {
        language == .english ? (.fixtureUS, .fixtureRussianPC) : (.fixtureRussianPC, .fixtureUS)
    }

    /// Renders `typed` as strokes in the source layout and the same strokes in the other one.
    func rendered(_ typed: String, _ language: Language) -> ([Unicode.Scalar], [Unicode.Scalar])? {
        let (from, to) = layouts(language)
        guard let strokes = from.strokes(for: typed), let target = to.scalars(strokes) else { return nil }
        return (Array(typed.unicodeScalars), target)
    }

    func word(_ typed: String, _ language: Language) -> String? {
        guard let (source, target) = rendered(typed, language) else { return nil }
        return detector.correctWord(source: source[...], from: language, target: target[...], to: language.opposite)
    }

    func token(_ typed: String, _ language: Language) -> String? {
        guard let (source, target) = rendered(typed, language) else { return nil }
        return detector.correctToken(source: source, from: language, target: target, to: language.opposite)
    }

    @Test(arguments: [
        ("ghbdtn", Language.english, "привет"),
        ("Ghbdtn", .english, "Привет"),
        ("GHBDTN", .english, "ПРИВЕТ"),
        ("пщщв", .russian, "good"),
        ("ьщктштп", .russian, "morning"),
        ("вщтэе", .russian, "don't"),
        ("k.,jdm", .english, "любовь"),
        ("c[tvf", .english, "схема"),
        ("цфдлфишдшен", .russian, "walkability"),
        ("fdnjyjvyjcnm", .english, "автономность"),
    ])
    func corrects(_ typed: String, _ language: Language, _ expected: String) {
        #expect(word(typed, language) == expected)
    }

    @Test(arguments: [
        ("привет", Language.russian),
        ("Windows", .english),
        ("programming", .english),
        ("someone@example.com", .english),
        ("https://example.com", .english),
        ("ghbdtn123", .english),
        ("XKCD", .english),
        ("walkability", .english),
        ("автономность", .russian),
        ("z", .english),
        (String(repeating: "z", count: Detector.maximumWordLength + 1), .english),
    ])
    func preserves(_ typed: String, _ language: Language) {
        #expect(word(typed, language) == nil)
    }

    @Test(arguments: [
        ("ghbdtn,", Language.english, "привет,"),
        ("пщщв!", .russian, "good!"),
        ("k.,jdm.", .english, "любовь."),
        ("e;by...", .english, "ужин..."),
        ("uhb,!", .english, "гриб!"),
        // The keys mean what the intended layout prints.
        ("gj.", .english, "пою"),
        ("ghbdtn?", .english, "привет,"),
        ("ghbdtn/", .english, "привет."),
        ("ерштлю", .russian, "think."),
    ])
    func correctsToken(_ typed: String, _ language: Language, _ expected: String) {
        #expect(token(typed, language) == expected)
    }

    @Test(arguments: ["foo.bar", "ghbdtn.exe", "someone@example.com", "https://example.com", "correct."])
    func preservesToken(_ typed: String) {
        #expect(token(typed, .english) == nil)
    }

    @Test func convertsTokenManually() throws {
        // Shift+/ is "," on ЙЦУКЕН.
        let (source, target) = try #require(rendered("ghbdtn!?", .english))
        #expect(detector.convertToken(source: source, from: .english, target: target, to: .russian) == "привет!,")
    }

    @Test func shortAbbreviationsStay() {
        #expect(token("KB", .english) == nil)
        #expect(token("kB", .english) == nil)
        #expect(token("NTV", .english) == nil)
        #expect(token("Ghbdtn", .english) == "Привет")
        #expect(token("GHBDTN", .english) == "ПРИВЕТ")
    }

    @Test func fixtureMapsPunctuationLikeRussianPC() throws {
        let strokes = try #require(KeyLayout.fixtureUS.strokes(for: "`[]{} /? @#$^&|"))
        let converted = try #require(KeyLayout.fixtureRussianPC.scalars(strokes))
        #expect(String(scalars: converted) == "ёхъХЪ ., \"№;:?/")
    }
}

struct TransformTests {
    @Test func convertSelection() {
        let us = KeyLayout.fixtureUS, ru = KeyLayout.fixtureRussianPC
        #expect(Transforms.convertSelection("ghbdtn rfr ltkf&", first: us, second: ru) == "привет как дела?")
        #expect(Transforms.convertSelection("ghbdtn!\r\nпщщв", first: us, second: ru) == "привет!\r\ngood")
        #expect(Transforms.convertSelection("🙂 123", first: us, second: ru) == "🙂 123")
    }

    /// U.S. International: dead keys convert by what they print, back alone ("~", not "˜").
    @Test func convertSelectionWithDeadKeys() {
        let us = KeyLayout.fixtureUSInternational, ru = KeyLayout.fixtureRussianPC
        #expect(Transforms.convertSelection("'nfg \"nfg dc`", first: us, second: ru) == "этап Этап всё")
        #expect(Transforms.convertSelection("˜krf", first: us, second: ru) == "Ёлка")
        #expect(Transforms.convertSelection("этап Ёлка", first: us, second: ru) == "'nfg ~krf")
    }

    @Test func toggleCase() {
        #expect(Transforms.toggleCase("Hello, Привет 123!") == "hELLO, пРИВЕТ 123!")
    }

    @Test func transliterate() {
        #expect(Transforms.transliterate("Привет, Щука! ЁЖ и подъём.") == "Privet, Shchuka! YOZH i podyom.")
        #expect(Transforms.transliterate("РЕЗЮМЕ / Resume 123 🙂") == "REZYUME / Resume 123 🙂")
    }

    @Test func cycleCase() {
        #expect(Transforms.cycleCase("пРИВЕТ") == "Привет")
        #expect(Transforms.cycleCase("hELLO wORLD") == "Hello World")
        #expect(Transforms.cycleCase("пРИВЕТ, как дела") == "Привет, как дела")
        #expect(Transforms.cycleCase("пРИВЕТ КАК ДЕЛА") == "Привет как дела")
        #expect(Transforms.cycleCase("привет. как дела? хорошо") == "Привет. Как дела? Хорошо")
        #expect(Transforms.cycleCase("Привет. Как дела? Хорошо") == "ПРИВЕТ. КАК ДЕЛА? ХОРОШО")
        #expect(Transforms.cycleCase("ПРИВЕТ. КАК ДЕЛА? ХОРОШО") == "привет. как дела? хорошо")
        #expect(Transforms.cycleCase("Hello World") == "HELLO WORLD")
        #expect(Transforms.cycleCase("2 яблока\nи груша") == "2 яблока\nИ груша")
        #expect(Transforms.cycleCase("🙂 123") == "🙂 123")
    }

    @Test func transliterateBack() {
        let russian = LanguageModel(language: .russian, words: """
            привет это есть чайка день подъезд счет новые мой ты район мясо отсюда царь съезд
            """)
        func back(_ text: String) -> String { Transforms.transliterateSelection(text, russian: russian) }
        #expect(back("privet") == "привет")
        #expect(back("Privet, mir!") == "Привет, мир!")
        #expect(back("eto") == "это")
        #expect(back("yest'") == "есть")
        #expect(back("chaika") == "чайка")
        #expect(back("den") == "день")
        #expect(back("podezd") == "подъезд")
        #expect(back("schet") == "счет")
        #expect(back("novye") == "новые")
        #expect(back("moy") == "мой")
        #expect(back("ty") == "ты")
        #expect(back("rayon") == "район")
        #expect(back("myaso") == "мясо")
        #expect(back("otsyuda") == "отсюда")
        #expect(back("SSSR") == "СССР")
        #expect(back("Shchuka zhuk") == "Щука жук")
        #expect(back("привет") == "privet")
        #expect(back("Привет, John") == "Privet, John")
        #expect(back("privet, Иван") == "привет, Иван")
        #expect(back("123 🙂") == "123 🙂")
        // Without a lexicon, the preferred spellings.
        #expect(Transforms.transliterateSelection("privet kak dela") == "привет как дела")
        #expect(Transforms.transliterateSelection("dobryy den'") == "добрый день")
    }

    @Test func roundTrip() {
        let words = "привет как дела день съезд чайка щука ёлка объём новый мой район отсюда шахматы"
        let russian = LanguageModel(language: .russian, words: words)
        for word in words.split(separator: " ").map(String.init) {
            let latin = Transforms.transliterateSelection(word, russian: russian)
            #expect(Transforms.transliterateSelection(latin, russian: russian).replacingOccurrences(of: "ё", with: "е")
                    == word.replacingOccurrences(of: "ё", with: "е"), "\(word) → \(latin)")
        }
    }
}
