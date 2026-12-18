import Foundation

/// Lexicon and character model of one language.
public struct LanguageModel: Sendable {
    public let language: Language
    public let lexicon: Lexicon
    /// Proper prefixes of the words, 2 to `prefixLimit` letters: whether a word can still start
    /// this way, for correction in the middle of a word. Empty for old dictionary files.
    public let prefixes: Lexicon
    let ngram: NgramModel
    public static let prefixLimit = 10
    private let vowels: Set<Unicode.Scalar>

    /// - Parameter words: whitespace-separated lowercase words.
    public init(language: Language, words: String) {
        self.init(language: language,
                  wordList: words.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init))
    }

    /// Lexicon and character model built from lowercase words.
    public init<S: Sequence>(language: Language, wordList: S) where S.Element == String {
        let list = Set(wordList)
        self.init(language: language, lexicon: Lexicon(list), prefixes: Self.prefixes(of: list), ngram: NgramModel(words: list))
    }

    /// Lexicon and prefixes from `wordList`, the character model from `modelWords`: a longer
    /// word list adds known words without moving the scores the thresholds were tuned on.
    public init<S: Sequence, T: Sequence>(language: Language, wordList: S, modelWords: T)
        where S.Element == String, T.Element == String {
        let list = Set(wordList)
        self.init(language: language, lexicon: Lexicon(list), prefixes: Self.prefixes(of: list),
                  ngram: NgramModel(words: Set(modelWords)))
    }

    init(language: Language, lexicon: Lexicon, prefixes: Lexicon, ngram: NgramModel) {
        self.language = language
        self.lexicon = lexicon
        self.prefixes = prefixes
        self.ngram = ngram
        self.vowels = language.vowels
    }

    static func prefixes(of words: Set<String>) -> Lexicon {
        var starts: [String] = []
        for word in words {
            let scalars = Array(word.unicodeScalars)
            guard scalars.count > 2 else { continue }
            for length in 2..<min(scalars.count, prefixLimit + 1) {
                starts.append(String(scalars: scalars[..<length]))
            }
        }
        return Lexicon(starts)
    }

    func hasVowel(_ word: String) -> Bool {
        word.unicodeScalars.contains(where: vowels.contains)
    }
}

/// Decides whether a token typed in one layout is a word of the other language.
/// Works on stroke-rendered pairs, so any two layouts of the two languages work.
public struct Detector: Sendable {
    public static let maximumWordLength = 48

    /// Thresholds for words in neither lexicon, decided by the character models.
    public struct Tuning: Sendable, Equatable {
        /// Shorter unknown words are never corrected.
        public var minimumLength = 5
        /// Lowest average log-probability per character of the converted word.
        public var targetScore = -3.30
        /// How much more probable the converted word must be than the typed one.
        public var margin = 1.45
        /// Taken off the typed word's score when it has no vowel or starts with ъ/ь.
        public var shapePenalty = 0.8
        /// A last key that is punctuation as typed and a letter on the target layout reads as the
        /// letter unless that scores this much worse than the known word without it:
        /// "gkjoflm." is "площадью" (−2.69 vs −2.75 for "площадь"), "ghbdtn," is "привет,"
        /// ("приветб" −3.07 vs −1.75).
        public var letterReadingMargin = 0.5
        /// The letter reading competes only when it is a known word.
        public var letterReadingNeedsLexicon = true
        /// Forms in "ю" of known words count as known (`isKnownForm`).
        public var derivesFormsInYu = true

        public init() {}
    }

    /// Thresholds for correction in the middle of a word, before the space.
    public struct MidWordTuning: Sendable, Equatable {
        /// Letters typed before the first check.
        public var minimumLength = 4
        /// Lowest average log-probability per character of the converted start.
        public var targetScore = -3.0
        /// How much more probable the converted start must be than the typed one. Chosen with
        /// `i18n-eval --sweep-mid`: 3 false corrections more on 617k words of text, 1 more on 429k
        /// commands and identifiers, 53 % of wrong-layout words fixed before the space.
        public var margin = 3.0

