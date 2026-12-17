// Accuracy of automatic correction on real text, through the same TypingEngine the app runs.
//
// Every word of the corpora is typed twice on the US and Russian (PC) layouts, followed by Space:
//   in its own layout   -> must stay as is (otherwise a false correction);
//   in the other layout -> must come back as the original word (recall).
// Counts are weighted by how often a word occurs in the corpora.
//
//   swift run -c release i18n-eval                     # dictionaries from Resources/dict
//   swift run -c release i18n-eval --builtin           # the small built-in word lists
//   swift run -c release i18n-eval --sweep             # also try other Detector.Tuning values
//   options: --dict DIR, --corpus DIR (Leipzig *-sentences.txt, searched recursively),
//            --tech FILE (identifiers and commands, see scripts/make-tech-corpus.sh), --top N,
//            --lookup WORD (is it in either lexicon; repeatable), --translit TEXT (selection
//            transliteration with the Russian lexicon; repeatable), --no-leading (phrases without
//            converting a one-letter word together with the next one), --mid-word (correct in the
//            middle of a word, Detector.switchesEarly), --sweep-mid (try MidWordTuning values),
//            --keys TEXT (type TEXT's keys on the US layout, as a person would, and print what the
//            field ends up with and every replacement; repeatable), --start ru (--keys starts on
//            the Russian layout), --lines FILE (check only the line set, data/lines.json by default),
//            --letter-margin X (Detector.Tuning.letterReadingMargin), --only TEXT (corpus files whose
//            path contains TEXT; repeatable: "--only news" is a development set, "--only web" a
//            held-out one), --json FILE (also write a machine-readable report of both modes, see
//            Report.swift)
import Foundation
import I18NCore

// MARK: Arguments

var dictionaryDirectory = "Resources/dict"
var corpusDirectory = "data/raw/leipzig"
var techFile = "data/corpus/tech.txt"
var useBuiltin = false
var sweep = false
var top = 20
var lookups: [String] = []
var translits: [String] = []
var leadingLetter = true
var midWord = false
var keyTexts: [String] = []
var sweepMid = false
var linesFile = "data/lines.json"
var linesOnly = false
var keyStart = 0
var letterMargin: Double?
var letterUnknown = false
var yuForms = true
var onlyFiles: [String] = []
var jsonFile: String?
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    switch argument {
    case "--builtin": useBuiltin = true
    case "--sweep": sweep = true
    case "--dict": dictionaryDirectory = arguments.next() ?? dictionaryDirectory
    case "--corpus": corpusDirectory = arguments.next() ?? corpusDirectory
    case "--tech": techFile = arguments.next() ?? techFile
    case "--top": top = Int(arguments.next() ?? "") ?? top
    case "--lookup": lookups.append(arguments.next() ?? "")
    case "--translit": translits.append(arguments.next() ?? "")
    case "--keys": keyTexts.append(arguments.next() ?? "")
    case "--no-leading": leadingLetter = false
    case "--mid-word": midWord = true
    case "--sweep-mid": sweepMid = true
    case "--lines":
        linesOnly = true
        linesFile = arguments.next() ?? linesFile
    case "--start": keyStart = arguments.next() == "ru" ? 1 : 0
    case "--letter-margin": letterMargin = Double(arguments.next() ?? "")
    case "--letter-unknown": letterUnknown = true
    case "--no-yu-forms": yuForms = false
    case "--only": onlyFiles.append(arguments.next() ?? "")
    case "--json": jsonFile = arguments.next()
    default:
        FileHandle.standardError.write(Data("unknown option \(argument)\n".utf8))
        exit(2)
    }
}

var detector: Detector
if useBuiltin {
    detector = .builtin
} else {
    do {
        detector = try Detector.load(directory: URL(fileURLWithPath: dictionaryDirectory))
    } catch {
        FileHandle.standardError.write(Data("cannot load \(dictionaryDirectory): \(error); build it with i18n-dict or pass --builtin\n".utf8))
        exit(1)
    }
}

if let letterMargin { detector.tuning.letterReadingMargin = letterMargin }
if letterUnknown { detector.tuning.letterReadingNeedsLexicon = false }
if !yuForms { detector.tuning.derivesFormsInYu = false }

if !translits.isEmpty {
    for text in translits {
        print("\(text) → \(Transforms.transliterateSelection(text, russian: detector.model(.russian)))")
    }
    exit(0)
}

