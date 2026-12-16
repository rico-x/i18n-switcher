import Foundation
import I18NCore
import Testing
@testable import i18n_eval

/// The versioned line set, data/lines.json: every case in every mode it names, through the same
/// engine and simulated field as i18n-eval. Needs only the repository: the dictionaries in
/// Resources/dict and the set itself.
struct LineSetTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    static let loaded = Result { try LineSet.load(root.appendingPathComponent("data/lines.json").path) }
    static let detector = Result { try Detector.load(directory: root.appendingPathComponent("Resources/dict")) }
    static var cases: [LineCase] { (try? loaded.get())?.cases ?? [] }

    @Test func setIsWellFormed() throws {
        let set = try Self.loaded.get()
        #expect(set.version >= 1)
        #expect(set.cases.count >= 50)
        var ids = Set<String>()
        for lineCase in set.cases {
            #expect(ids.insert(lineCase.id).inserted, "id \(lineCase.id) twice")
            #expect(LineSet.classes.contains(lineCase.kind), "\(lineCase.id): unknown class \(lineCase.kind)")
            #expect(LineCase.layoutIndex(lineCase.start) != nil, "\(lineCase.id): start \(lineCase.start)")
            #expect(LineCase.layoutIndex(lineCase.layout) != nil, "\(lineCase.id): layout \(lineCase.layout)")
            #expect(lineCase.layoutMid.map { LineCase.layoutIndex($0) != nil } ?? true, "\(lineCase.id): layoutMid")
            #expect(lineCase.line.missing.isEmpty, "\(lineCase.id): no key for \(lineCase.line.missing)")
            #expect(!lineCase.checkedModes.isEmpty, "\(lineCase.id): no modes")
            for mode in lineCase.known ?? [] {
                #expect(lineCase.checkedModes.contains(mode), "\(lineCase.id): known in \(mode.rawValue), which is not checked")
            }
        }
        // The mandatory examples: plain text, technical tokens, commands and mixed lines.
        for kind in ["plain", "technical", "sre", "mixed"] {
            #expect(set.cases.contains { $0.kind == kind }, "no \(kind) cases")
        }
    }

    @Test(arguments: cases)
    func line(_ lineCase: LineCase) throws {
        let detector = try Self.detector.get()
        for mode in lineCase.checkedModes {
            let result = check(lineCase, mode: mode, detector: detector)
            if lineCase.isKnown(mode) {
                withKnownIssue(Comment(rawValue: lineCase.note ?? lineCase.id)) {
                    #expect(result.passed, "\(result.summary)")
                }
            } else {
                #expect(result.passed, "\(result.summary)\n\(result.log.joined(separator: "\n"))")
            }
        }
    }

    /// Manual mode never replaces anything, whatever the line.
    @Test(arguments: cases)
    func manualModeKeepsTheLineAsTyped(_ lineCase: LineCase) throws {
        let line = lineCase.line
        let outcome = typeLine(line, start: lineCase.startIndex, detector: try Self.detector.get(), mode: .manual)
        #expect(outcome.text == line.typedAsIs(start: lineCase.startIndex).text)
        #expect(outcome.log.isEmpty)
    }

    @Test func notationPicksTheKeyByScript() {
        // Latin letters are US keys, Cyrillic ones Russian keys, other characters follow the letter before.
        let line = KeyLine("ghbdtn, привет, ⇄x", start: 0)
        #expect(line.missing.isEmpty)
        #expect(line.typedAsIs(start: 0).text == "ghbdtn, ghbdtn? ч")
        #expect(line.typedAsIs(start: 0).layout == 1)
        #expect(line.typedAsIs(start: 1).text == "приветб привет, x")
        #expect(KeyLine("@#", start: 1).typedAsIs(start: 1).text == "\"№")
        #expect(KeyLine("\u{1F600}", start: 0).missing.count == 1)
    }

    @Test func errorsAreClassifiedWordByWord() throws {
        let detector = try Self.detector.get()
        func errors(_ keys: String, expect: String, layout: String) -> Set<LineError> {
            let lineCase = LineCase(id: "t", kind: "plain", start: "en", keys: keys, expect: expect, layout: layout)
            return check(lineCase, mode: .boundary, detector: detector).errors
        }
        #expect(errors("ghbdtn ", expect: "привет ", layout: "ru").isEmpty)
        #expect(errors("ghbdtn ", expect: "ghbdtn ", layout: "en") == [.falseCorrection, .layout])
        #expect(errors("hello ", expect: "руддщ ", layout: "en") == [.missed])
        #expect(errors("ghbdtn ", expect: "пока ", layout: "ru") == [.wrong])
    }
}
