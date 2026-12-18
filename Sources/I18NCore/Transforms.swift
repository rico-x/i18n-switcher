/// Transforms of selected text: layout, case and transliteration.
public enum Transforms {
    /// Converts text between two layouts, deciding the source layout by the last letter seen.
    public static func convertSelection(_ text: String, first: KeyLayout, second: KeyLayout) -> String {
        guard let firstLanguage = first.language, let secondLanguage = second.language else { return text }
        var fromFirst = true
        for scalar in text.unicodeScalars {
            if firstLanguage.isLetter(scalar) { fromFirst = true; break }
            if secondLanguage.isLetter(scalar) { fromFirst = false; break }
        }

        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if firstLanguage.isLetter(scalar) { fromFirst = true }
            else if secondLanguage.isLetter(scalar) { fromFirst = false }
            let (from, to) = fromFirst ? (first, second) : (second, first)
            if let stroke = from.stroke(for: scalar) ?? from.deadStroke(for: scalar), let converted = to.standaloneScalar(stroke) {
                result.append(converted)
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }

    /// Manual, directional mapping between any two installed key tables. No language
    /// model required. Unmapped characters (including emoji) are preserved.
    public static func mapKeys(_ text: String, from: KeyLayout, to: KeyLayout) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if let stroke = from.stroke(for: scalar) ?? from.deadStroke(for: scalar),
               let mapped = to.standaloneScalar(stroke) {
                result.append(mapped)
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }

    public static func toggleCase(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            let properties = scalar.properties
            result += properties.isUppercase ? properties.lowercaseMapping : properties.uppercaseMapping
        }
        return result
    }

    // MARK: Case

    /// Next case of a selection, so repeated presses cycle: lower → Sentence → UPPER → lower.
    /// Words typed with Caps Lock on ("пРИВЕТ", "hELLO wORLD") are fixed first: "Привет", "Hello World".
    public static func cycleCase(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var hasUpper = false, hasLower = false
        for scalar in scalars {
            if scalar.properties.isUppercase { hasUpper = true } else if scalar.properties.isLowercase { hasLower = true }
        }
        guard hasUpper || hasLower else { return text }
        let words = letterRuns(scalars)
        if words.contains(where: { isCapsLockWord(scalars[$0]) }) {
            var result = scalars
            for run in words where isCapsLockWord(scalars[run]) || scalars[run].allSatisfy({ !$0.properties.isLowercase }) {
                for index in run { result[index] = invertedCase(scalars[index]) }
            }
            return String(String.UnicodeScalarView(result))
        }
        if !hasUpper { return sentenceCase(text) }
        if !hasLower { return text.lowercased() }
        return text.uppercased()
    }