if !lookups.isEmpty {
    for word in lookups {
        let lower = word.lowercased()
        print("\(word): EN \(detector.model(.english).lexicon.contains(lower)), RU \(detector.model(.russian).lexicon.contains(lower))"
              + String(format: ", модель EN %.2f, RU %.2f", detector.characterScore(lower, language: .english),
                       detector.characterScore(lower, language: .russian)))
    }
    exit(0)
}

// MARK: Corpus

let layouts = [KeyLayout.fixtureUS, KeyLayout.fixtureRussianPC]

if !keyTexts.isEmpty {
    for text in keyTexts {
        for mid in [false, true] {
            let (field, log) = simulateKeys(text, detector: detector, midWord: mid, leadingLetter: leadingLetter,
                                            start: keyStart)
            print("\(mid ? "посреди слова" : "на пробеле   "): \(field)")
            for line in log { print("    \(line)") }
        }
    }
    exit(0)
}

/// The line set: a line per failure, then a total per mode.
@MainActor func reportLines(_ path: String) -> [LineResult]? {
    guard FileManager.default.fileExists(atPath: path) else { return nil }
    let set: LineSet
    do {
        set = try LineSet.load(path)
    } catch {
        print("Набор строк \(path): не читается: \(error)")
        return []
    }
    let results = checkAll(set, detector: detector)
    for result in results where !result.passed {
        print("  \(result.lineCase.isKnown(result.mode) ? "известно: " : "")\(result.summary)")
    }
    let modes = EngineMode.allCases.map { mode in
        let ofMode = results.filter { $0.mode == mode }
        return "\(mode.rawValue) \(ofMode.filter(\.passed).count)/\(ofMode.count)"
    }
    print("Набор строк v\(set.version) (\(set.cases.count) строк): прошло " + modes.joined(separator: ", "))
    return results
}

if linesOnly {
    let results = reportLines(linesFile) ?? []
    exit(results.isEmpty || results.contains { $0.passed == $0.lineCase.isKnown($0.mode) } ? 1 : 0)
}

struct Sample {
    let token: String
    let language: Language
    let strokes: [KeyStroke]
    var count: Int
    var length: Int
}

/// Why a token of the corpus is not a sample.
enum DropReason: String, CaseIterable, Codable {
    /// Not a word of one language with trailing ".,!?;:" only (see `normalize`).
    case shape
    /// A character without a key on its layout, or a key without a character on the other one.
    case keys
}

/// A word typed before Space: letters of one language (English: inner apostrophes) and trailing
/// ".,!?;:". Words with quotes, brackets, digits or hyphens are left out: the engine never
/// corrects them, on either layout.
func normalize(_ raw: Substring) -> (String, Language)? {
    let scalars = Array(raw.unicodeScalars)
    func isLetter(_ s: Unicode.Scalar) -> Bool { Language.english.isLetter(s) || Language.russian.isLetter(s) }
    guard let first = scalars.firstIndex(where: isLetter), first == 0,
          let last = scalars.lastIndex(where: isLetter) else { return nil }
    let stem = scalars[first...last]
    let tail = scalars[(last + 1)...]
    let language: Language = Language.english.isLetter(stem[first]) ? .english : .russian
    for (index, scalar) in zip(stem.indices, stem) where !language.isLetter(scalar) {
        guard language == .english, scalar == "'", index > first, index < last else { return nil }
    }
    var view = String.UnicodeScalarView()
    view.append(contentsOf: stem)
    let sentence = Set(".,!?;:".unicodeScalars)
    guard tail.allSatisfy(sentence.contains) else { return nil }
    view.append(contentsOf: tail)
    return (String(view), language)
}

/// Samples of a set of lines, with how many tokens were taken and left out.
struct SampleSet {
    var samples: [String: Sample] = [:]
    var tokens = 0
    var dropped: [DropReason: Int] = [:]
    var droppedDistinct: [DropReason: Set<Substring>] = [:]

    var accepted: Int { samples.values.reduce(0) { $0 + $1.count } }

