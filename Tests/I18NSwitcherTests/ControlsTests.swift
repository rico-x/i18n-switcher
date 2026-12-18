import Foundation
import Testing
@testable import I18NSwitcher

struct ControlsTests {
    @Test func bindingsAndConflicts() throws {
        var b = Bindings()
        #expect(b[.doubleShift] == .fix && b[.p] == .off)
        b.set(.left, .english)
        b.set(.right, .russian)
        #expect(b[.doubleShift] == .off && b.valid)
        b.set(.doubleShift, .toggle)
        #expect(b[.left] == .off && b[.right] == .off && b.valid)
        let loaded = try JSONDecoder().decode(Bindings.self, from: JSONEncoder().encode(b))
        #expect(loaded == b)
    }
}
