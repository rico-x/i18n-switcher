import Foundation
import Testing
@testable import I18NSwitcher

struct FocusProbeTests {
    @Test(arguments: [nil, 23] as [pid_t?])
    func foreignFieldFallsBackOnlyForSelection(_ owner: pid_t?) {
        guard case .unknown? = FocusProbe.selectionFallback(owner: owner, pid: 42, caretOnly: false),
              case .blocked? = FocusProbe.selectionFallback(owner: owner, pid: 42, caretOnly: true),
              case nil = FocusProbe.selectionFallback(owner: 42, pid: 42, caretOnly: false) else {
            Issue.record("Unexpected routing for a foreign field")
            return
        }
    }

    @Test func boundedRead() {
        var sizes: [Int] = []
        let word = FocusProbe.contextBeforeCaret(position: 100_001, length: 100_001) { range in
            sizes.append(range.length)
            return String(repeating: "a", count: range.length)
        }
        #expect(word?.count == 64)
        #expect(sizes == [64])
    }

    @Test func unknownIsNotAnEnd() {
        for next in [nil, "", "a", "ab"] as [String?] {
            let text = FocusProbe.contextBeforeCaret(position: 4, length: nil) { range in
                #expect(range.location == 4 && range.length == 1)
                return next
            }
            #expect(text == nil)
        }
    }
}
