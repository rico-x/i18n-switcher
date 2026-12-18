import Foundation
import I18NCore
import Testing
@testable import I18NSwitcher

struct ToolsTests {
    @Test func directionalMapping() {
        let text = Transforms.mapKeys("ghbdtn 🌍", from: .fixtureUS, to: .fixtureRussianPC)
        #expect(text == "привет 🌍")
        #expect(Transforms.mapKeys(text, from: .fixtureRussianPC, to: .fixtureUS) == "ghbdtn 🌍")
    }
}