        public init() {}
    }

    private let english: LanguageModel
    private let russian: LanguageModel
    public var tuning = Tuning()
    public var midWord = MidWordTuning()

    public init(english: LanguageModel, russian: LanguageModel, tuning: Tuning = Tuning()) {
        self.english = english
        self.russian = russian
        self.tuning = tuning
    }

    /// Models from `en.i18nd` and `ru.i18nd` in `directory`, written by `i18n-dict`.
    public static func load(directory: URL, tuning: Tuning = Tuning()) throws -> Detector {
        let english = try DictionaryFile.decode(Data(contentsOf: directory.appendingPathComponent("en.i18nd")),
                                                language: .english)
        let russian = try DictionaryFile.decode(Data(contentsOf: directory.appendingPathComponent("ru.i18nd")),
                                                language: .russian)
        return Detector(english: english, russian: russian, tuning: tuning)
    }

    /// Built-in models; built lazily and thread-safely on first use.
    public static let builtin = Detector(
        english: LanguageModel(language: .english, words: BuiltinWords.english),
        russian: LanguageModel(language: .russian, words: BuiltinWords.russian))

    public func model(_ language: Language) -> LanguageModel {
        language == .english ? english : russian
    }

    /// Average log-probability per character under the language's trigram model (for tools).
    public func characterScore(_ word: String, language: Language) -> Double {
        model(language).ngram.score(word.lowercased())
    }

    private static let dottedSuffixes: Set<String> = Set(
        "com net org edu gov info biz io dev co uk ru su de au fr us doc docx xls xlsx exe dll ini txt pdf png jpg jpeg gif svg ico md log js ts cs css ps1 xml json yml yaml"
            .split(separator: " ").map(String.init))

    /// Abbreviations kept as typed when a period follows: "vs." is not "мы.", "Jr." not "Ок.",
    /// "шт." not "in.", "Св." not "Cd.". Lower-case, without the period.
    private static let abbreviations: [Set<String>] = [
        Set("vs jr sr dr mr mrs ms st etc inc ltd co corp no vol fig approx dept est e.g i.e cf al ed eds".split(separator: " ").map(String.init)),
        Set("св гр шт ст им ул пр др руб тыс млн млрд коп стр рис табл гл кв пер обл мин сек км кг мм см чел".split(separator: " ").map(String.init)),
    ]

    // MARK: Public API

