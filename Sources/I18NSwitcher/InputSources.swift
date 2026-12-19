import AppKit
import Carbon
import I18NCore

/// Enabled keyboard layouts, their character tables and the selected one. Main thread only:
/// Text Input Sources calls are not safe elsewhere.
final class InputSources: NSObject {
    struct Entry {
        let id: String
        /// Name as macOS shows it, for the menu and the "flag and name" menu bar style.
        let name: String
        let source: TISInputSource
        let layout: KeyLayout
    }

    private(set) var entries: [Entry] = []
    private(set) var currentLabel = "··"
    private(set) var currentName = ""
    private(set) var currentID: String?
    private let shared: SharedState
    private let metrics: Metrics
    private var switchRequestedAt: UInt64 = 0
    /// Requests made so far: a check scheduled after one is left to the next.
    private var requests = 0
    /// The report being published follows a switch of ours.
    private var answered = false
    var onChange: (() -> Void)?

    init(shared: SharedState, metrics: Metrics) {
        self.shared = shared
        self.metrics = metrics
    }

    func start() {
        reload()
        let center = DistributedNotificationCenter.default()
        // Background agents get distributed notifications only with immediate delivery.
        center.addObserver(self, selector: #selector(selectionChanged),
                           name: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                           object: nil, suspensionBehavior: .deliverImmediately)
        center.addObserver(self, selector: #selector(enabledChanged),
                           name: NSNotification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
                           object: nil, suspensionBehavior: .deliverImmediately)
    }

