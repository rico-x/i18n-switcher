import Foundation
import I18NCore

/// Whole lines typed key by key, with the text and layout each mode must end with: the versioned
/// set in data/lines.json. Unlike the corpus samples nothing is normalized: punctuation, digits,
/// symbols, spaces and Enter are typed as written. Bump `version` whenever a case is added,
/// removed or its expectation changes, so reports name the set they were made with.
struct LineSet: Decodable, Sendable {
    var version: Int
    var cases: [LineCase]

    static func load(_ path: String) throws -> LineSet {
        try JSONDecoder().decode(LineSet.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    }

    /// Classes a case may belong to; a typo in one must not create a new class silently.
    static let classes: Set<String> = ["plain", "punctuation", "abbreviation", "technical", "sre", "mixed"]
}

struct LineCase: Decodable, Sendable, CustomStringConvertible {
    var id: String
    var kind: String
    /// "en" or "ru": the layout the line starts on.
    var start: String
    /// See `KeyLine` for the notation.
    var keys: String
    /// The field at the end, in every automatic mode unless overridden.
    var expect: String
    /// The layout at the end: "en" or "ru".
    var layout: String
    var expectMid: String?
    var layoutMid: String?
    /// Modes to check; all of them by default. Manual mode always expects the line as typed.
    var modes: [EngineMode]?
    /// Modes where the case is a known failure: the test records it as a known issue there and
    /// fails once it passes, so the set is updated with the fix.
    var known: [EngineMode]?
    var note: String?

    enum CodingKeys: String, CodingKey {
        case id, kind = "class", start, keys, expect, layout, expectMid, layoutMid, modes, known, note
    }

    var description: String { id }

    static func layoutIndex(_ name: String) -> Int? {
        switch name {
        case "en": 0
        case "ru": 1
        default: nil
        }
    }

    static func layoutName(_ index: Int) -> String { index == 0 ? "en" : "ru" }

    var startIndex: Int { Self.layoutIndex(start) ?? 0 }
    var line: KeyLine { KeyLine(keys, start: startIndex) }
    var checkedModes: [EngineMode] { modes ?? EngineMode.allCases }
    func isKnown(_ mode: EngineMode) -> Bool { known?.contains(mode) == true }

    func expectation(_ mode: EngineMode) -> (text: String, layout: String) {
        switch mode {
        case .boundary: return (expect, layout)
        case .midWord: return (expectMid ?? expect, layoutMid ?? layout)
        case .manual:
            let typed = line.typedAsIs(start: startIndex)
            return (typed.text, Self.layoutName(typed.layout))
        }
    }
}

/// Error classes of a line, word by word against the text as typed: a word that had to stay and
/// was changed is a false correction, one that had to change and stayed is a miss, any other
/// difference is a wrong correction.
enum LineError: String, CaseIterable, Codable, Sendable {
    case falseCorrection = "false"
    case missed
    case wrong
    case layout
    case noKey
}

struct LineResult: Sendable {
    var lineCase: LineCase
    var mode: EngineMode
    var got: String
    var gotLayout: String
    var expected: String
    var expectedLayout: String
    var errors: Set<LineError>
    var log: [String]

    var passed: Bool { errors.isEmpty }

    var summary: String {
        "\(lineCase.id) [\(mode.rawValue)] \(lineCase.keys.debugDescription): ждали \(expected.debugDescription) (\(expectedLayout)), " +
            "получили \(got.debugDescription) (\(gotLayout)); " + errors.map(\.rawValue).sorted().joined(separator: ", ")
    }
}

func check(_ lineCase: LineCase, mode: EngineMode, detector: Detector) -> LineResult {
    let line = lineCase.line
    let start = lineCase.startIndex
    let outcome = typeLine(line, start: start, detector: detector, mode: mode)
    let (expected, expectedLayout) = lineCase.expectation(mode)
    let typed = line.typedAsIs(start: start).text
    var errors = Set<LineError>()
    if !line.missing.isEmpty { errors.insert(.noKey) }
    if LineCase.layoutName(outcome.layout) != expectedLayout { errors.insert(.layout) }
    if outcome.text != expected {
        func words(_ text: String) -> [Substring] { text.split(omittingEmptySubsequences: false) { $0 == " " || $0 == "\n" } }
        let (t, e, g) = (words(typed), words(expected), words(outcome.text))
        if t.count == e.count && e.count == g.count {
            for index in t.indices where g[index] != e[index] {
                errors.insert(e[index] == t[index] ? .falseCorrection : g[index] == t[index] ? .missed : .wrong)
            }
        } else {
            errors.insert(.wrong)
        }
    }
    return LineResult(lineCase: lineCase, mode: mode, got: outcome.text, gotLayout: LineCase.layoutName(outcome.layout),
                      expected: expected, expectedLayout: expectedLayout, errors: errors, log: outcome.log)
}

/// Every case in every mode it names.
func checkAll(_ set: LineSet, detector: Detector) -> [LineResult] {
    set.cases.flatMap { lineCase in lineCase.checkedModes.map { check(lineCase, mode: $0, detector: detector) } }
}