    mutating func collect(_ lines: [Substring]) {
        for line in lines {
            for raw in line.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                tokens += 1
                guard let (token, language) = normalize(raw) else { drop(raw, .shape); continue }
                if samples[token] != nil { samples[token]!.count += 1; continue }
                guard let strokes = layouts[Int(language.rawValue)].strokes(for: token),
                      layouts[Int(language.opposite.rawValue)].scalars(strokes) != nil else { drop(raw, .keys); continue }
                samples[token] = Sample(token: token, language: language, strokes: strokes, count: 1,
                                        length: token.unicodeScalars.count)
            }
        }
    }

    private mutating func drop(_ raw: Substring, _ reason: DropReason) {
        dropped[reason, default: 0] += 1
        droppedDistinct[reason, default: []].insert(raw)
    }
}

func readLines(_ path: String) -> [Substring] {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
    return text.split(separator: "\n")
}

var corpusSet = SampleSet()
var corpusFiles: [String] = []
/// Sentences whose every word is a sample word of one language, for typing whole phrases.
var phrases: [[String]] = []
if let walker = FileManager.default.enumerator(atPath: corpusDirectory) {
    for case let path as String in walker where path.hasSuffix("-sentences.txt")
        && (onlyFiles.isEmpty || onlyFiles.contains(where: path.contains)) {
        corpusFiles.append(path)
        // "id<TAB>sentence"
        let sentences = readLines(corpusDirectory + "/" + path).map { line in
            line.firstIndex(of: "\t").map { line[line.index(after: $0)...] } ?? line
        }
        corpusSet.collect(sentences)
        for sentence in sentences {
            let parts = sentence.split(separator: " ")
            guard parts.count >= 2, parts.count <= 30 else { continue }
            let words = parts.compactMap(normalize)
            guard words.count == parts.count, Set(words.map { $0.1 }).count == 1 else { continue }
            phrases.append(words.map { $0.0 })
        }
    }
}
corpusFiles.sort()
let corpusSamples = corpusSet.samples
var techSet = SampleSet()
techSet.collect(readLines(techFile))
let techSamples = techSet.samples
if corpusSamples.isEmpty {
    FileHandle.standardError.write(Data("no *-sentences.txt under \(corpusDirectory)\n".utf8))
    exit(1)
}

// MARK: Evaluation

/// Types the keys and Space into a simulated text field, as the app does: replacements edit the
/// text and switch the layout. Returns the word if the engine changed it, with whether that
/// happened before Space.
func type(_ engine: inout TypingEngine, _ strokes: [KeyStroke], layout start: Int,
          clock: inout UInt64) -> (text: String, early: Bool)? {
    engine.resetContext()
    var layout = start
    var text: [Unicode.Scalar] = []
    var changed = false, early = false
    func edit(_ replacement: Replacement) -> Bool {
        text.removeLast(min(replacement.remove, text.count))
        text.append(contentsOf: replacement.text.unicodeScalars)
        if let target = replacement.switchTo { layout = target }
        changed = true
        return true
    }
    for stroke in strokes {
        clock &+= 30_000_000
        let swallowed = engine.keyDown(KeyEventInfo(keyCode: stroke.keyCode, shift: stroke.shift,
                                                    capsLock: stroke.state & KeyStroke.capsBit != 0, timestamp: clock),
                                       layout: layout) { replacement in
            early = true
            return edit(replacement)
        }
        if !swallowed { text.append(layouts[layout].scalar(stroke) ?? "?") }
    }
    clock &+= 30_000_000
    _ = engine.keyDown(KeyEventInfo(keyCode: MacKey.space, timestamp: clock), layout: layout, apply: edit)
    return changed ? (String(scalars: text), early) : nil
}

struct Tally {
    var total = 0, falseCorrections = 0
    var wrongTotal = 0, hits = 0, misses = 0, wrong = 0
    /// Of the above, decided in the middle of the word.
    var earlyFalse = 0, earlyHits = 0
    var falseList: [(String, String, Int)] = []
    var missList: [(String, Int)] = []
    var wrongList: [(String, String, Int)] = []

    static func + (a: Tally, b: Tally) -> Tally {
        var sum = a
        sum.total += b.total; sum.falseCorrections += b.falseCorrections
        sum.wrongTotal += b.wrongTotal; sum.hits += b.hits; sum.misses += b.misses; sum.wrong += b.wrong
        sum.earlyFalse += b.earlyFalse; sum.earlyHits += b.earlyHits
        return sum
    }
}

func lengthBucket(_ length: Int) -> Int { min(max(length, 1), 7) }

struct CorpusReport {
    var byLanguage: [Language: Tally] = [:]
    var byLength: [Int: Tally] = [:]
    var decisions = 0
    var seconds = 0.0
}

