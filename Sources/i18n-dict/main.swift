// Builds Resources/dict/en.i18nd and ru.i18nd: lexicon hashes and character trigram counts.
//
//   swift run -c release i18n-dict [--max-rank N] [--rank2 N] [--rank3 N] [--always K] [--protect N] [--out DIR]
//                                  [--ru-list FILE] [--ru-max-rank N] [--tail-rank N] [--tail-min-length N]
//
// Sources, in this order:
//   data/raw/frequencywords/en_50k.txt, ru_full.txt  "word count" lines by rank
//                                            (hermitdave/FrequencyWords, OpenSubtitles 2018, CC BY-SA 4.0)
//   BuiltinWords (curated core) and data/extra/{en,ru}.txt   always included
//   data/extra/{en,ru}-exclude.txt                           always removed
//
// Filters for the frequency words:
//   - letters of the language only (English: inner apostrophes); single letters only from the core;
//   - two- and three-letter words only down to --rank2 / --rank3: the long tail of short tokens
//     is abbreviations and fragments ("lf", "ns", "nt") that collide with common words of the
//     other language typed on the wrong layout;
//   - a word is dropped when the same keys on the other layout spell a much more frequent word
//     there: "lf" (да), "vs" (мы), "ns" (ты), "фе" (at). A false correction of a correctly typed
//     word costs more than a missed one, so common words stay ("рук" for "her", "руку" for "here"):
//     dropped if the other word is --always times more frequent, or, for words below rank
//     --protect, 10/20/40 times (--ratio2/--ratio3/--ratio4) for 2, 3 and 4+ letters;
//   - Russian goes down to --ru-max-rank (200 000): past 50 000 the list holds the case forms the
//     shorter one lacks ("хоккею", "площадью"); past --tail-rank (100 000) only words of
//     --tail-min-length (5) letters or more, the shorter ones there are fragments and typos
//     ("луче", "сике") that collide with commands typed in English;
//   - the character model learns from the words down to --max-rank (50 000) only.
import Foundation
import I18NCore

var maxRank = 50_000
var rank2 = 1_500
var rank3 = 12_000
var always = 100.0
var protect = 5_000
var ratios = [2: 10.0, 3: 20.0, 4: 40.0]
var outDirectory = "Resources/dict"
var rawDirectory = "data/raw/frequencywords"
var extraDirectory = "data/extra"
var russianList = "ru_full.txt"
var russianMaxRank: Int? = 200_000
var tailMinimumLength = 5
var tailRank = 100_000
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    let value = arguments.next() ?? ""
    switch argument {
    case "--max-rank": maxRank = Int(value) ?? maxRank
    case "--rank2": rank2 = Int(value) ?? rank2
    case "--rank3": rank3 = Int(value) ?? rank3
    case "--always": always = Double(value) ?? always
    case "--protect": protect = Int(value) ?? protect
    case "--ratio2": ratios[2] = Double(value) ?? ratios[2]
    case "--ratio3": ratios[3] = Double(value) ?? ratios[3]
    case "--ratio4": ratios[4] = Double(value) ?? ratios[4]
    case "--out": outDirectory = value
    case "--raw": rawDirectory = value
    case "--extra": extraDirectory = value
    case "--ru-list": russianList = value
    case "--ru-max-rank": russianMaxRank = Int(value)
    case "--tail-min-length": tailMinimumLength = Int(value) ?? tailMinimumLength
    case "--tail-rank": tailRank = Int(value) ?? tailRank
    default:
        FileHandle.standardError.write(Data("unknown option \(argument)\n".utf8))
        exit(2)
    }
}

struct Entry {
    let word: String
    let rank: Int
    let frequency: Double // share of all tokens in the list
}

/// Words of a list file; "#" starts a comment that runs to the end of the line.
func words(_ path: String) -> [String] {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").flatMap { line in
        (line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            .split(whereSeparator: { $0 == " " || $0 == "\t" }).map { $0.lowercased() }
    }
}

@MainActor func frequencyList(_ language: Language) -> [Entry] {
    let path = "\(rawDirectory)/\(language == .english ? "en_50k.txt" : russianList)"
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
        FileHandle.standardError.write(Data("missing \(path)\n".utf8))
        exit(1)
    }
    var pairs: [(String, Double)] = []
    for line in text.split(separator: "\n") {
        let parts = line.split(separator: " ")
        guard parts.count == 2, let count = Double(parts[1]) else { continue }
        pairs.append((parts[0].lowercased(), count))
    }
    let total = pairs.reduce(0) { $0 + $1.1 }
    return pairs.enumerated().map { Entry(word: $1.0, rank: $0 + 1, frequency: $1.1 / total) }
}

