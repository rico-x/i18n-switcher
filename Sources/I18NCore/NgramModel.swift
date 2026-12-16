import Foundation

/// Character trigram model with interpolated smoothing.
/// Keys pack up to three scalars (21 bits each) into one UInt64.
struct NgramModel: Sendable {
    private static let start: UInt32 = 0x5E // "^"
    private static let end: UInt32 = 0x24   // "$"

    private(set) var counts: [UInt64: Int32]
    private(set) var characterCount: Int

    /// Counts as stored in a dictionary file.
    init(counts: [UInt64: Int32], characterCount: Int) {
        self.counts = counts
        self.characterCount = characterCount
    }

    init(words: Set<String>) {
        var counts: [UInt64: Int32] = [:]
        var characterCount = 0
        var bounded: [UInt32] = []
        for word in words {
            Self.bound(word, into: &bounded)
            for index in 2..<bounded.count {
                counts[Self.key(bounded[index]), default: 0] += 1
                counts[Self.key(bounded[index - 1], bounded[index]), default: 0] += 1
                counts[Self.key(bounded[index - 2], bounded[index - 1], bounded[index]), default: 0] += 1
                characterCount += 1
            }
        }
        // Start-of-word contexts occur once per entry.
        counts[Self.key(Self.start)] = Int32(words.count)
        counts[Self.key(Self.start, Self.start)] = Int32(words.count)
        self.counts = counts
        self.characterCount = characterCount
    }

    /// Average log-probability per character; `word` must be lowercased.
    func score(_ word: String) -> Double {
        var bounded: [UInt32] = []
        Self.bound(word, into: &bounded)
        var logProbability = 0.0
        for index in 2..<bounded.count {
            let a = bounded[index - 2], b = bounded[index - 1], c = bounded[index]
            let unigram = (Double(frequency(Self.key(c))) + 1.0) / (Double(characterCount) + 40.0)
            let bigram = (Double(frequency(Self.key(b, c))) + 12 * unigram) / (Double(frequency(Self.key(b))) + 12.0)
            let trigram = (Double(frequency(Self.key(a, b, c))) + 9 * bigram) / (Double(frequency(Self.key(a, b))) + 9.0)
            logProbability += log(trigram)
        }
        return logProbability / Double(bounded.count - 2)
    }

    /// Average log-probability per character of the start of a word: no end-of-word step.
    func prefixScore(_ prefix: String) -> Double {
        var bounded: [UInt32] = []
        Self.bound(prefix, into: &bounded)
        bounded.removeLast()
        guard bounded.count > 2 else { return 0 }
        var logProbability = 0.0
        for index in 2..<bounded.count {
            let a = bounded[index - 2], b = bounded[index - 1], c = bounded[index]
            let unigram = (Double(frequency(Self.key(c))) + 1.0) / (Double(characterCount) + 40.0)
            let bigram = (Double(frequency(Self.key(b, c))) + 12 * unigram) / (Double(frequency(Self.key(b))) + 12.0)
            let trigram = (Double(frequency(Self.key(a, b, c))) + 9 * bigram) / (Double(frequency(Self.key(a, b))) + 9.0)
            logProbability += log(trigram)
        }
        return logProbability / Double(bounded.count - 2)
    }

    @inline(__always)
    private func frequency(_ key: UInt64) -> Int32 { counts[key] ?? 0 }

    private static func bound(_ word: String, into buffer: inout [UInt32]) {
        buffer.removeAll(keepingCapacity: true)
        buffer.append(start)
        buffer.append(start)
        for scalar in word.unicodeScalars { buffer.append(scalar.value) }
        buffer.append(end)
    }

    @inline(__always) private static func key(_ a: UInt32) -> UInt64 { UInt64(a) }
    @inline(__always) private static func key(_ a: UInt32, _ b: UInt32) -> UInt64 { UInt64(a) | UInt64(b) << 21 }
    @inline(__always) private static func key(_ a: UInt32, _ b: UInt32, _ c: UInt32) -> UInt64 {
        UInt64(a) | UInt64(b) << 21 | UInt64(c) << 42
    }
}
