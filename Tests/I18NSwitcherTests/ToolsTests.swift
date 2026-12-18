import Foundation
import I18NCore
import Testing
@testable import I18NSwitcher

struct ToolsTests {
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