    /// Correction for a whole token (word plus trailing ".,!?;:"), or nil to leave it.
    /// `source` is the token as typed, `target` the same strokes in the other layout.
    public func correctToken(source: [Unicode.Scalar], from: Language,
                             target: [Unicode.Scalar], to: Language) -> String? {
        let count = source.count
        guard count > 0, count <= Self.maximumWordLength, target.count == count, from != to else { return nil }

        let stemEnd = Self.trailingPunctuationStart(source)
        guard stemEnd > 0, !isDottedName(source[..<stemEnd], language: from),
              !Self.isShortCapitals(source[..<stemEnd], language: from),
              !Self.isAbbreviation(source, stemEnd: stemEnd, language: from) else { return nil }
        let sourceLexicon = model(from).lexicon
        // A known word as typed stays: "куб" is not "re," and "hello," is not "руддщб".
        if sourceLexicon.contains(String(scalars: source[..<stemEnd]).lowercased()) {
            return nil
        }
        // An address or a file name typed on the Russian layout, where "ю" is on the period key:
        // "ьщыюкг" is "mos.ru", "кузщкеюзва" is "report.pdf". No word of the dictionary has it.
        if from == .russian && to == .english {
            let end = Self.trailingPunctuationStart(target)
            if end > 0 && Self.isAddress(target[..<end]) { return String(scalars: target) }
        }

        var fallback: String?
        let targetLexicon = model(to).lexicon
        // The keys mean what the intended layout prints: "njuj?" is "того,", "ыфшвю" is "said.",
        // "gjkyjcnm." is "полностью".
        let targetStemEnd = Self.trailingPunctuationStart(target)
        if targetStemEnd > 0,
           let word = correctWord(source: source[..<targetStemEnd], from: from, target: target[..<targetStemEnd], to: to) {
            let replacement = word + String(scalars: target[targetStemEnd...])
            if targetLexicon.contains(word.lowercased()) { return replacement }
            fallback = replacement
        }
        if stemEnd == count { return fallback }

        // Punctuation typed on the source layout that is a letter on the target one: "ghbdtn," is
        // "привет," rather than "приветб", but "cnf;" is "стаж", not "ста;". Prefer the split that
        // gives a known word unless the letter reading scores about as well.
        var letterReading = targetStemEnd > stemEnd && Self.isLexicalWord(target[..<targetStemEnd], language: to)
            ? String(scalars: target[..<targetStemEnd]).lowercased() : nil
        // Only a known letter reading competes with a known word: "ujlf." is "года.", not "годаю".
        let letterKnown = letterReading.map { isKnownForm($0, language: to) } ?? false
        if tuning.letterReadingNeedsLexicon && !letterKnown { letterReading = nil }
        // A capitalized name with attested nominative and genitive (Алексей, Алексея, Алексею).
        // Prefer its dative over an accidental period after a shorter name.
        if to == .russian, source.last == ".", target.first?.properties.isUppercase == true,
           let name = letterReading, name.hasSuffix("ею"), letterKnown,
           targetLexicon.contains(name.dropLast() + "й"), targetLexicon.contains(name.dropLast() + "я") {
            return String(scalars: target)
        }
        for wordEnd in stemEnd...count {
            guard let candidate = correctWord(source: source[..<wordEnd], from: from,
                                              target: target[..<wordEnd], to: to) else { continue }
            let replacement = candidate + String(scalars: source[wordEnd...])
            if targetLexicon.contains(candidate.lowercased()) {
                if wordEnd < targetStemEnd, let letterReading,
                   model(to).ngram.score(letterReading) >= model(to).ngram.score(candidate.lowercased()) - tuning.letterReadingMargin {
                    return String(scalars: target)
                }
                return replacement
            }
            if wordEnd == stemEnd && fallback == nil {
                fallback = replacement
            }
        }
        // No known word without the last keys, but with them a form of a known one: "[jrrt." is
        // "хоккею", not "хокке.".
        if tuning.letterReadingNeedsLexicon && letterKnown && targetStemEnd == count { return String(scalars: target) }
        return fallback
    }

    /// A word of the lexicon, or for Russian a form ending in "ю" of a word whose other forms are
    /// known too, which the subtitle list often lacks: the dative of a noun in "-й" or "-ь"
    /// ("хоккею": хоккей, хоккея; "Игорю": Игорь, Игоря), the accusative or dative of one in "-я"
    /// or "-ие" ("неделю": неделя, недели; "участию": участие, участия), and the instrumental of
    /// a feminine noun in "-ь" ("площадью", "сутью"), told from an infinitive by "-ость" or by its
    /// form in "-и" ("сути"; "играти" is none) and from a masculine noun by its lack of forms in
    /// "-я" and "-ем" ("дня", "гостем"). Two forms, not one: the long tail of the list holds names
    /// and typos ("мирей", "дорогие" is no noun) that would make "мирею" and "дорогию" words.
    func isKnownForm(_ word: String, language: Language) -> Bool {
        let lexicon = model(language).lexicon
        if lexicon.contains(word) { return true }
        guard tuning.derivesFormsInYu, language == .russian, word.hasSuffix("ю"), word.count >= 4 else { return false }
        let stem = word.dropLast()
        if stem.hasSuffix("ь") {
            let base = stem.dropLast()
            var fleeting = base
            if fleeting.count >= 3, "ео".contains(fleeting[fleeting.index(fleeting.endIndex, offsetBy: -2)]) {
                fleeting.remove(at: fleeting.index(fleeting.endIndex, offsetBy: -2))
            }
            let masculine = lexicon.contains(base + "я") || lexicon.contains(base + "ем") || lexicon.contains(base + "ём")
                || lexicon.contains(fleeting + "я")
            return !masculine && lexicon.contains(String(stem))
                && (stem.hasSuffix("ость") || lexicon.contains(base + "и"))
        }
        let genitive = lexicon.contains(stem + "я")
        if lexicon.contains(stem + "ь") && genitive { return true }
        if genitive && lexicon.contains(stem + "и") { return true }
        if stem.hasSuffix("и") && lexicon.contains(stem + "е") && genitive { return true }
        // Not the old form of an adjective or a pronoun: "лучшею" (лучшего), "этою" (этого).
        let base = stem.dropLast()
        return lexicon.contains(stem + "й") && genitive && !lexicon.contains(base + "ого") && !lexicon.contains(base + "его")
    }

