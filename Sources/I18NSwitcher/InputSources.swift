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
        let status = TISSelectInputSource(entry.source)
        metrics.appendSample(monotonicNow() &- switchRequestedAt, to: \.switchCalls)
        metrics.update { $0.switchCallCount += 1 }
        guard status == noErr else {
            switchRequestedAt = 0
            return false
        }
        return true
    }

    func select(language: Language) {
        if let entry = entries.first(where: { $0.layout.language == language }) {
            select(id: entry.id)
        }
    }

    @objc private func selectionChanged() {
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
            let table = Self.characterTable(data as! CFData)
            let name: String = property(source, kTISPropertyLocalizedName) ?? id
            entries.append(Entry(id: id, name: name, source: source,
                                 layout: KeyLayout(id: id, language: language, table: table)))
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
        shared.update {
            $0.current = index
            $0.systemCurrent = index
            $0.systemVersion += 1
        }
        SelfTest.trace.add("tis   current=\(id ?? "?") index=\(index.map(String.init) ?? "-")")
        onChange?()
    }

    /// 128 key codes x {plain, Shift, Caps Lock, Shift+Caps Lock} through UCKeyTranslate.
    private static func characterTable(_ data: CFData) -> [UInt32] {
        var table = [UInt32](repeating: 0, count: KeyLayout.keyCount * KeyLayout.stateCount)
        guard let bytes = CFDataGetBytePtr(data) else { return table }
        let keyboardType = UInt32(LMGetKbdType())
        var chars = [UniChar](repeating: 0, count: 4)
        bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            for key in 0..<KeyLayout.keyCount {
                for state in 0..<KeyLayout.stateCount {
                    // UCKeyTranslate takes (EventModifiers >> 8): shiftKey -> 2, alphaLock -> 4.
                    let modifiers: UInt32 = (state & 1 != 0 ? 2 : 0) | (state & 2 != 0 ? 4 : 0)
                    var deadKeyState: UInt32 = 0
                    var length = 0
                    let status = UCKeyTranslate(layout, UInt16(key), UInt16(kUCKeyActionDown), modifiers,
                                                keyboardType, OptionBits(0), &deadKeyState, chars.count,
                                                &length, &chars)
                    guard status == noErr, deadKeyState == 0, length == 1,
                          chars[0] >= 0x20, chars[0] != 0x7F, !(0xD800...0xDFFF).contains(chars[0]),
                          !(0xF700...0xF8FF).contains(chars[0]) else { continue }
                    table[key * KeyLayout.stateCount + state] = UInt32(chars[0])
                }
            }
        }
        return table
    }

    private func property<T>(_ source: TISInputSource, _ key: CFString) -> T? {
        guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? T
    }
}
