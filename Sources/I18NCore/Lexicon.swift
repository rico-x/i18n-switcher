/// Word set stored as a sorted array of 64-bit FNV-1a hashes.
/// Lookup is a binary search with no allocation; 200k words take 1.6 MB.
public struct Lexicon: Sendable {
    private let hashes: [UInt64]

    public init<S: Sequence>(_ words: S) where S.Element: StringProtocol {
        var unique = Set<UInt64>()
        for word in words { unique.insert(Self.hash(word)) }
        hashes = unique.sorted()
    }

    /// Hashes that are already sorted and unique, as stored in a dictionary file.
    init(sortedHashes: [UInt64]) {
        hashes = sortedHashes
    }

    var sortedHashes: [UInt64] { hashes }

    public var count: Int { hashes.count }
    public var isEmpty: Bool { hashes.isEmpty }

    /// `word` must already be lowercased.
    @inlinable
    public func contains<S: StringProtocol>(_ word: S) -> Bool {
        contains(hash: Self.hash(word))
    }

    @usableFromInline
    func contains(hash: UInt64) -> Bool {
        var low = 0
        var high = hashes.count
        while low < high {
            let mid = (low &+ high) >> 1
            let value = hashes[mid]
            if value == hash { return true }
            if value < hash { low = mid &+ 1 } else { high = mid }
        }
        return false
    }

    /// Same as `hash(String(scalars).lowercased())`, without building strings: for the per-key check
    /// in the middle of a word. Latin and Cyrillic capitals are lowered directly.
    static func lowercasedHash<C: Collection>(_ scalars: C) -> UInt64 where C.Element == Unicode.Scalar {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        @inline(__always) func add(_ byte: UInt32) {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        for scalar in scalars {
            var value = scalar.value
            switch value {
            case 0x41...0x5A, 0x410...0x42F: value += 0x20
            case 0x401: value = 0x451
            case 0...0x7F, 0x430...0x45F: break
            default:
                if scalar.properties.isUppercase {
                    let lower = scalar.properties.lowercaseMapping.unicodeScalars
                    if lower.count == 1 { value = lower.first!.value }
                }
            }
            switch value {
            case 0..<0x80:
                add(value)
            case 0x80..<0x800:
                add(0xC0 | value >> 6); add(0x80 | value & 0x3F)
            case 0x800..<0x10000:
                add(0xE0 | value >> 12); add(0x80 | value >> 6 & 0x3F); add(0x80 | value & 0x3F)
            default:
                add(0xF0 | value >> 18); add(0x80 | value >> 12 & 0x3F); add(0x80 | value >> 6 & 0x3F); add(0x80 | value & 0x3F)
            }
        }
        return hash
    }

    @inlinable
    public static func hash<S: StringProtocol>(_ word: S) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in word.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }
}
