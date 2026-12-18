import AppKit

struct AppProfile: Codable, Equatable {
    var cursor: Bool?
    var layout: String?
}

struct Profiles: Codable, Equatable {
    var assigned: [String: String] = [:]
    var values: [String: AppProfile] = [:]

    func key(for id: String) -> String { assigned[id].map { "group." + $0 } ?? "app." + id }
    func profile(for id: String) -> AppProfile { values[key(for: id)] ?? AppProfile() }

    static var current: Profiles {
        get {
            guard let data = UserDefaults.standard.data(forKey: "profiles"),
                  let profiles = try? JSONDecoder().decode(Self.self, from: data) else { return Profiles() }
            return profiles
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "profiles") }
    }
}

extension AppDelegate {
    func populateProfile(_ menu: NSMenu, id: String, layouts: [(String, String)],
                         changed: @escaping () -> Void) {
        menu.removeAllItems()
        guard !id.isEmpty else { return }
        var profiles = Profiles.current
        let key = profiles.key(for: id)
        var profile = profiles.profile(for: id)
        func save() {
            profiles.values[key] = profile
            Profiles.current = profiles
            changed()
        }
        func assign(_ name: String?) {
            profiles.assigned[id] = name
            if let name, profiles.values["group." + name] == nil { profiles.values["group." + name] = profile }
            Profiles.current = profiles
            changed()
        }
        let groups = menu.group("Профиль — " + (profiles.assigned[id] ?? "Собственный"))
        groups.addItem(CommandItem("Собственный", checked: profiles.assigned[id] == nil) { assign(nil) })
        for group in profiles.values.keys.sorted() where group.hasPrefix("group.") {
            let name = String(group.dropFirst(6))
            groups.addItem(CommandItem(name, checked: key == group) { assign(name) })
        }
        groups.addItem(CommandItem("Создать общий профиль…") {
            let alert = NSAlert()
            alert.messageText = "Название нового профиля"
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.addButton(withTitle: "Создать")
            alert.addButton(withTitle: "Отмена")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 64, profiles.values["group." + name] == nil else {
                NSSound.beep()
                return
            }
            assign(name)
        })
        let cursor = menu.group("Флаг у курсора")
        for (label, option) in [("Как в общих настройках", nil), ("Показывать", true), ("Скрывать", false)] as [(String, Bool?)] {
            cursor.addItem(CommandItem(label, checked: profile.cursor == option) { profile.cursor = option; save() })
        }
        let language = menu.group("Раскладка при активации")
        language.addItem(CommandItem("По общей настройке", checked: profile.layout == nil) { profile.layout = nil; save() })
        for (source, name) in layouts {
            language.addItem(CommandItem(name, checked: profile.layout == source) { profile.layout = source; save() })
        }
    }
}
