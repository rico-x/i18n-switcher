import Foundation

/// Binary form of a `LanguageModel`, written by `i18n-dict` and loaded by the app.
/// Loading is two memory copies and one dictionary fill (a few milliseconds for 50k words),
/// so no word list is hashed or counted at launch.
///
/// Layout, little-endian:
///   header (32 bytes): magic "I18D", version, language, hash count, n-gram count,
///                      prefix count (version 2; 0 in version 1), character count (UInt64)
///   hashes:  UInt64 × hash count, sorted (FNV-1a of the lowercase word, see `Lexicon`)
///   n-grams: UInt64 keys × n-gram count, sorted; then Int32 counts in the same order
///   prefixes (version 2): UInt64 × prefix count, sorted hashes of word starts
public enum DictionaryFile {
    static let magic: UInt32 = 0x4438_3149 // "I18D"
    static let version: UInt32 = 2
    static let headerSize = 32

    public enum Failure: Error, Equatable {
        case truncated
        case notADictionary
        case unsupportedVersion(UInt32)
        case wrongLanguage
    }

    public static func encode(_ model: LanguageModel) -> Data {
        let hashes = model.lexicon.sortedHashes
        let prefixes = model.prefixes.sortedHashes
        let keys = model.ngram.counts.keys.sorted()
        var data = Data(capacity: headerSize + hashes.count * 8 + keys.count * 12 + prefixes.count * 8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        append(magic)
        append(version)
        append(UInt32(model.language.rawValue))
        append(UInt32(hashes.count))
        append(UInt32(keys.count))
        append(UInt32(prefixes.count))
        append(UInt64(model.ngram.characterCount))
        for hash in hashes { append(hash) }
        for key in keys { append(key) }
        for key in keys { append(model.ngram.counts[key]!) }
        for prefix in prefixes { append(prefix) }
        return data
    }

    public static func decode(_ data: Data, language: Language) throws -> LanguageModel {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> LanguageModel in
            guard raw.count >= headerSize else { throw Failure.truncated }
            func header(_ offset: Int) -> UInt32 { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
            guard header(0) == magic else { throw Failure.notADictionary }
            let fileVersion = header(4)
            guard fileVersion == 1 || fileVersion == version else { throw Failure.unsupportedVersion(fileVersion) }
            guard header(8) == UInt32(language.rawValue) else { throw Failure.wrongLanguage }
            let hashCount = Int(header(12))
            let ngramCount = Int(header(16))
            let prefixCount = fileVersion == 1 ? 0 : Int(header(20))
            let characterCount = Int(UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 24, as: UInt64.self)))
            guard raw.count == headerSize + hashCount * 8 + ngramCount * 12 + prefixCount * 8 else { throw Failure.truncated }

            func array<T: FixedWidthInteger>(_ type: T.Type, at offset: Int, count: Int) -> [T] {
                [T](unsafeUninitializedCapacity: count) { buffer, initialized in
                    UnsafeMutableRawBufferPointer(buffer)
                        .copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[offset..<(offset + count * MemoryLayout<T>.size)]))
                    initialized = count
                }.map { T(littleEndian: $0) }
            }
            let hashes = array(UInt64.self, at: headerSize, count: hashCount)
            let keysOffset = headerSize + hashCount * 8
            let keys = array(UInt64.self, at: keysOffset, count: ngramCount)
            let counts = array(Int32.self, at: keysOffset + ngramCount * 8, count: ngramCount)
            let prefixes = array(UInt64.self, at: keysOffset + ngramCount * 12, count: prefixCount)
            var table = [UInt64: Int32](minimumCapacity: ngramCount)
            for index in 0..<ngramCount { table[keys[index]] = counts[index] }
            return LanguageModel(language: language, lexicon: Lexicon(sortedHashes: hashes),
                                 prefixes: Lexicon(sortedHashes: prefixes),
                                 ngram: NgramModel(counts: table, characterCount: characterCount))
        }
    }
}
