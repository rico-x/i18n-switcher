import Foundation
import I18NCore
#if canImport(CryptoKit)
import CryptoKit
#endif

/// The machine-readable report of `i18n-eval --json FILE`: what was measured with what, in both
/// modes. Counts are weighted by occurrences in the corpora, as in the text output; `distinct`
/// counts different tokens. Bump `schema` when a field changes meaning or goes away.
struct EvalReport: Encodable {
    var schema = 1
    var generated: String
    var dictionaries: Dictionaries
    var tuning: TuningValues
    var data: DataFiles
    var samples: Samples
    var modes: [String: Mode]
    var lines: Lines?

    struct FileInfo: Encodable {
        var path: String
        var bytes: Int
        var sha256: String
    }

    struct Dictionaries: Encodable {
        var builtin: Bool
        var directory: String?
        /// `DictionaryFile` format version of each file.
        var files: [DictionaryInfo]
        var words: [String: Int]
    }

    struct DictionaryInfo: Encodable {
        var file: FileInfo
        var format: Int?
    }

    struct TuningValues: Encodable {
        var minimumLength: Int
        var targetScore: Double
        var margin: Double
        var shapePenalty: Double
        var letterReadingMargin: Double
        var midWordMinimumLength: Int
        var midWordTargetScore: Double
        var midWordMargin: Double
        var convertsLeadingLetter: Bool
    }

    struct DataFiles: Encodable {
        var corpus: [FileInfo]
        /// `--only` filters on corpus paths.
        var corpusFilter: [String]
        var tech: FileInfo?
        var lines: FileInfo?
    }

    struct SampleCounts: Encodable {
        var tokens: Int
        var accepted: Int
        var distinct: Int
        var dropped: [String: Int]
        var droppedDistinct: [String: Int]
    }

    struct Samples: Encodable {
        var corpus: SampleCounts
        var tech: SampleCounts?
        var phrases: Int
    }

    /// One class of results: the total and the most frequent examples.
    struct Errors: Encodable {
        var count: Int
        var examples: [Example]
    }

    struct Example: Encodable {
        var word: String
        var got: String?
        var count: Int
    }

    struct Counts: Encodable {
        var words: Int
        var kept: Int
        var falseCorrections: Int
        var hits: Int
        var misses: Int
        var wrong: Int
        var earlyHits: Int
        var earlyFalse: Int
    }

    struct Language: Encodable {
        var counts: Counts
        var falseCorrections: Errors
        var misses: Errors
        var wrong: Errors
    }

    struct Tech: Encodable {
        var words: Int
        var falseCorrections: Errors
    }

    struct PunctuationKeys: Encodable {
        var words: Int
        var kept: Int
        var readAsLetter: Errors
    }

    struct Phrases: Encodable {
        var total: Int
        var correct: Int
        var words: Int
        var wordsCorrect: Int
        var firstWrongOnly: Int
        var mistakes: [Example]
    }

    struct Mode: Encodable {
        var languages: [String: Language]
        /// Word length 1–6, and "7" for 7 or more.
        var byLength: [String: Counts]
        var tech: Tech?
        var punctuationKeys: PunctuationKeys
        var phrases: Phrases
        var microsecondsPerWord: Double
    }

    struct LineFailure: Encodable {
        var id: String
        var kind: String
        var mode: String
        var keys: String
        var expected: String
        var expectedLayout: String
        var got: String
        var gotLayout: String
        var errors: [String]
        var known: Bool
    }

    struct LineMode: Encodable {
        var checked: Int
        var passed: Int
        var knownFailures: Int
    }

    struct Lines: Encodable {
        var version: Int
        var cases: Int
        var modes: [String: LineMode]
        /// Failures by error class, known ones included.
        var errors: [String: Int]
        var failures: [LineFailure]
    }
}

func fileInfo(_ path: String) -> EvalReport.FileInfo? {
    guard let data = FileManager.default.contents(atPath: path) else { return nil }
    return EvalReport.FileInfo(path: path, bytes: data.count, sha256: sha256(data))
}

func sha256(_ data: Data) -> String {
    #if canImport(CryptoKit)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    #else
    return ""
    #endif
}

private func counts(_ tally: Tally) -> EvalReport.Counts {
    EvalReport.Counts(words: tally.total, kept: tally.total - tally.falseCorrections, falseCorrections: tally.falseCorrections,
                      hits: tally.hits, misses: tally.misses, wrong: tally.wrong,
                      earlyHits: tally.earlyHits, earlyFalse: tally.earlyFalse)
}

@MainActor private func errors<T>(_ list: [T], total: Int, word: (T) -> String, got: (T) -> String?, count: (T) -> Int) -> EvalReport.Errors {
    let examples = list.sorted { count($0) > count($1) || (count($0) == count($1) && word($0) < word($1)) }.prefix(top)
    return EvalReport.Errors(count: total, examples: examples.map { EvalReport.Example(word: word($0), got: got($0), count: count($0)) })
}