    public enum MidWordDecision: Sendable, Equatable {
        /// The start can only be the other language: replace it and switch the layout.
        case switchNow
        /// Not decided: check again on the next key.
        case notYet
        /// No key typed after this can change that: skip the checks until the word ends.
        case never
    }

    /// Correction in the middle of a word: no word of the typed language starts with the keys typed
    /// so far, a word of the other language does ("ghbd" → "прив"), and the character models agree.
    /// `source` and `target` are the same strokes in the two layouts. Runs on every key from the
    /// fourth to the tenth, so it builds no strings until the scores are needed; most words are
    /// settled at the fourth key with `.never`, when the other layout starts no word ("hell" → "рудд").
    public func midWordDecision(source: [Unicode.Scalar], from: Language,
                                target: [Unicode.Scalar], to: Language) -> MidWordDecision {
        let count = source.count
        guard count <= LanguageModel.prefixLimit, target.count == count, from != to else { return .never }
        guard count >= midWord.minimumLength else { return .notYet }
        let sourceModel = model(from), targetModel = model(to)
        guard !sourceModel.prefixes.isEmpty, !targetModel.prefixes.isEmpty else { return .never }
        // An English word may go on after an apostrophe: "don'" → "don't".
        if to == .english && target[count - 1] == "'" { return .notYet }
        // Lasting for the rest of the word: a key that is no letter, or a capital after the first one.
        guard Self.isSourceWord(source[...], from: from, target: target[...], to: to),
              Self.isLexicalWord(target[...], language: to),
              !source.dropFirst().contains(where: { $0.properties.isUppercase }),
              !target.dropFirst().contains(where: { $0.properties.isUppercase }) else { return .never }
        // A start no word has stays one: "рудд" starts no Russian word, nor will "руддщ".
        let targetHash = Lexicon.lowercasedHash(target)
        guard targetModel.prefixes.contains(hash: targetHash) || targetModel.lexicon.contains(hash: targetHash)
        else { return .never }
        let sourceHash = Lexicon.lowercasedHash(source)
        if sourceModel.prefixes.contains(hash: sourceHash) || sourceModel.lexicon.contains(hash: sourceHash) {
            return .notYet
        }
        let targetScore = targetModel.ngram.prefixScore(String(scalars: target).lowercased())
        let sourceScore = sourceModel.ngram.prefixScore(String(scalars: source).lowercased())
        return targetScore >= midWord.targetScore && targetScore - sourceScore >= midWord.margin ? .switchNow : .notYet
    }

    /// `midWordDecision` is `.switchNow`.
    public func switchesEarly(source: [Unicode.Scalar], from: Language, target: [Unicode.Scalar], to: Language) -> Bool {
        midWordDecision(source: source, from: from, target: target, to: to) == .switchNow
    }

