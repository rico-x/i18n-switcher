import AppKit
import UniformTypeIdentifiers
import I18NCore

enum UserTools {
    static func message(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    static func export(_ data: Data, name: String, type: UTType) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name
        if type == .json { panel.message = "Файл содержит списки приложений и слова-исключения в открытом виде." }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try data.write(to: url, options: .atomic) }
        catch { message("Ошибка записи", error.localizedDescription) }
    }

    static func importSettings() -> Bool {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            let resource = try url.resourceValues(forKeys: [.fileSizeKey])
            guard let size = resource.fileSize, size <= 8_388_608 else { throw CocoaError(.fileReadTooLarge) }
            let archive = try SettingsArchive.parse(Data(contentsOf: url))
            let alert = NSAlert()
            alert.messageText = "Заменить настройки и словари исключений?"
            alert.informativeText = "Импортируйте только доверенный файл. Сохранится резервная копия текущих настроек. Системные разрешения и настройка входа останутся прежними."
            alert.addButton(withTitle: "Импортировать")
            alert.addButton(withTitle: "Отмена")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
            let backup = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
                .appendingPathComponent("i18n-switcher/Backups")
            try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let file = backup.appendingPathComponent(UUID().uuidString + ".json")
            let previous = try JSONEncoder().encode(SettingsArchive(.standard))
            _ = try SettingsArchive.parse(previous)
            try previous.write(to: file, options: .atomic)
            try archive.apply(to: .standard)
            message("Настройки импортированы", "Для отката импортируйте копию из \(file.path)")
            return true
        } catch { message("Импорт отменён", error.localizedDescription); return false }
    }

    static let releases = URL(string: "https://github.com/rico-x/i18n-switcher/releases")!
}