@MainActor func evaluate(_ samples: [Sample], detector: Detector, keepLists: Bool, midWord: Bool) -> CorpusReport {
    var engine = TypingEngine(detector: detector)
    engine.correctsMidWord = midWord
    engine.setLayouts(layouts)
    var clock: UInt64 = 1_000_000_000
    var report = CorpusReport()
    let start = DispatchTime.now().uptimeNanoseconds
    for sample in samples {
        let own = Int(sample.language.rawValue)
        let other = Int(sample.language.opposite.rawValue)
        let falseResult = type(&engine, sample.strokes, layout: own, clock: &clock)
        let wrongResult = type(&engine, sample.strokes, layout: other, clock: &clock)
        report.decisions += 2
        for key in [0, 1] {
            var tally = key == 0 ? report.byLanguage[sample.language, default: Tally()]
                                 : report.byLength[lengthBucket(sample.length), default: Tally()]
            tally.total += sample.count
            tally.wrongTotal += sample.count
            if let falseResult {
                tally.falseCorrections += sample.count
                if falseResult.early { tally.earlyFalse += sample.count }
                if keepLists && key == 0 {
                    tally.falseList.append((sample.token, falseResult.text + (falseResult.early ? "¹" : ""), sample.count))
                }
            }
            switch wrongResult?.text {
            case sample.token?:
                tally.hits += sample.count
                if wrongResult!.early { tally.earlyHits += sample.count }
            case nil:
                tally.misses += sample.count
                if keepLists && key == 0 { tally.missList.append((sample.token, sample.count)) }
            case let other?:
                tally.wrong += sample.count
                if keepLists && key == 0 { tally.wrongList.append((sample.token, other, sample.count)) }
            }
            if key == 0 { report.byLanguage[sample.language] = tally } else { report.byLength[lengthBucket(sample.length)] = tally }
        }
    }
    report.seconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
    return report
}

func percent(_ part: Int, _ whole: Int) -> String {
    whole == 0 ? "—" : String(format: "%.2f %%", Double(part) * 100 / Double(whole))
}

func summary(_ tally: Tally, midWord: Bool) -> String {
    "не тронуто \(percent(tally.total - tally.falseCorrections, tally.total)) (ложных \(tally.falseCorrections)), " +
        "исправлено в чужой раскладке \(percent(tally.hits, tally.wrongTotal)) " +
        "(пропусков \(tally.misses), неверно \(tally.wrong))" +
        (midWord ? "; посреди слова: исправлено \(percent(tally.earlyHits, tally.wrongTotal)), ложных \(tally.earlyFalse)" : "")
}

@MainActor func printList<T>(_ title: String, _ list: [T], count: (T) -> Int, line: (T) -> String) {
    guard !list.isEmpty else { return }
    print("  \(title):")
    let sorted = list.sorted { count($0) > count($1) }.prefix(top)
    print("    " + sorted.map(line).joined(separator: ", "))
}

extension String {
    init(scalars: [Unicode.Scalar]) {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        self.init(view)
    }
}

// Russian words followed by , . or ; typed on the US layout with those keys where US has them,
// as some people do: the punctuation must stay punctuation ("ghbdtn," is "привет,"), while the
// same keys are б, ю and ж for people who type by the Russian positions.
struct PunctuationKeys {
    var total = 0, kept = 0, letter = 0
    var list: [(String, String, Int)] = []
}

@MainActor func evaluatePunctuationKeys(_ samples: [Sample], detector: Detector, midWord: Bool) -> PunctuationKeys {
    var engine = TypingEngine(detector: detector)
    engine.correctsMidWord = midWord
    engine.setLayouts(layouts)
    var clock: UInt64 = 1_000_000_000
    var result = PunctuationKeys()
    let usKeys: [Unicode.Scalar: KeyStroke] = [",": KeyStroke(keyCode: 43, shift: false), ".": KeyStroke(keyCode: 47, shift: false),
                                                ";": KeyStroke(keyCode: 41, shift: false)]
    for sample in samples where sample.language == .russian {
        guard let mark = sample.token.unicodeScalars.last, let key = usKeys[mark] else { continue }
        let stem = String(sample.token.unicodeScalars.dropLast())
        guard stem.unicodeScalars.allSatisfy({ Language.russian.isLetter($0) }),
              let strokes = layouts[1].strokes(for: stem) else { continue }
        result.total += sample.count
        let typed = type(&engine, strokes + [key], layout: 0, clock: &clock)?.text
        if typed == sample.token {
            result.kept += sample.count
        } else if let typed, typed.unicodeScalars.last.map(Language.russian.isLetter) == true {
            result.letter += sample.count
            result.list.append((sample.token, typed, sample.count))
        }
    }
    return result
}