    /// "KB", "EV", "NTV", "kB", "EDs", "РФ": short abbreviations, with a capital after the first
    /// letter, collide with words of the other language too often to correct them automatically;
    /// double Shift still converts them.
    static func isShortCapitals(_ word: ArraySlice<Unicode.Scalar>, language: Language) -> Bool {
        word.count >= 2 && word.count <= 4 && word.allSatisfy { language.isLetter($0) } &&
            word.dropFirst().contains { $0.properties.isUppercase }
    }

    /// The stem is an abbreviation of the typed language and a period follows it.
    static func isAbbreviation(_ token: [Unicode.Scalar], stemEnd: Int, language: Language) -> Bool {
        stemEnd < token.count && token[stemEnd] == "." &&
            abbreviations[Int(language.rawValue)].contains(String(scalars: token[..<stemEnd]).lowercased())
    }

    /// An English token that is an address, a file name, a path or an identifier rather than a
    /// word: "name@example.com", "file.exe", "max_value", "v2", "/etc/hosts", "fix/input". A slash
    /// at the end is not enough: "ujlf/" is "года.". For words switched in the middle, which the
    /// boundary rules never saw.
    public func isTechnical(_ token: [Unicode.Scalar]) -> Bool {
        let stem = token[..<Self.trailingPunctuationStart(token)]
        guard stem.contains(where: { Language.english.isLetter($0) }) else { return false }
        for index in stem.indices {
            let scalar = stem[index]
            switch scalar {
            case "@", "_", "\\": return true
            case "/": if index + 1 < stem.endIndex && Language.english.isLetter(stem[index + 1]) { return true }
            default: if scalar.properties.numericType != nil { return true }
            }
        }
        // A file or domain suffix this list knows; any English word after a dot is not enough here:
        // "vfybr.he" is "маникюру".
        guard let lastDot = stem.lastIndex(of: "."), lastDot > stem.startIndex, lastDot < stem.endIndex - 1 else { return false }
        return Self.dottedSuffixes.contains(String(scalars: stem[(lastDot + 1)...]).lowercased())
    }

    /// Only complete, ASCII web addresses and mailboxes. No commands, credentials or numeric hosts.
    static func isAddress(_ token: ArraySlice<Unicode.Scalar>) -> Bool {
        guard token.contains(".") else { return false }
        let text = String(scalars: token)
        guard text.utf8.allSatisfy({ $0 < 128 }) else { return false }
        let scheme = ["https://", "http://"].first { text.lowercased().hasPrefix($0) }
        let parts = text.dropFirst(scheme?.count ?? 0).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard let authority = parts.first, !authority.isEmpty else { return false }
        let mailbox = authority.split(separator: "@", omittingEmptySubsequences: false)
        guard let host = mailbox.last, isDottedAddress(Array(host.unicodeScalars)[...]) else { return false }
        if mailbox.count == 2 {
            let local = mailbox[0]
            return scheme == nil && parts.count == 1 && !local.isEmpty &&
                local.first != "." && local.last != "." && !local.contains("..") &&
                local.allSatisfy { $0.isLetter || $0.isNumber || "._+-".contains($0) }
        }
        guard mailbox.count == 1 else { return false }
        return parts.count == 1 || parts[1].allSatisfy { $0.isLetter || $0.isNumber || "-._~/".contains($0) }
    }