    /// Selects a layout by id; called after a correction.
    @discardableResult
    func select(id: String) -> Bool {
        guard let entry = entries.first(where: { $0.id == id }) else { return false }
        switchRequestedAt = monotonicNow()
        SelfTest.trace.add("tis   select \(id)")
        let started = monotonicNow()
        let status = TISSelectInputSource(entry.source)
        let elapsed = monotonicNow() &- started
        metrics.appendSample(elapsed, to: \.switchCalls)
        metrics.update {
            $0.switchCallCount += 1
            if elapsed >= 100_000_000 { $0.slowSwitches += 1 }
            if status != noErr { $0.switchFailures += 1 }
        }
        guard status == noErr else {
            switchRequestedAt = 0
            return false
        }
        // A request for the layout already selected brings no report.
        requests += 1
        let request = requests
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.requests == request else { return }
            self.resync()
        }
        return true
    }

    /// Reads the selected layout again and reports it if it differs from the last report: macOS
    /// may send no notification when "Automatically switch to a document's input source" gives
    /// an application its layout back.
    func resync() {
        // The report of a request made a moment ago is still on its way.
        if switchRequestedAt != 0 && monotonicNow() &- switchRequestedAt < 250_000_000 { return }
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return }
        let id: String? = property(source, kTISPropertyInputSourceID)
        guard id != currentID else {
            switchRequestedAt = 0 // asked for the layout already selected: no report will come
            return
        }
        answered = switchRequestedAt != 0
        switchRequestedAt = 0
        metrics.update { $0.missedReports += 1 }
        publishCurrent()
    }

    func select(language: Language) {
        if let entry = entries.first(where: { $0.layout.language == language }) {
            select(id: entry.id)
        }
    }

    @objc private func selectionChanged() {
        answered = switchRequestedAt != 0
        if switchRequestedAt != 0 {
            metrics.appendSample(monotonicNow() &- switchRequestedAt, to: \.switchLatencies)
            switchRequestedAt = 0
        }
        publishCurrent()
    }

    @objc private func enabledChanged() {
        reload()
    }

    private func reload() {
        let filter = [
            kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String,
            kTISPropertyInputSourceIsSelectCapable as String: true,
        ] as CFDictionary
        let list = (TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource]) ?? []
        var entries: [Entry] = []
        for source in list {
            guard let type: String = property(source, kTISPropertyInputSourceType),
                  type == (kTISTypeKeyboardLayout as String),
                  let id: String = property(source, kTISPropertyInputSourceID),
                  let data: AnyObject = property(source, kTISPropertyUnicodeKeyLayoutData) else { continue }
            let languages: [String] = property(source, kTISPropertyInputSourceLanguages) ?? []
            let language = languages.first.flatMap(Language.init(languageCode:))
            let (table, dead) = Self.characterTable(data as! CFData)
            let name: String = property(source, kTISPropertyLocalizedName) ?? id
            entries.append(Entry(id: id, name: name, source: source,
                                 layout: KeyLayout(id: id, language: language, table: table, dead: dead)))
        }
        self.entries = entries
        let layouts = entries.map(\.layout)
        shared.update { state in
            state.layouts = layouts
            state.layoutsVersion += 1
        }
        let summary = entries.map { "\($0.id) [\($0.layout.language?.shortName ?? "?")]" }.joined(separator: ", ")
        log.notice("Layouts: \(summary, privacy: .public)")
        publishCurrent()
    }

    private func publishCurrent() {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return }
        let id: String? = property(source, kTISPropertyInputSourceID)
        let index = entries.firstIndex { $0.id == id }
        currentID = id
        currentName = property(source, kTISPropertyLocalizedName) ?? id ?? ""
        if let index, let language = entries[index].layout.language {
            currentLabel = language.shortName
        } else {
            let languages: [String] = property(source, kTISPropertyInputSourceLanguages) ?? []
            currentLabel = languages.first.map { String($0.prefix(2)).uppercased() } ?? "··"
        }
        let answered = self.answered
        self.answered = false
        shared.update {
            $0.current = index
            $0.systemCurrent = index
            $0.systemVersion += 1
            $0.systemReportedAt = monotonicNow()
            $0.systemReportAnswered = answered
        }
        SelfTest.trace.add("tis   current=\(id ?? "?") index=\(index.map(String.init) ?? "-")")
        onChange?()
    }

    /// 128 key codes x {plain, Shift, Caps Lock, Shift+Caps Lock} through UCKeyTranslate, and
    /// the dead keys: what each prints before a key it does not combine with, alone, and which
    /// keys it combines with ("'" and "e" give "é" on U.S. International).
    static func characterTable(_ data: CFData) -> (table: [UInt32], dead: [UInt16: DeadKey]) {
        var table = [UInt32](repeating: 0, count: KeyLayout.keyCount * KeyLayout.stateCount)
        var dead: [UInt16: DeadKey] = [:]
        guard let bytes = CFDataGetBytePtr(data) else { return (table, dead) }
        let keyboardType = UInt32(LMGetKbdType())
        bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            var chars = [UniChar](repeating: 0, count: 4)
            /// The UTF-16 units the key prints after `state`, which it updates.
            func translate(_ index: Int, _ state: inout UInt32) -> ArraySlice<UniChar>? {
                let key = index / KeyLayout.stateCount, modifierState = index % KeyLayout.stateCount
                // UCKeyTranslate takes (EventModifiers >> 8): shiftKey -> 2, alphaLock -> 4.
                let modifiers: UInt32 = (modifierState & 1 != 0 ? 2 : 0) | (modifierState & 2 != 0 ? 4 : 0)
                var length = 0
                let status = UCKeyTranslate(layout, UInt16(key), UInt16(kUCKeyActionDown), modifiers,
                                            keyboardType, OptionBits(0), &state, chars.count, &length, &chars)
                return status == noErr ? chars[0..<length] : nil
            }
            func printable(_ unit: UniChar) -> Bool {
                unit >= 0x20 && unit != 0x7F && !(0xD800...0xDFFF).contains(unit) && !(0xF700...0xF8FF).contains(unit)
            }
            var deadStates: [Int: UInt32] = [:]
            for index in 0..<table.count {
                var state: UInt32 = 0
                guard let units = translate(index, &state) else { continue }
                if state != 0 {
                    deadStates[index] = state
                } else if units.count == 1, printable(units.first!) {
                    table[index] = UInt32(units.first!)
                }
            }
            for (index, deadState) in deadStates {
                var state = deadState
                guard let alone = translate(Int(MacKey.space) * KeyLayout.stateCount, &state).map(Array.init),
                      alone.count == 1, printable(alone[0]) else { continue }
                var outputs: [(Int, [UniChar])] = []
                var prefixes: [UniChar: Int] = [:]
                for next in 0..<table.count where table[next] != 0 || deadStates[next] != nil {
                    var state = deadState
                    let units = translate(next, &state).map(Array.init) ?? []
                    outputs.append((next, units))
                    if units.count == 2, UInt32(units[1]) == table[next], printable(units[0]) { prefixes[units[0], default: 0] += 1 }
                }
                guard let prefix = prefixes.max(by: { $0.value < $1.value })?.key else { continue }
                var combining: Set<UInt16> = []
                for (next, units) in outputs where !(units.count == 2 && units[0] == prefix && UInt32(units[1]) == table[next]) {
                    combining.insert(UInt16(next))
                }
                dead[UInt16(index)] = DeadKey(prefix: UInt32(prefix), alone: UInt32(alone[0]), combining: combining)
            }
        }
        return (table, dead)
    }

    /// The layout of an installed input source, enabled or not: for tests.
    static func layout(id: String, language: Language) -> KeyLayout? {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let source = (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource])?.first,
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let (table, dead) = characterTable(Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue())
        return KeyLayout(id: id, language: language, table: table, dead: dead)
    }

    private func property<T>(_ source: TISInputSource, _ key: CFString) -> T? {
        guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? T
    }
}
