import AppKit
import ImageIO
import UniformTypeIdentifiers
import I18NCore
import Testing
@testable import I18NSwitcher

/// Run only this test, explicitly. Never show a window, interact with the keyboard,
/// use the general clipboard, or render the user's actual lists.
struct DocumentationTests {
    private final class Background: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor(white: 0.94, alpha: 1).setFill()
            dirtyRect.fill()
        }
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["I18N_RENDER_DOCS"] == "1"))
    func renderPreviews() throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/images")
        let name = "i18n-switcher-tests.previews"
        let suite = try #require(UserDefaults(suiteName: name))
        suite.removePersistentDomain(forName: name)
        let oldWords = WordExceptions.defaults, oldRules = Exclusions.defaults
        defer {
            WordExceptions.defaults = oldWords
            Exclusions.defaults = oldRules
            suite.removePersistentDomain(forName: name)
        }
        suite.set(["git", "kubectl", "npm", "ssh"], forKey: "wordExceptions")
        suite.set(["helm", "terraform"], forKey: "learnedWords")
        suite.set(["com.apple.Terminal": "manual", "com.apple.Safari": "normal",
                   "com.apple.TextEdit": "normal"], forKey: "appRules")
        suite.set(["com.apple.Safari": "boundary"], forKey: "appTimings")
        suite.set([String](), forKey: "keycodeApps")
        WordExceptions.defaults = suite
        Exclusions.defaults = suite
        let words = WordsWindow(), rules = ExclusionsWindow()
        for (view, file) in [(words.prepare(), "words.png"), (rules.prepare(), "applications.png")] {
            view.window?.appearance = NSAppearance(named: .aqua)
            view.addSubview(Background(frame: view.bounds), positioned: .below, relativeTo: nil)
            view.layoutSubtreeIfNeeded()
            for label in view.subviews.compactMap({ $0 as? NSTextField }) where !label.isEditable {
                let needed = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.bounds.width,
                                                                   height: 1000)).height ?? 0
                #expect(needed <= label.bounds.height, "Clipped hint in \(file)")
            }
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: folder.appendingPathComponent(file))
        }

        let input = "ghbdtn"
        let output = Transforms.mapKeys(input, from: .fixtureUS, to: .fixtureRussianPC)
        let dest = try #require(CGImageDestinationCreateWithURL(folder.appendingPathComponent("demo.gif") as CFURL,
                                                                 UTType.gif.identifier as CFString, input.count + 3, nil))
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for frame in 0...(input.count + 2) {
            let done = frame > input.count + 1
            let space = frame == input.count + 1
            let text = done ? output : String(input.prefix(frame))
            let rect = NSRect(x: 0, y: 0, width: 720, height: 154)
            let image = NSImage(size: rect.size, flipped: false) { _ in
                NSColor(srgbRed: 0.075, green: 0.106, blue: 0.17, alpha: 1).setFill()
                rect.fill()
                let tint = done ? NSColor.systemMint : NSColor.systemOrange
                func label(_ value: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: NSColor) {
                    (value as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [
                        .font: NSFont.monospacedSystemFont(ofSize: size, weight: .medium), .foregroundColor: color])
                }
                label("i18n-switcher", 32, 104, 18, .lightGray)
                label(done ? "RU" : "EN", 650, 104, 20, tint)
                label(text + "│", 30, 30, 44, .white)
                if space { label("Space", 587, 40, 22, tint) }
                if done { label("✓", 645, 40, 24, tint) }
                return true
            }
            var bounds = rect
            let bitmap = try #require(image.cgImage(forProposedRect: &bounds, context: nil, hints: nil))
            let delay = done ? 2.0 : (space || frame == 0 ? 0.6 : 0.2)
            CGImageDestinationAddImage(dest, bitmap, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(dest))
    }
}