    /// "mos.ru", "www.e1.ru", "report.pdf": labels of Latin letters, digits and hyphens, the first
    /// with two letters at least, the last a domain or file suffix of `dottedSuffixes`.
    static func isDottedAddress(_ token: ArraySlice<Unicode.Scalar>) -> Bool {
        let labels = token.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let first = labels.first, let last = labels.last,
              first.filter({ Language.english.isLetter($0) }).count >= 2,
              dottedSuffixes.contains(String(scalars: last).lowercased()) else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.first != "-" && label.last != "-" && label.allSatisfy { Language.english.isLetter($0) || ("0"..."9").contains($0) || $0 == "-" }
        }
    }

    /// Manual conversion: the correction if there is one, otherwise the stem converted as is.
    public func convertToken(source: [Unicode.Scalar], from: Language,
                             target: [Unicode.Scalar], to: Language) -> String {
        if let corrected = correctToken(source: source, from: from, target: target, to: to) {
            return corrected
        }
        let stemEnd = Self.trailingPunctuationStart(source)
        // Only punctuation was typed ("." for "ю", "?" for ","): the user asks for the other key's character.
        if stemEnd == 0 { return String(scalars: target) }
        return String(scalars: target[..<stemEnd]) + String(scalars: source[stemEnd...])
    }

    // MARK: Word decision

    func correctWord(source: ArraySlice<Unicode.Scalar>, from: Language,
                     target: ArraySlice<Unicode.Scalar>, to: Language) -> String? {
        let count = source.count
        guard count >= 2, count <= Self.maximumWordLength,
              Self.isSourceWord(source, from: from, target: target, to: to),
              Self.isLexicalWord(target, language: to) else { return nil }

        let sourceModel = model(from)
        let targetModel = model(to)
        let sourceWord = String(scalars: source).lowercased()
        let targetWord = String(scalars: target).lowercased()
        if sourceModel.lexicon.contains(sourceWord) {
            return nil
        }
        if !targetModel.lexicon.contains(targetWord) &&
            !isLikelyUnknownWord(sourceWord, targetWord, source: sourceModel, target: targetModel) {
            return nil
        }
        return String(scalars: target)
    }

    private func isLikelyUnknownWord(_ sourceWord: String, _ targetWord: String,
                                     source: LanguageModel, target: LanguageModel) -> Bool {
        guard sourceWord.unicodeScalars.count >= tuning.minimumLength, target.hasVowel(targetWord) else { return false }
        let targetScore = target.ngram.score(targetWord)
        var sourceScore = source.ngram.score(sourceWord)
        if !source.hasVowel(sourceWord) ||
            (source.language == .russian && "ъь".unicodeScalars.contains(sourceWord.unicodeScalars.first!)) {
            sourceScore -= tuning.shapePenalty
        }
        return targetScore >= tuning.targetScore && targetScore - sourceScore >= tuning.margin
    }

    // MARK: Token shape

    /// Letters of the source language, plus keys whose counterpart is a target letter
    /// (on US/ЙЦУКЕН: [ ] ; ' , . ` and their shifted forms).
    static func isSourceWord(_ source: ArraySlice<Unicode.Scalar>, from: Language,
                             target: ArraySlice<Unicode.Scalar>, to: Language) -> Bool {
        var hasLetter = false
        for (s, t) in zip(source, target) {
            if from.isLetter(s) {
                hasLetter = true
            } else if !to.isLetter(t) || s.properties.numericType != nil {
                return false
            }
        }
        return hasLetter
    }

    /// Letters only; English also allows an apostrophe between letters ("don't").
    static func isLexicalWord(_ word: ArraySlice<Unicode.Scalar>, language: Language) -> Bool {
        let first = word.startIndex
        let last = word.endIndex - 1
        for index in word.indices {
            let scalar = word[index]
            if language.isLetter(scalar) { continue }
            guard language == .english, scalar == "'", index > first, index < last,
                  language.isLetter(word[index - 1]), language.isLetter(word[index + 1]) else { return false }
        }
        return true
    }

    static func trailingPunctuationStart(_ token: [Unicode.Scalar]) -> Int {
        var index = token.count
        while index > 0 && Punctuation.isSentence(token[index - 1]) {
            index -= 1
        }
        return index
    }

    /// "file.exe", "example.com", "foo.bar": English tokens with a known suffix after a dot.
    private func isDottedName(_ token: ArraySlice<Unicode.Scalar>, language: Language) -> Bool {
        guard language == .english, let lastDot = token.lastIndex(of: "."),
              lastDot > token.startIndex, lastDot < token.endIndex - 1 else { return false }
        let suffix = String(scalars: token[(lastDot + 1)...]).lowercased()
        return Self.dottedSuffixes.contains(suffix) || english.lexicon.contains(suffix)
    }
}
