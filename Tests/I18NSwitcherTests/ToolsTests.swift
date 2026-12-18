import Foundation
import I18NCore
import Testing
@testable import I18NSwitcher

struct ToolsTests {
    @Test func archiveRoundTripAndValidation() throws {
        let name = "i18n-switcher-tests.archive"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "autoSwitch")
        defaults.set(false, forKey: "optionTap")
        defaults.set(["tool"], forKey: "manual.app.A")
        defaults.set(["A": "off"], forKey: "appRules")
        defaults.set(true, forKey: "acceptSynthetic")
        var archive = SettingsArchive(defaults)
        let data = try JSONEncoder().encode(archive)
        defaults.removePersistentDomain(forName: name)
        defaults.set(["old"], forKey: "learned.group.Test")
        try SettingsArchive.parse(data).apply(to: defaults)
        #expect(defaults.stringArray(forKey: "manual.app.A") == ["tool"])
        #expect(defaults.object(forKey: "learned.group.Test") == nil)
        #expect(defaults.bool(forKey: "autoSwitch"))
        #expect(!defaults.bool(forKey: "acceptSynthetic"))
        #expect(archive.bindings[.option] == .off)
        archive.toggles["acceptSynthetic"] = true
        #expect(throws: Error.self) { try archive.apply(to: defaults) }
        #expect(!defaults.bool(forKey: "acceptSynthetic"))
        archive.toggles["acceptSynthetic"] = nil
        archive.version = 2
        #expect(throws: Error.self) { try archive.apply(to: defaults) }
    }

    @Test func exportUsesOnlyAggregates() {
        let metrics = Metrics()
        let marker = UUID().uuidString
        metrics.probe(marker)
        metrics.noteApp(123, name: marker)
        metrics.update { $0.recentWords.append((123, marker)) }
        #expect(metrics.snapshot(includeOutcome: true).contains(marker))
        #expect(!metrics.snapshot().contains(marker))
    }

    @Test func longSelectionsRetainDefaultAndSkipOnlyByOptIn() {
        var state = SharedSnapshot()
        #expect(state.reselect(4096) == 4096)
        state.skipLongReselection = true
        #expect(state.reselect(256) == 256 && state.reselect(257) == 0)
    }

    @Test func directionalMapping() {
        let text = Transforms.mapKeys("ghbdtn 🌍", from: .fixtureUS, to: .fixtureRussianPC)
        #expect(text == "привет 🌍")
        #expect(Transforms.mapKeys(text, from: .fixtureRussianPC, to: .fixtureUS) == "ghbdtn 🌍")
    }
}
