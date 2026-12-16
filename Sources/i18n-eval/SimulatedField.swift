import I18NCore

/// Shared by --keys and phrase evaluation. A swallowed boundary is emitted by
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

func simulateKeys(_ text: String, detector: Detector, midWord: Bool, leadingLetter: Bool) -> (String, [String]) {
    var engine = TypingEngine(detector: detector)
    engine.convertsLeadingLetter = leadingLetter
    engine.correctsMidWord = midWord
    engine.setLayouts([.fixtureUS, .fixtureRussianPC])
    var field = SimulatedField(layout: 0)
    var log: [String] = []
    for character in text {
        let stroke: KeyStroke
        if character == "\n" || character == "\r" || character == "\r\n" {
            stroke = KeyStroke(keyCode: MacKey.returnKey, shift: false)
        } else if character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first,
                  let key = KeyLayout.fixtureUS.stroke(for: scalar) {
            stroke = key
        } else {
            log.append("нет клавиши для \(character)")
            continue
        }
        field.press(stroke, engine: &engine) { log.append($0) }
    }
    return (field.text, log)
}
