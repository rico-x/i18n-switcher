import I18NCore

/// Shared by --keys, the line set and phrase evaluation. A swallowed boundary is emitted by
/// the replacement, an ordinary boundary by the original key, never both.
struct SimulatedField {
    var layout: Int
    private var contents: [Unicode.Scalar] = []
    private var clock: UInt64 = 1_000_000_000

    init(layout: Int) { self.layout = layout }

    var text: String { String(String.UnicodeScalarView(contents)) }

    mutating func press(_ stroke: KeyStroke, engine: inout TypingEngine,
                        trace: ((String) -> Void)? = nil) {
        clock &+= 30_000_000
        let event = KeyEventInfo(keyCode: stroke.keyCode, shift: stroke.shift,
                                 capsLock: stroke.state & KeyStroke.capsBit != 0, timestamp: clock)
        let swallowed = engine.keyDown(event, layout: layout) { replacement in
            if let trace {
                let before = String(String.UnicodeScalarView(contents.suffix(replacement.remove)))
                trace("\(before.debugDescription) → \(replacement.text.debugDescription)")
            }
            contents.removeLast(min(replacement.remove, contents.count))
            contents.append(contentsOf: replacement.text.unicodeScalars)
            switch replacement.boundary {
            case .space: contents.append(" ")
            case .enter: contents.append("\n")
            case nil: break
            }
            if let target = replacement.switchTo { layout = target }
            return true
        }
        if !swallowed {
            contents.append(stroke.keyCode == MacKey.returnKey ? "\n" : engine.layouts[layout].scalar(stroke) ?? "?")
        }
    }
}

/// How the engine is set up: what the app does in each per-application mode.
enum EngineMode: String, CaseIterable, Codable, Sendable {
    /// Words are corrected at the space or Enter only.
    case boundary
    /// Also in the middle of a word (`TypingEngine.correctsMidWord`).
    case midWord = "mid"
    /// Automatic correction off: only double Shift, which a line never presses.
    case manual
}

/// The layouts every simulation runs on: 0 is US, 1 is Russian - PC.
let simulatedLayouts = [KeyLayout.fixtureUS, KeyLayout.fixtureRussianPC]

/// A line of keys in the notation of `--keys` and data/lines.json:
/// - a Latin letter is the key that types it on US, a Cyrillic one the key on Russian - PC;
/// - any other character is looked up on the layout of the letter before it (at the start, on
///   the layout the line starts on), then on the other one: "ghbdtn," is G H B D T N and the
///   comma key, "привет," ends with Shift and the slash key;
/// - "\n" (or "\r") is Return, "⇄" is the person switching the layout by hand.
/// Without corrections and with only the person's own switches, the field would show the line
/// as written, "⇄" left out.
struct KeyLine: Sendable {
    static let toggle: Character = "⇄"

    enum Key: Sendable, Equatable {
        case stroke(KeyStroke)
        case switchLayout
    }

    let keys: [Key]
    /// Characters no layout has a key for.
    let missing: [Character]

    init(_ text: String, start: Int) {
        var keys: [Key] = []
        var missing: [Character] = []
        var notation = start
        for character in text {
            if character == Self.toggle {
                keys.append(.switchLayout)
                continue
            }
            if character == "\n" || character == "\r" || character == "\r\n" {
                keys.append(.stroke(KeyStroke(keyCode: MacKey.returnKey, shift: false)))
                continue
            }
            guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else {
                missing.append(character)
                continue
            }
            if Language.english.isLetter(scalar) { notation = 0 } else if Language.russian.isLetter(scalar) { notation = 1 }
            guard let stroke = simulatedLayouts[notation].stroke(for: scalar)
                    ?? simulatedLayouts[1 - notation].stroke(for: scalar) else {
                missing.append(character)
                continue
            }
            keys.append(.stroke(stroke))
        }
        self.keys = keys
        self.missing = missing
    }

    /// What the field shows with no engine at all, and the layout at the end.
    func typedAsIs(start: Int) -> (text: String, layout: Int) {
        var layout = start
        var text = String.UnicodeScalarView()
        for key in keys {
            switch key {
            case .switchLayout: layout = 1 - layout
            case .stroke(let stroke):
                text.append(stroke.keyCode == MacKey.returnKey ? "\n" : simulatedLayouts[layout].scalar(stroke) ?? "?")
            }
        }
        return (String(text), layout)
    }
}

struct LineOutcome {
    var text: String
    var layout: Int
    /// Every replacement, and characters without a key.
    var log: [String]
}

/// Types the line into a simulated field through the engine, as the app does.
func typeLine(_ line: KeyLine, start: Int, detector: Detector, mode: EngineMode,
              leadingLetter: Bool = true) -> LineOutcome {
    var engine = TypingEngine(detector: detector)
    engine.convertsLeadingLetter = leadingLetter
    engine.correctsMidWord = mode == .midWord
    engine.autoSwitch = mode != .manual
    engine.setLayouts(simulatedLayouts)
    var field = SimulatedField(layout: start)
    var log = line.missing.map { "нет клавиши для \($0)" }
    for key in line.keys {
        switch key {
        case .switchLayout: field.layout = 1 - field.layout
        case .stroke(let stroke): field.press(stroke, engine: &engine) { log.append($0) }
        }
    }
    return LineOutcome(text: field.text, layout: field.layout, log: log)
}

func simulateKeys(_ text: String, detector: Detector, midWord: Bool, leadingLetter: Bool,
                  start: Int = 0) -> (String, [String]) {
    let outcome = typeLine(KeyLine(text, start: start), start: start, detector: detector,
                           mode: midWord ? .midWord : .boundary, leadingLetter: leadingLetter)
    return (outcome.text, outcome.log)
}
