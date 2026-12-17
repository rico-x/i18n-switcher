import Foundation

/// The version of the running build, from its Info.plist: shown in the menu, the tooltip and
/// the statistics, so a report names the build it came from.
enum AppVersion {
    /// "2026.12.18"; "из исходников" without a bundle (`swift run`).
    static let version = info("CFBundleShortVersionString") ?? "из исходников"
    /// Short commit hash, "+" when the build had uncommitted changes.
    static let commit = info("I18NCommit")
    /// Build time, UTC: CFBundleVersion is "yyyyMMddHHmm".
    static let built: String? = info("CFBundleVersion").flatMap { stamp in
        let digits = Array(stamp)
        guard digits.count == 12, digits.allSatisfy(\.isNumber) else { return nil }
        let part = { (range: Range<Int>) in String(digits[range]) }
        return "\(part(6..<8)).\(part(4..<6)).\(part(0..<4)) \(part(8..<10)):\(part(10..<12)) UTC"
    }

    /// "2026.12.18 · c3c7e07+ · собрано 18.12.2026 09:41 UTC".
    static var summary: String {
        var parts = [version]
        if let commit { parts.append(commit.hasSuffix("+") ? "\(commit.dropLast()) с изменениями" : commit) }
        if let built { parts.append("собрано \(built)") }
        return parts.joined(separator: " · ")
    }

    private static func info(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.isEmpty, !value.hasPrefix("__") else { return nil }
        return value
    }
}