/// Whole phrases typed from the first word on the wrong layout, as people do: corrections are
/// applied to the text and switch the layout, the rest of the phrase follows on the new one.
struct PhraseReport {
    var total = 0, correct = 0, words = 0, wordsCorrect = 0, firstWrongOnly = 0
    var mistakes: [String: Int] = [:]
}

@MainActor func typePhrase(_ words: [String], detector: Detector, midWord: Bool) -> [String] {
    guard let first = corpusSamples[words[0]] else { return [] }
    var engine = TypingEngine(detector: detector)
    engine.convertsLeadingLetter = leadingLetter
    engine.correctsMidWord = midWord
    engine.setLayouts(layouts)
    var field = SimulatedField(layout: Int(first.language.opposite.rawValue))
    for word in words {
        guard let sample = corpusSamples[word] else { return [] }
        for stroke in sample.strokes {
            field.press(stroke, engine: &engine)
        }
        field.press(KeyStroke(keyCode: MacKey.space, shift: false), engine: &engine)
    }
    return field.text.split(separator: " ").map(String.init)
}

@MainActor func evaluatePhrases(detector: Detector, midWord: Bool) -> PhraseReport {
    var report = PhraseReport()
    for words in phrases {
        let typed = typePhrase(words, detector: detector, midWord: midWord)
        guard typed.count == words.count else { continue }
        let wrong = zip(typed, words).filter { $0 != $1 }
        report.total += 1
        report.words += words.count
        report.wordsCorrect += words.count - wrong.count
        if wrong.isEmpty { report.correct += 1 }
        if wrong.count == 1 && typed[0] != words[0] { report.firstWrongOnly += 1 }
        for (got, want) in wrong.prefix(2) { report.mistakes["\(want)→\(got)", default: 0] += 1 }
    }
    return report
}

/// Everything measured in one mode.
struct ModeResult {
    var corpus: CorpusReport
    var tech: Tally?
    var punctuation: PunctuationKeys
    var phrases: PhraseReport
}

@MainActor func measure(midWord: Bool) -> ModeResult {
    let corpus = evaluate(Array(corpusSamples.values), detector: detector, keepLists: true, midWord: midWord)
    let tech = techSamples.isEmpty ? nil
        : evaluate(Array(techSamples.values), detector: detector, keepLists: true, midWord: midWord).byLanguage[.english]
    return ModeResult(corpus: corpus, tech: tech,
                      punctuation: evaluatePunctuationKeys(Array(corpusSamples.values), detector: detector, midWord: midWord),
                      phrases: evaluatePhrases(detector: detector, midWord: midWord))
}

// MARK: Output

let corpus = Array(corpusSamples.values)
print("Словари: \(useBuiltin ? "встроенные" : dictionaryDirectory) — EN \(detector.model(.english).lexicon.count), RU \(detector.model(.russian).lexicon.count) слов")
print("Корпус: \(corpusFiles.count) файлов, \(corpusSet.accepted) слов, \(corpus.count) разных" +
      "; отброшено \(corpusSet.dropped.values.reduce(0, +)) из \(corpusSet.tokens)")
let result = measure(midWord: midWord)
for language in [Language.english, .russian] {
    guard let tally = result.corpus.byLanguage[language] else { continue }
    print("\(language.shortName): \(tally.total) слов — \(summary(tally, midWord: midWord))")
    printList("ложные исправления", tally.falseList, count: { $0.2 }) { "\($0.0)→\($0.1) ×\($0.2)" }
    printList("пропуски", tally.missList, count: { $0.1 }) { "\($0.0) ×\($0.1)" }
    printList("неверно", tally.wrongList, count: { $0.2 }) { "\($0.0)→\($0.1) ×\($0.2)" }
}
print("По длине слова:")
for length in result.corpus.byLength.keys.sorted() {
    print("  \(length == 7 ? "7+" : String(length)): \(summary(result.corpus.byLength[length]!, midWord: midWord))")
}
let punctuation = result.punctuation
print("RU со знаком с английской клавиши (, . ;): \(punctuation.total) слов — знак сохранён \(percent(punctuation.kept, punctuation.total)), " +
      "прочитан буквой \(punctuation.letter)")
