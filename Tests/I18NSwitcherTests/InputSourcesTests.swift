import I18NCore
import Testing
@testable import I18NSwitcher

/// Layouts read from the system keyboard layout data.
struct InputSourcesTests {
    /// U.S. International – PC: its dead keys print their character before a key they do not
    /// combine with, so the keys of "этап" give "'nfg" there.
    @Test func usInternationalDeadKeys() throws {
        let layout = try #require(InputSources.layout(id: "com.apple.keylayout.USInternational-PC", language: .english))
        let fixture = KeyLayout.fixtureUSInternational
        for key in [39, 50, 22] as [UInt16] {
            for state in 0..<UInt8(KeyLayout.stateCount) {
                let stroke = KeyStroke(keyCode: key, state: state)
                #expect(layout.isDead(stroke) == fixture.isDead(stroke), "kc \(key) state \(state)")
                #expect(layout.scalar(stroke) == fixture.scalar(stroke), "kc \(key) state \(state)")
                #expect(layout.standaloneScalar(stroke) == fixture.standaloneScalar(stroke), "kc \(key) state \(state)")
            }
        }
        let apostrophe = KeyStroke(keyCode: 39, shift: false)
        for (key, combines) in [(45, false), (3, false), (14, true), (0, true), (8, true), (49, true)] as [(UInt16, Bool)] {
            let next = KeyStroke(keyCode: key, shift: false)
            #expect(layout.combines(apostrophe, next) == combines, "kc \(key)")
            #expect(fixture.combines(apostrophe, next) == combines, "kc \(key)")
        }
        // Letters and the other keys are as on U.S.
        for key in 0..<UInt16(KeyLayout.keyCount) where ![39, 50, 22].contains(key) {
            let stroke = KeyStroke(keyCode: key, shift: false)
            if let typed = KeyLayout.fixtureUS.scalar(stroke) { #expect(layout.scalar(stroke) == typed, "kc \(key)") }
        }
    }
}

/// Event plans for replacements.
struct InjectorTests {
    /// A dead key the app holds is made to print with a Space before the Backspaces.
    @Test func commitsAWaitingDeadKeyFirst() {
        let replacement = Replacement(remove: 3, text: "всё", boundary: .space, switchTo: 1, commitDead: true)
        let keys = Injector.plan(replacement).compactMap { step -> UInt16? in
            if case let .key(code, _) = step { return code } else { return nil }
        }
        #expect(keys == [MacKey.space, MacKey.delete, MacKey.delete, MacKey.delete, MacKey.space])
    }

    /// Typed by key codes, a character only a dead key prints stays Unicode: the key would wait
    /// for the next one.
    @Test func deadKeyCharactersStayUnicode() {
        let replacement = Replacement(remove: 0, text: "don't", boundary: nil, switchTo: 0)
        let steps = Injector.plan(replacement, keyLayout: .fixtureUSInternational)
        let apostrophe = steps.contains { step in
            if case let .text(units) = step { return units == Array("'".utf16) } else { return false }
        }
        #expect(apostrophe)
        #expect(!steps.contains { step in
            if case let .key(code, _) = step { return code == 39 } else { return false }
        })
    }
}
