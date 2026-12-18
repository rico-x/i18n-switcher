import Foundation

/// Only portable preferences. Never restore arbitrary defaults, system login items,
/// permissions or the debug switch accepting synthetic events.
struct SettingsArchive: Codable {
    static let switches = ["autoSwitch", "midWord", "strictField", "learnFromUndo", "layoutPerApp",
                           "skipLongReselection", "cursorFlag", "cursorFlagSmall", "cursorFlagHideTyping", "cursorFlagEditableOnly", "excludeGames"]
    static let rules = ["appRules", "appTimings", "appLayouts"]
    static func wordKey(_ key: String) -> Bool {
        ["wordExceptions", "learnedWords"].contains(key) ||
            ["manual.app.", "learned.app.", "manual.group.", "learned.group."].contains { key.hasPrefix($0) }
    }
    var version = 1
    var toggles: [String: Bool]
    var lists: [String: [String]]
    var mappings: [String: [String: String]]
    var style: String
    var bindings: Bindings
    var profiles: Profiles
    var pair: [String]

    init(_ defaults: UserDefaults) {
        toggles = [:]
        lists = [:]
        mappings = [:]
        for key in Self.switches { toggles[key] = defaults.object(forKey: key) as? Bool }
        for key in defaults.dictionaryRepresentation().keys where Self.wordKey(key) || key == "keycodeApps" {
            lists[key] = defaults.stringArray(forKey: key)
        }
        for key in Self.rules { mappings[key] = defaults.dictionary(forKey: key) as? [String: String] }
        style = defaults.string(forKey: "menuBarStyle") ?? "letters"
        bindings = defaults.data(forKey: "bindings").flatMap { try? JSONDecoder().decode(Bindings.self, from: $0) }
            ?? Bindings(legacy: defaults)
        profiles = defaults.data(forKey: "profiles").flatMap { try? JSONDecoder().decode(Profiles.self, from: $0) } ?? Profiles()
        pair = defaults.stringArray(forKey: "manualPair") ?? []
    }

    static func parse(_ data: Data) throws -> Self {
        guard data.count <= 8_388_608 else { throw CocoaError(.fileReadTooLarge) }
        let archive = try JSONDecoder().decode(Self.self, from: data)
        try archive.validate()
        return archive
    }

    private func validate() throws {
        guard version == 1, bindings.valid, Settings.MenuBarStyle(rawValue: style) != nil,
              pair.isEmpty || (pair.count == 2 && pair[0] != pair[1]),
              toggles.keys.allSatisfy(Self.switches.contains), mappings.keys.allSatisfy(Self.rules.contains),
              lists.keys.allSatisfy({ Self.wordKey($0) || $0 == "keycodeApps" }),
              mappings["appRules"]?.values.allSatisfy({ AppMode(rawValue: $0) != nil }) != false,
              mappings["appTimings"]?.values.allSatisfy({ CorrectionTiming(rawValue: $0) != nil }) != false,
              profiles.assigned.values.allSatisfy({ profiles.values["group." + $0] != nil })
        else { throw CocoaError(.fileReadCorruptFile) }
    }

    func apply(to defaults: UserDefaults) throws {
        try validate()
        let controls = try JSONEncoder().encode(bindings)
        let groups = try JSONEncoder().encode(profiles)
        for key in defaults.dictionaryRepresentation().keys where Self.wordKey(key) || key == "keycodeApps" {
            defaults.removeObject(forKey: key)
        }
        for key in Self.switches { defaults.set(toggles[key], forKey: key) }
        for key in Self.rules { defaults.set(mappings[key], forKey: key) }
        for (key, values) in lists { defaults.set(values, forKey: key) }
        defaults.set(style, forKey: "menuBarStyle")
        defaults.set(controls, forKey: "bindings")
        defaults.set(groups, forKey: "profiles")
        defaults.set(pair, forKey: "manualPair")
    }
}
