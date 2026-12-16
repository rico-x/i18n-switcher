/// One physical key press: macOS virtual key code plus Shift and Caps Lock.
/// The buffer stores strokes, not characters, so a word can be rendered in any layout.
public struct KeyStroke: Sendable, Hashable {
    public static let shiftBit: UInt8 = 1
    public static let capsBit: UInt8 = 2

    public var keyCode: UInt16
    public var state: UInt8

    @inline(__always)
    public init(keyCode: UInt16, shift: Bool, capsLock: Bool = false) {
        self.keyCode = keyCode
        self.state = (shift ? Self.shiftBit : 0) | (capsLock ? Self.capsBit : 0)
    }

    @inline(__always)
    public init(keyCode: UInt16, state: UInt8) {
        self.keyCode = keyCode
        self.state = state & 3
    }

    public var shift: Bool { state & Self.shiftBit != 0 }
}

/// Character table of a keyboard layout: 128 key codes x 4 modifier states.
/// The app fills it from UCKeyTranslate; tests use the fixtures below.
public struct KeyLayout: Sendable {
    public static let keyCount = 128
    public static let stateCount = 4

    public let id: String
    public let language: Language?
    @usableFromInline let table: [UInt32]
    private let reverse: [UInt32: UInt16]

    /// - Parameter table: `keyCount * stateCount` scalar values, 0 where the key gives no single character.
    public init(id: String, language: Language?, table: [UInt32]) {
        precondition(table.count == Self.keyCount * Self.stateCount, "Invalid layout table size")
        self.id = id
        self.language = language
        self.table = table
        var reverse: [UInt32: UInt16] = [:]
        // Prefer the plainest state for each character.
        for state in 0..<Self.stateCount {
            for key in 0..<Self.keyCount {
                let value = table[key * Self.stateCount + state]
                if value != 0 && reverse[value] == nil {
                    reverse[value] = UInt16(key * Self.stateCount + state)
                }
            }
        }
        self.reverse = reverse
    }

    @inlinable @inline(__always)
    public func scalarValue(_ stroke: KeyStroke) -> UInt32 {
        let key = Int(stroke.keyCode)
        guard key < Self.keyCount else { return 0 }
        return table[key &* Self.stateCount &+ Int(stroke.state)]
    }

    @inlinable @inline(__always)
    public func scalar(_ stroke: KeyStroke) -> Unicode.Scalar? {
        let value = scalarValue(stroke)
        return value == 0 ? nil : Unicode.Scalar(value)
    }

    /// The key and modifiers that type `scalar` in this layout.
    public func stroke(for scalar: Unicode.Scalar) -> KeyStroke? {
        guard let index = reverse[scalar.value] else { return nil }
        return KeyStroke(keyCode: index / UInt16(Self.stateCount), state: UInt8(index % UInt16(Self.stateCount)))
    }

    /// Renders strokes; nil if any stroke has no character in this layout.
    public func scalars<C: Collection>(_ strokes: C) -> [Unicode.Scalar]? where C.Element == KeyStroke {
        var result: [Unicode.Scalar] = []
        result.reserveCapacity(strokes.count)
        for stroke in strokes {
            guard let scalar = scalar(stroke) else { return nil }
            result.append(scalar)
        }
        return result
    }

    /// Strokes that type `text`; nil if a character is not on this layout.
    public func strokes(for text: String) -> [KeyStroke]? {
        var result: [KeyStroke] = []
        for scalar in text.unicodeScalars {
            guard let stroke = stroke(for: scalar) else { return nil }
            result.append(stroke)
        }
        return result
    }
}

// MARK: - Fixtures (ANSI key codes): US and Russian - PC, for tests and benchmarks.