printList("буквой вместо знака", punctuation.list, count: { $0.2 }) { "\($0.0)→\($0.1) ×\($0.2)" }
if let tally = result.tech {
    print("Команды и идентификаторы (\(techFile)): \(tally.total) слов — не тронуто \(percent(tally.total - tally.falseCorrections, tally.total)) (ложных \(tally.falseCorrections))")
    printList("ложные исправления", tally.falseList, count: { $0.2 }) { "\($0.0)→\($0.1) ×\($0.2)" }
}
let phraseReport = result.phrases
print("Фразы целиком, набранные с первого слова в чужой раскладке: \(phrases.count) фраз — без ошибок \(percent(phraseReport.correct, phrases.count)), " +
      "верных слов \(percent(phraseReport.wordsCorrect, phraseReport.words)); ошибка только в первом слове: \(phraseReport.firstWrongOnly)")
printList("частые ошибки", Array(phraseReport.mistakes), count: { $0.value }) { "\($0.key) ×\($0.value)" }
let lineResults = reportLines(linesFile)

print(String(format: "Скорость: %.2f мкс на слово (набор, решение и пробел через TypingEngine)",
             result.corpus.seconds * 1e6 / Double(result.corpus.decisions)))

if let jsonFile {
    let other = measure(midWord: !midWord)
    let modes = midWord ? ["boundary": other, "mid": result] : ["boundary": result, "mid": other]
    do {
        try writeReport(to: jsonFile, modes: modes, lines: lineResults)
        print("Отчёт: \(jsonFile)")
    } catch {
        FileHandle.standardError.write(Data("cannot write \(jsonFile): \(error)\n".utf8))
        exit(1)
    }
}

if sweepMid {
    print("\nПосреди слова (букв, порог, отрыв): ложных всего и посреди слова, на командах, исправлено посреди слова")
    let tech = Array(techSamples.values)
    for minimumLength in [4, 5] {
        for targetScore in [-3.0, -2.6, -2.2] {
            for margin in [1.5, 2.0, 2.5, 3.0] {
                var tuned = detector
                tuned.midWord.minimumLength = minimumLength
                tuned.midWord.targetScore = targetScore
                tuned.midWord.margin = margin
                let result = evaluate(corpus, detector: tuned, keepLists: false, midWord: true)
                let all = result.byLanguage.values.reduce(Tally(), +)
                let techFalse = tech.isEmpty ? 0 : evaluate(tech, detector: tuned, keepLists: false, midWord: true)
                    .byLanguage.values.reduce(0) { $0 + $1.falseCorrections }
                print(String(format: "  %d %.2f %.2f  ложных %d (посреди %d), на командах %d, полнота %@, посреди слова %@",
                             minimumLength, targetScore, margin, all.falseCorrections, all.earlyFalse, techFalse,
                             percent(all.hits, all.wrongTotal), percent(all.earlyHits, all.wrongTotal)))
            }
        }
    }
}

if sweep {
    print("\nПодбор порогов (длина, порог, отрыв): ложные на корпусе и на командах, полнота")
    let tech = Array(techSamples.values)
    for minimumLength in [4, 5, 6] {
        for targetScore in [-3.6, -3.45, -3.3, -3.15, -3.0] {
            for margin in [1.0, 1.25, 1.45, 1.7, 2.0] {
                var tuning = Detector.Tuning()
                tuning.minimumLength = minimumLength
                tuning.targetScore = targetScore
                tuning.margin = margin
                var tuned = detector
                tuned.tuning = tuning
                let result = evaluate(corpus, detector: tuned, keepLists: false, midWord: midWord)
                let all = result.byLanguage.values.reduce(Tally(), +)
                let techFalse = tech.isEmpty ? 0 : evaluate(tech, detector: tuned, keepLists: false, midWord: midWord)
                    .byLanguage.values.reduce(0) { $0 + $1.falseCorrections }
                print(String(format: "  %d %.2f %.2f  ложных %d (%@), на командах %d, полнота %@",
                             minimumLength, targetScore, margin, all.falseCorrections,
                             percent(all.falseCorrections, all.total), techFalse, percent(all.hits, all.wrongTotal)))
            }
        }
    }
}