func isWord(_ word: String, _ language: Language) -> Bool {
    let scalars = Array(word.unicodeScalars)
    for (index, scalar) in scalars.enumerated() where !language.isLetter(scalar) {
        guard language == .english, scalar == "'", index > 0, index < scalars.count - 1 else { return false }
    }
    return !scalars.isEmpty
}

let layouts: [Language: KeyLayout] = [.english: .fixtureUS, .russian: .fixtureRussianPC]

/// The same keys on the other language's layout, if that spells letters only.
@MainActor func counterpart(_ word: String, from language: Language) -> String? {
    guard let strokes = layouts[language]!.strokes(for: word),
          let scalars = layouts[language.opposite]!.scalars(strokes) else { return nil }
    var view = String.UnicodeScalarView()
    view.append(contentsOf: scalars)
    let text = String(view)
    return isWord(text, language.opposite) ? text : nil
}

let lists: [Language: [Entry]] = [.english: frequencyList(.english), .russian: frequencyList(.russian)]
var frequencyOf: [Language: [String: Double]] = [:]
for (language, list) in lists {
    var table: [String: Double] = [:]
    for entry in list where table[entry.word] == nil { table[entry.word] = entry.frequency }
    frequencyOf[language] = table
}

try FileManager.default.createDirectory(atPath: outDirectory, withIntermediateDirectories: true)
for language in [Language.english, .russian] {
    let code = language == .english ? "en" : "ru"
    let core = Set((language == .english ? BuiltinWords.english : BuiltinWords.russian)
        .split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))
    let extra = Set(words("\(extraDirectory)/\(code).txt"))
    let excluded = Set(words("\(extraDirectory)/\(code)-exclude.txt"))
    let other = frequencyOf[language.opposite]!

    var lexicon = core.union(extra)
    // The character model learns from the words down to --max-rank only: the thresholds of
    // Detector.Tuning are tuned on it, and a longer list would make odd strings score higher.
    var modelWords = lexicon
    var dropped: [(String, String, Double)] = []
    var shortSkipped = 0
    let rankLimit = language == .russian ? russianMaxRank ?? maxRank : maxRank
    for entry in lists[language]! where entry.rank <= rankLimit {
        let word = entry.word
        let length = word.unicodeScalars.count
        guard length >= 2, isWord(word, language) else { continue }
        if (length == 2 && entry.rank > rank2) || (length == 3 && entry.rank > rank3)
            || (entry.rank > tailRank && length < tailMinimumLength) {
            shortSkipped += 1
            continue
        }
        if let twin = counterpart(word, from: language), let twinFrequency = other[twin],
           !core.contains(word), !extra.contains(word) {
            let ratio = twinFrequency / entry.frequency
            if ratio >= always || (entry.rank > protect && ratio >= ratios[min(length, 4)]!) {
                dropped.append((word, twin, ratio))
                continue
            }
        }
        lexicon.insert(word)
        if entry.rank <= maxRank { modelWords.insert(word) }
    }
    // People type "е" for "ё" more often than not.
    if language == .russian {
        for word in lexicon where word.contains("ё") { lexicon.insert(word.replacingOccurrences(of: "ё", with: "е")) }
        for word in modelWords where word.contains("ё") { modelWords.insert(word.replacingOccurrences(of: "ё", with: "е")) }
    }
    lexicon.subtract(excluded)
    modelWords.subtract(excluded)

    let model = LanguageModel(language: language, wordList: lexicon, modelWords: modelWords)
    let data = DictionaryFile.encode(model)
    let path = "\(outDirectory)/\(code).i18nd"
    try data.write(to: URL(fileURLWithPath: path))
    print("\(path): \(lexicon.count) слов, \(data.count / 1024) КБ; коротких отброшено \(shortSkipped), " +
          "совпадений с другим языком \(dropped.count)")
    print("  отброшены из-за совпадения (во сколько раз чаще): " +
          dropped.sorted { $0.2 < $1.2 }.prefix(50).map { "\($0.0)(\($0.1) \(Int($0.2)))" }.joined(separator: " "))
}
