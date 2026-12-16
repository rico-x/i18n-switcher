import Foundation
import I18NCore
import Testing
@testable import i18n_eval

struct SimulatedFieldTests {
    let detector: Detector

    init() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        detector = try Detector.load(directory: root.appendingPathComponent("Resources/dict"))
    }

    @Test(arguments: [false, true])
    func spacesAreEmittedExactlyOnce(midWord: Bool) {
        for (input, expected) in [("ghbdtn rfr ltkf ", "привет как дела "),
                                  ("ghbdtn  rfr ", "привет  как "),
                                  ("d Vjcrdt ", "в Москве "),
                                  (" hello  world ", " hello  world "),
                                  ("ghbdtn rfr", "привет как")] {
            let (text, _) = simulateKeys(input, detector: detector, midWord: midWord, leadingLetter: true)
            #expect(text == expected)
        }
    }

    @Test(arguments: [false, true])
    func enterAndPlainNewlines(midWord: Bool) {
        for newline in ["\n", "\r", "\r\n"] {
            let (text, log) = simulateKeys("ghbdtn" + newline + "rfr\n\n", detector: detector,
                                           midWord: midWord, leadingLetter: true)
            #expect(text == "привет\nкак\n\n")
            #expect(log.count == 1)
        }
    }

    @Test func earlyReplacementDoesNotAddSpaceWithinWord() {
        let (text, log) = simulateKeys("ghbdtn", detector: detector, midWord: true, leadingLetter: true)
        #expect(text == "привет")
        #expect(log.count == 1)
    }

    @Test func leadingLetterCanBeDisabled() {
        let (text, _) = simulateKeys("d Vjcrdt ", detector: detector, midWord: false, leadingLetter: false)
        #expect(text == "d Москве ")
    }
}
