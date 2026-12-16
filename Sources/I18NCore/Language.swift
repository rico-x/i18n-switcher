/// Languages the detector has models for.
public enum Language: UInt8, Sendable, CaseIterable {
    case english = 0
    case russian = 1

    /// Maps a BCP 47 code such as "en", "en-US" or "ru" to a supported language.
    public init?(languageCode: String) {
        switch languageCode.prefix(2).lowercased() {
        case "en": self = .english
        case "ru": self = .russian
        default: return nil
        }
    }

    public var opposite: Language { self == .english ? .russian : .english }

    public var shortName: String { self == .english ? "EN" : "RU" }

    @inline(__always)
    public func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        switch self {
        case .english:
            return (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
        case .russian:
            return (v >= 0x410 && v <= 0x44F) || v == 0x401 || v == 0x451
        }
    }

    var vowels: Set<Unicode.Scalar> {
        switch self {
        case .english: return Set("aeiouy".unicodeScalars)
        case .russian: return Set("аеёиоуыэюя".unicodeScalars)
        }
    }
}

enum Punctuation {
    /// Characters that may end a word: ".,!?;:".
    @inline(__always)
    static func isSentence(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x2E, 0x2C, 0x21, 0x3F, 0x3B, 0x3A: return true
        default: return false
        }
    }
}

extension String {
    init<S: Sequence>(scalars: S) where S.Element == Unicode.Scalar {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        self.init(view)
    }
}