    /// Lower case, with a capital at the start and after ". ", "! ", "? " and line breaks.
    public static func sentenceCase(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        var capitalize = true, sawEnd = false
        for scalar in text.lowercased().unicodeScalars {
            if scalar.properties.isLowercase || scalar.properties.isUppercase {
                if capitalize {
                    result.append(contentsOf: scalar.properties.uppercaseMapping.unicodeScalars)
                    capitalize = false
                } else {
                    result.append(scalar)
                }
                sawEnd = false
                continue
            }
            result.append(scalar)
            if scalar == "." || scalar == "!" || scalar == "?" || scalar == "…" {
                sawEnd = true
            } else if scalar == "\n" || scalar == "\r" {
                capitalize = true
            } else if scalar.properties.isWhitespace {
                if sawEnd { capitalize = true }
            } else if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                // A digit or an uncased letter starts the sentence too: "2 яблока" stays.
                capitalize = false
                sawEnd = false
            }
        }
        return String(result)
    }

    /// "пРИВЕТ": a lower-case letter, then only capitals.
    private static func isCapsLockWord(_ word: ArraySlice<Unicode.Scalar>) -> Bool {
        guard word.count >= 2, let first = word.first, first.properties.isLowercase else { return false }
        return word.dropFirst().allSatisfy { $0.properties.isUppercase }
    }

    private static func invertedCase(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        let properties = scalar.properties
        let mapped = properties.isUppercase ? properties.lowercaseMapping : properties.uppercaseMapping
        let mappedScalars = mapped.unicodeScalars
        return mappedScalars.count == 1 ? mappedScalars.first! : scalar
    }

    /// Index ranges of runs of cased letters.
    private static func letterRuns(_ scalars: [Unicode.Scalar]) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        var start: Int?
        for index in scalars.indices {
            let cased = scalars[index].properties.isUppercase || scalars[index].properties.isLowercase
            if cased, start == nil { start = index }
            if !cased, let begin = start {
                runs.append(begin..<index)
                start = nil
            }
        }
        if let start { runs.append(start..<scalars.count) }
        return runs
    }

    // MARK: Transliteration

    /// Transliterates a selection the other way: Cyrillic to Latin when Cyrillic letters are the
    /// majority ("привет" → "privet"), otherwise Latin to Cyrillic ("privet" → "привет").
    /// With `russian`, the Latin spellings that read several ways ("y", "e", "ts", "i", a dropped
    /// soft sign) are resolved to a word of its lexicon: "eto" → "это", "chaika" → "чайка", "den" → "день".
    public static func transliterateSelection(_ text: String, russian: LanguageModel? = nil) -> String {
        var cyrillic = 0, latin = 0
        for scalar in text.unicodeScalars {
            if Language.russian.isLetter(scalar) { cyrillic += 1 } else if Language.english.isLetter(scalar) { latin += 1 }
        }
        if cyrillic == 0 && latin == 0 { return text }
        return cyrillic >= latin ? transliterate(text) : cyrillicFromLatin(text, russian: russian)
    }

    /// Latin to Cyrillic, word by word; anything but Latin letters and apostrophes stays.
    public static func cyrillicFromLatin(_ text: String, russian: LanguageModel? = nil) -> String {
        let scalars = Array(text.unicodeScalars)
        var result = ""
        var index = 0
        while index < scalars.count {
            guard isLatinLetter(scalars[index]) else {
                result.unicodeScalars.append(scalars[index])
                index += 1
                continue
            }
            var end = index
            while end < scalars.count,
                  isLatinLetter(scalars[end]) || (isApostrophe(scalars[end]) && end > index) { end += 1 }
            result += cyrillicWord(Array(scalars[index..<end]), russian: russian)
            index = end
        }
        return result
    }

    private static func isLatinLetter(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 0x41 && scalar.value <= 0x5A) || (scalar.value >= 0x61 && scalar.value <= 0x7A)
    }

    private static func isApostrophe(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "'" || scalar == "\u{2019}"
    }

    /// Spellings that take several Latin letters, longest first.
    private static let digraphs: [(String, String)] = [
        ("shch", "щ"), ("sch", "щ"), ("zh", "ж"), ("kh", "х"), ("ts", "ц"), ("ch", "ч"), ("sh", "ш"),
        ("yo", "ё"), ("yu", "ю"), ("ya", "я"), ("ye", "е"), ("jo", "ё"), ("ju", "ю"), ("ja", "я"),
    ]
    private static let letters: [Character: [String]] = [
        "a": ["а"], "b": ["б"], "c": ["ц", "к", "с"], "d": ["д"], "e": ["е", "э"], "f": ["ф"], "g": ["г"],
        "h": ["х"], "i": ["и", "й"], "j": ["й", "дж"], "k": ["к"], "l": ["л"], "m": ["м"], "n": ["н"],
        "o": ["о"], "p": ["п"], "q": ["к"], "r": ["р"], "s": ["с"], "t": ["т"], "u": ["у"], "v": ["в"],
        "w": ["в"], "x": ["кс", "х"], "z": ["з"], "'": ["ь", "ъ"], "\u{2019}": ["ь", "ъ"],
    ]
    private static let latinConsonants = Set("bcdfghjklmnpqrstvwxz")
    private static let cyrillicConsonants = Set("бвгджзйклмнпрстфхцчшщ".unicodeScalars)

    /// One Latin word: the first reading, in order of preference, that is a word of the lexicon,
    /// unless a later one is clearly more likely to the character model; the search is cut wherever
    /// the Cyrillic so far starts no word. Without a word, the preferred reading.
    private static func cyrillicWord(_ word: [Unicode.Scalar], russian: LanguageModel?) -> String {
        let lower = word.map { Character(String($0).lowercased()) }
        var preferred = ""
        var position = 0
        while position < lower.count {
            let option = readings(lower, at: position)[0]
            preferred += option.1
            position += option.0
        }
        var found: String?
        var foundScore = -Double.infinity
        var hits = 0
        if let russian, !russian.prefixes.isEmpty {
            var budget = 20_000
            var built = String.UnicodeScalarView()
            func startsAWord(_ text: String, length: Int) -> Bool {
                length < 2 || length > LanguageModel.prefixLimit
                    || russian.prefixes.contains(text) || russian.lexicon.contains(text)
            }
            func search(_ position: Int) -> Bool {
                budget -= 1
                if budget < 0 { return false }
                if position == lower.count {
                    let text = String(built)
                    guard russian.lexicon.contains(text) else { return false }
                    // The preferred reading unless another is clearly more likely: "ego" stays
                    // "его" (−2.70 vs "эго" −2.51), "eto" is "это" (−3.09 vs "ето" −4.03).
                    let score = russian.ngram.score(text)
                    if found == nil || score >= foundScore + 0.5 {
                        found = text
                        foundScore = score
                    }
                    hits += 1
                    return hits >= 16
                }
                for (length, output) in readings(lower, at: position) {
                    // A soft or hard sign the Latin spelling dropped: "den" is "день", "podezd" "подъезд".
                    let signs: [String] = output.unicodeScalars.last.map(cyrillicConsonants.contains) == true
                        ? ["", "ь", "ъ"] : [""]
                    for sign in signs {
                        let mark = built.count
                        built.append(contentsOf: (output + sign).unicodeScalars)
                        if startsAWord(String(built), length: built.count), search(position + length) { return true }
                        built.removeSubrange(built.index(built.startIndex, offsetBy: mark)...)
                        if budget < 0 { return false }
                    }
                }
                return false
            }
            _ = search(0)
        }
        return applyCase(of: word, to: found ?? preferred)
    }

    /// Readings of the Latin letters at `position`, preferred first: (letters used, Cyrillic).
    /// Digraphs come first: "sh" is "ш" before "сх".
    private static func readings(_ word: [Character], at position: Int) -> [(Int, String)] {
        let rest = word[position...]
        var options: [(Int, String)] = []
        for (latin, cyrillic) in digraphs where rest.starts(with: latin) {
            options.append((latin.count, cyrillic))
        }
        let letter = word[position]
        if letter == "y" {
            if position > 0 && latinConsonants.contains(word[position - 1]) {
                // "ty" is "ты", "novye" is "новые"; "myaso" is still "мясо".
                return options.filter { $0.1 != "е" } + [(1, "ы"), (1, "й")] + options.filter { $0.1 == "е" }
            }
            // "moy" is "мой", "yest" is "есть".
            return options + [(1, "й"), (1, "ы")]
        }
        return options + (letters[letter] ?? [String(letter)]).map { (1, $0) }
    }

    /// The case of the Latin word on its Cyrillic reading: "Privet" → "Привет", "SSSR" → "СССР".
    private static func applyCase(of word: [Unicode.Scalar], to cyrillic: String) -> String {
        let cased = word.filter { $0.properties.isUppercase || $0.properties.isLowercase }
        guard let first = cased.first, first.properties.isUppercase else { return cyrillic }
        if cased.count > 1 && cased.allSatisfy({ $0.properties.isUppercase }) { return cyrillic.uppercased() }
        return cyrillic.prefix(1).uppercased() + cyrillic.dropFirst()
    }

    private static let russianAlphabet = Array("абвгдеёжзийклмнопрстуфхцчшщъыьэюя".unicodeScalars)
    private static let latinSpellings = [
        "a", "b", "v", "g", "d", "e", "yo", "zh", "z", "i", "y", "k", "l", "m", "n", "o", "p",
        "r", "s", "t", "u", "f", "kh", "ts", "ch", "sh", "shch", "", "y", "", "e", "yu", "ya",
    ]

    /// Common Latin spellings for Russian letters; soft and hard signs are dropped.
    public static func transliterate(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var result = ""
        for index in scalars.indices {
            let scalar = scalars[index]
            guard let letter = russianAlphabet.firstIndex(of: lowercaseRussian(scalar)) else {
                result.unicodeScalars.append(scalar)
                continue
            }
            let spelling = latinSpellings[letter]
            if spelling.isEmpty || !isUpperRussian(scalar) {
                result += spelling
                continue
            }
            let uppercaseRun = (index > 0 && isUpperRussian(scalars[index - 1])) ||
                (index + 1 < scalars.count && isUpperRussian(scalars[index + 1]))
            result += uppercaseRun ? spelling.uppercased() : spelling.prefix(1).uppercased() + spelling.dropFirst()
        }
        return result
    }

    private static func isUpperRussian(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 0x410 && scalar.value <= 0x42F) || scalar.value == 0x401
    }

    private static func lowercaseRussian(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        if scalar.value >= 0x410 && scalar.value <= 0x42F { return Unicode.Scalar(scalar.value + 0x20)! }
        if scalar.value == 0x401 { return "ё" }
        return scalar
    }
}