@MainActor private func mode(_ result: ModeResult) -> EvalReport.Mode {
    var languages: [String: EvalReport.Language] = [:]
    for (language, tally) in result.corpus.byLanguage {
        languages[language.shortName.lowercased()] = EvalReport.Language(
            counts: counts(tally),
            falseCorrections: errors(tally.falseList, total: tally.falseCorrections, word: { $0.0 }, got: { $0.1 }, count: { $0.2 }),
            misses: errors(tally.missList, total: tally.misses, word: { $0.0 }, got: { _ in nil }, count: { $0.1 }),
            wrong: errors(tally.wrongList, total: tally.wrong, word: { $0.0 }, got: { $0.1 }, count: { $0.2 }))
    }
    let tech = result.tech.map { tally in
        EvalReport.Tech(words: tally.total,
                        falseCorrections: errors(tally.falseList, total: tally.falseCorrections, word: { $0.0 }, got: { $0.1 }, count: { $0.2 }))
    }
    let punctuation = result.punctuation
    let phrases = result.phrases
    let mistakes = phrases.mistakes.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.prefix(top)
    return EvalReport.Mode(
        languages: languages,
        byLength: Dictionary(uniqueKeysWithValues: result.corpus.byLength.map { (String($0.key), counts($0.value)) }),
        tech: tech,
        punctuationKeys: EvalReport.PunctuationKeys(
            words: punctuation.total, kept: punctuation.kept,
            readAsLetter: errors(punctuation.list, total: punctuation.letter, word: { $0.0 }, got: { $0.1 }, count: { $0.2 })),
        phrases: EvalReport.Phrases(total: phrases.total, correct: phrases.correct, words: phrases.words,
                                    wordsCorrect: phrases.wordsCorrect, firstWrongOnly: phrases.firstWrongOnly,
                                    mistakes: mistakes.map { EvalReport.Example(word: $0.key, got: nil, count: $0.value) }),
        microsecondsPerWord: result.corpus.seconds * 1e6 / Double(max(result.corpus.decisions, 1)))
}

private func sampleCounts(_ set: SampleSet) -> EvalReport.SampleCounts {
    EvalReport.SampleCounts(
        tokens: set.tokens, accepted: set.accepted, distinct: set.samples.count,
        dropped: Dictionary(uniqueKeysWithValues: DropReason.allCases.map { ($0.rawValue, set.dropped[$0] ?? 0) }),
        droppedDistinct: Dictionary(uniqueKeysWithValues: DropReason.allCases.map { ($0.rawValue, set.droppedDistinct[$0]?.count ?? 0) }))
}

private func lines(_ results: [LineResult]?, path: String) -> EvalReport.Lines? {
    guard let results, !results.isEmpty, let set = try? LineSet.load(path) else { return nil }
    var modes: [String: EvalReport.LineMode] = [:]
    for engineMode in EngineMode.allCases {
        let ofMode = results.filter { $0.mode == engineMode }
        modes[engineMode.rawValue] = EvalReport.LineMode(
            checked: ofMode.count, passed: ofMode.filter(\.passed).count,
            knownFailures: ofMode.filter { !$0.passed && $0.lineCase.isKnown(engineMode) }.count)
    }
    var errors: [String: Int] = [:]
    for result in results {
        for error in result.errors { errors[error.rawValue, default: 0] += 1 }
    }
    let failures = results.filter { !$0.passed }.map { result in
        EvalReport.LineFailure(id: result.lineCase.id, kind: result.lineCase.kind, mode: result.mode.rawValue,
                               keys: result.lineCase.keys, expected: result.expected, expectedLayout: result.expectedLayout,
                               got: result.got, gotLayout: result.gotLayout, errors: result.errors.map(\.rawValue).sorted(),
                               known: result.lineCase.isKnown(result.mode))
    }
    return EvalReport.Lines(version: set.version, cases: set.cases.count, modes: modes, errors: errors, failures: failures)
}

@MainActor func writeReport(to path: String, modes: [String: ModeResult], lines lineResults: [LineResult]?) throws {
    let dictionaryFiles = useBuiltin ? [] : ["en.i18nd", "ru.i18nd"].compactMap { name -> EvalReport.DictionaryInfo? in
        let path = dictionaryDirectory + "/" + name
        guard let info = fileInfo(path), let data = FileManager.default.contents(atPath: path) else { return nil }
        let format = data.count >= 8 ? Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }) : nil
        return EvalReport.DictionaryInfo(file: info, format: format)
    }
    let tuning = detector.tuning, mid = detector.midWord
    let report = EvalReport(
        generated: ISO8601DateFormatter().string(from: Date()),
        dictionaries: EvalReport.Dictionaries(
            builtin: useBuiltin, directory: useBuiltin ? nil : dictionaryDirectory, files: dictionaryFiles,
            words: ["en": detector.model(.english).lexicon.count, "ru": detector.model(.russian).lexicon.count]),
        tuning: EvalReport.TuningValues(
            minimumLength: tuning.minimumLength, targetScore: tuning.targetScore, margin: tuning.margin,
            shapePenalty: tuning.shapePenalty, letterReadingMargin: tuning.letterReadingMargin,
            midWordMinimumLength: mid.minimumLength, midWordTargetScore: mid.targetScore, midWordMargin: mid.margin,
            convertsLeadingLetter: leadingLetter),
        data: EvalReport.DataFiles(
            corpus: corpusFiles.compactMap { fileInfo(corpusDirectory + "/" + $0) },
            corpusFilter: onlyFiles, tech: fileInfo(techFile), lines: fileInfo(linesFile)),
        samples: EvalReport.Samples(corpus: sampleCounts(corpusSet), tech: techSamples.isEmpty ? nil : sampleCounts(techSet),
                                    phrases: phrases.count),
        modes: modes.mapValues(mode),
        lines: lines(lineResults, path: linesFile))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(report).write(to: URL(fileURLWithPath: path))
}
