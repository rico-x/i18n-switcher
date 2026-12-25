# i18n-switcher

[Русский](README.md) · [Download for macOS](https://github.com/rico-x/i18n-switcher/releases/latest) · [Compatibility](docs/COMPATIBILITY.md)

i18n-switcher corrects text typed with the wrong Russian or English keyboard layout. Type `ghbdtn` on an English keyboard to get **привет**, or `руддщ` on a Russian keyboard to get **hello**. It switches the active layout along with the text.

![Word correction on Space](docs/images/demo.gif)

The stable version is [2026.12.24](https://github.com/rico-x/i18n-switcher/releases/tag/v2026.12.24). The interface is in Russian. Features described here follow the source tree. Check the [changelog](CHANGELOG.md) for what has shipped.

## Install

1. On macOS 13 or later, enable both an English and a Russian keyboard layout.
2. Download the ZIP and its checksum from the same release. Verify the archive with `shasum -a 256 -c <checksum-file>` in the download directory.
3. Unzip and move the application to Applications. Releases are ad hoc signed. If macOS blocks launch, review the warning under System Settings → Privacy & Security. Only choose Open Anyway if you trust the download.
4. Grant Accessibility access in Privacy & Security. Look for EN or RU in the menu bar. Quit any other automatic layout switcher.

To update, quit the app and replace it in Applications. You may need to grant Accessibility access again. To uninstall, disable launch at login, quit, remove the app and revoke access.

## Default controls

| Gesture | Action |
| --- | --- |
| Space or Return | Correct a completed word. Early correction can also switch while you type. |
| Shift + Space | Skip correction at the boundary. |
| Double Shift or tap Option | Undo, fix a word, convert a selection or switch when there is nothing to fix. |
| Both Shift keys together | Toggle automatic correction. |
| Control + Option + C or T | Change the case of selected text or transliterate it. |
| Control + Option + V | Paste the clipboard as plain text, without fonts, colours or links. |
| Option-click the menu icon | Pause or resume. |

Use **Клавиши** to assign commands to gestures. A dedicated layout switch bypasses selection and clipboard checks. Single Shift assignments conflict with double Shift. The menu warns before changing them. For other installed layouts, choose a pair and assign the selection command. Its direction follows the active layout. Automatic detection remains limited to English and Russian.

The optional phrase command converts up to eight words typed last on one layout in the current line, from the keys pressed, right after the last word or after its spaces. It does not read the field, so it works in any app and in the sandbox. A word on another layout, a word with digits or symbols, and an English word that is no Russian word stop it. In terminals, options, paths and short commands typed on the Russian layout are converted with the phrase (`ды -дф` → `ls -la`). Pressed right after double Shift or Option converted the last word, it converts the words before it. Pressing it again or double Shift restores the text. The pause menu offers 5, 15 or 60 minutes and resuming when the foreground application changes.

## Per-app controls

Terminals, code editors, games and remote desktop clients default to manual correction. Use **Исключения** to control each app, defer correction until a word boundary, or send physical key codes to a remote desktop. Named profiles can share cursor flags, starting layouts, learning preferences and exceptions. Global, profile and app-specific word lists apply together.

![Application rules](docs/images/applications.png)

## Privacy and troubleshooting

Typing is processed locally. The app makes no network requests. The Releases menu item opens the project page in your default browser. Updates are manual.

The app can read selected text via Accessibility or temporarily use the clipboard when the selection is unknown. A concurrent clipboard change can interrupt conversion. Plain-text paste keeps every clipboard format in memory, leaves only the text for one Command + V and puts the formats back half a second after the text is first read, no sooner than one second and no later than five seconds after Command + V, unless something new was copied meanwhile. Each rapid repeat restarts the timer. If the temporary text has already been read, the formats return five seconds after the last paste. Once the formats are back, the app discards any pending Command + V it sent for that paste. A click, a key such as Tab or another application before Command + V arrives cancels the paste and puts the formats back at once. If you changed the assignments in an earlier version, Control + Option + V stays unassigned: assign it in **Клавиши** or restore the default commands. For word recovery after Right or End, the app requests up to 64 UTF-16 units before the caret and one after it within 15 seconds of typing in the same field. Secure input prevents normal operation.

Undone corrections can become plain-text exceptions. Turn off learning and clear the relevant lists to avoid retaining these words. **Настройки и диагностика** contains a diagnostic summary and settings transfer. Exported JSON and automatic backups before import contain exclusions and learned words. Keep them private. Import the backup file shown after import to restore the previous settings.

For a local build with Swift 6.2 and Xcode 26, run `swift test` and `REVIEW=1 ./scripts/build-app.sh` from the repository root. See the [developer guide](docs/DEVELOPMENT.md), [contribution guide](CONTRIBUTING.md) and [security reporting instructions](SECURITY.md).

Code is [MIT licensed](LICENSE). Dictionary data is [CC BY-SA 4.0](Resources/dict/NOTICE.md).