extension KeyLayout {
    public static let fixtureUS = fixture(id: "fixture.US", language: .english, keys: [
        (0, "a", "A"), (1, "s", "S"), (2, "d", "D"), (3, "f", "F"), (4, "h", "H"), (5, "g", "G"),
        (6, "z", "Z"), (7, "x", "X"), (8, "c", "C"), (9, "v", "V"), (11, "b", "B"), (12, "q", "Q"),
        (13, "w", "W"), (14, "e", "E"), (15, "r", "R"), (16, "y", "Y"), (17, "t", "T"), (18, "1", "!"),
        (19, "2", "@"), (20, "3", "#"), (21, "4", "$"), (22, "6", "^"), (23, "5", "%"), (24, "=", "+"),
        (25, "9", "("), (26, "7", "&"), (27, "-", "_"), (28, "8", "*"), (29, "0", ")"), (30, "]", "}"),
        (31, "o", "O"), (32, "u", "U"), (33, "[", "{"), (34, "i", "I"), (35, "p", "P"), (37, "l", "L"),
        (38, "j", "J"), (39, "'", "\""), (40, "k", "K"), (41, ";", ":"), (42, "\\", "|"), (43, ",", "<"),
        (44, "/", "?"), (45, "n", "N"), (46, "m", "M"), (47, ".", ">"), (49, " ", " "), (50, "`", "~"),
    ])

    public static let fixtureRussianPC = fixture(id: "fixture.RussianWin", language: .russian, keys: [
        (0, "ф", "Ф"), (1, "ы", "Ы"), (2, "в", "В"), (3, "а", "А"), (4, "р", "Р"), (5, "п", "П"),
        (6, "я", "Я"), (7, "ч", "Ч"), (8, "с", "С"), (9, "м", "М"), (11, "и", "И"), (12, "й", "Й"),
        (13, "ц", "Ц"), (14, "у", "У"), (15, "к", "К"), (16, "н", "Н"), (17, "е", "Е"), (18, "1", "!"),
        (19, "2", "\""), (20, "3", "№"), (21, "4", ";"), (22, "6", ":"), (23, "5", "%"), (24, "=", "+"),
        (25, "9", "("), (26, "7", "?"), (27, "-", "_"), (28, "8", "*"), (29, "0", ")"), (30, "ъ", "Ъ"),
        (31, "щ", "Щ"), (32, "г", "Г"), (33, "х", "Х"), (34, "ш", "Ш"), (35, "з", "З"), (37, "д", "Д"),
        (38, "о", "О"), (39, "э", "Э"), (40, "л", "Л"), (41, "ж", "Ж"), (42, "\\", "/"), (43, "б", "Б"),
        (44, ".", ","), (45, "т", "Т"), (46, "ь", "Ь"), (47, "ю", "Ю"), (49, " ", " "), (50, "ё", "Ё"),
    ])

    private static func fixture(id: String, language: Language, keys: [(Int, String, String)]) -> KeyLayout {
        var table = [UInt32](repeating: 0, count: keyCount * stateCount)
        for (key, plain, shifted) in keys {
            let lower = plain.unicodeScalars.first!.value
            let upper = shifted.unicodeScalars.first!.value
            let isLetter = language.isLetter(Unicode.Scalar(lower)!)
            table[key * stateCount + 0] = lower
            table[key * stateCount + 1] = upper
            // macOS Caps Lock uppercases letters only and does not invert with Shift.
            table[key * stateCount + 2] = isLetter ? upper : lower
            table[key * stateCount + 3] = upper
        }
        return KeyLayout(id: id, language: language, table: table)
    }
}

extension KeyLayout {
    /// Keys (plain and with Shift) whose characters differ between two layouts, where at least one
    /// of the two is not a letter: "\"" and "@", "№" and "#", "." and "/", "х" and "[". Double Shift
    /// converts each of them on its own; the self-test and the tests walk this list.
    public static func symbolPairs(from source: KeyLayout, to target: KeyLayout)
        -> [(stroke: KeyStroke, source: Unicode.Scalar, target: Unicode.Scalar)] {
        guard let from = source.language, let to = target.language else { return [] }
        let skipped: Set<UInt16> = [MacKey.space, MacKey.returnKey, MacKey.keypadEnter, MacKey.tab, MacKey.delete, MacKey.escape]
        var pairs: [(stroke: KeyStroke, source: Unicode.Scalar, target: Unicode.Scalar)] = []
        for key in 0..<UInt16(keyCount) where !skipped.contains(key) && !MacKey.isNavigation(key) && !MacKey.isModifier(key) {
            for shift in [false, true] {
                let stroke = KeyStroke(keyCode: key, shift: shift)
                guard let typed = source.scalar(stroke), let other = target.scalar(stroke), typed != other,
                      !(from.isLetter(typed) && to.isLetter(other)) else { continue }
                pairs.append((stroke, typed, other))
            }
        }
        return pairs
    }
}
