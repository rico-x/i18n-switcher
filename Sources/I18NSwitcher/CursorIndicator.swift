import AppKit

/// The flag of the current layout next to the mouse pointer while it is over text (an I-beam).
/// Main thread only.
///
/// Cost: while the flag is hidden and the mouse is still, nothing runs. Mouse moves are watched by a
/// passive NSEvent monitor (not the keyboard tap, so key latency is untouched); the cursor shape is
/// read at most every 50 ms. While the flag is shown a 150 ms timer notices typing, Caps Lock and a
/// cursor change without a mouse move.
final class CursorIndicator {
    struct Options: Equatable {
        var enabled = true
        var small = false
        var hideWhileTyping = false
        /// Hide the flag over read-only text that Accessibility reports (selectable text of a page is
        /// an I-beam too); apps that report nothing keep it.
        var editableOnly = false
    }

    private let panel: NSPanel
    private let imageView = NSImageView()
    private var options = Options(enabled: false)
    private var monitors: [Any] = []
    private var timer: Timer?
    private var label = "··"
    private var capsLock = false
    private var lastCheck: CFTimeInterval = 0
    private var checkPending = false
    /// Typing or scrolling hid the flag: it stays hidden until the mouse moves or the layout changes.
    private var hiddenUntilMove = false
    private var shownAt: CFTimeInterval = 0
    /// Size of the pointer relative to the standard one (Accessibility → Display → Pointer size).
    private var pointerScale: CGFloat = 1
    private var screenFrame = NSRect.zero
    private let references: [(aspect: CGFloat, hotX: CGFloat, hotY: CGFloat, height: CGFloat)]
    private let systemWide = AXUIElementCreateSystemWide()

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 24, height: 16),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.level = .screenSaver
        // Every Space, over full-screen apps, never in the window cycle.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle, .transient]
        imageView.imageScaling = .scaleNone
        panel.contentView = imageView
        // The I-beam shapes the system uses, by proportions: they hold at any pointer size.
        references = [NSCursor.iBeam, NSCursor.iBeamCursorForVerticalLayout].map { cursor in
            let size = cursor.image.size
            return (size.width / size.height, cursor.hotSpot.x / size.width, cursor.hotSpot.y / size.height, size.height)
        }
        AXUIElementSetMessagingTimeout(systemWide, 0.05)
    }

    func apply(_ options: Options) {
        guard options != self.options else { return }
        let wasEnabled = self.options.enabled
        self.options = options
        if options.enabled != wasEnabled {
            options.enabled ? startMonitors() : stopMonitors()
        }
        refreshImage()
        options.enabled ? check() : hide()
    }

    /// The layout changed: new flag, and shown again even if typing hid it.
    func setLabel(_ label: String) {
        guard label != self.label else { return }
        self.label = label
        refreshImage()
        guard options.enabled else { return }
        hiddenUntilMove = false
        shownAt = CACurrentMediaTime()
        check()
    }

    /// `--ax-probe`: roles under the pointer and the decision of "not over page text".
    func axProbe() -> String {
        let mouse = NSEvent.mouseLocation
        let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
        var element: AXUIElement?
        let status = AXUIElementCopyElementAtPosition(systemWide, Float(mouse.x), Float(mainHeight - mouse.y), &element)
        var chain: [String] = []
        var current = element
        for _ in 0..<6 {
            guard let item = current else { break }
            var role: AnyObject?, parent: AnyObject?
            AXUIElementCopyAttributeValue(item, kAXRoleAttribute as CFString, &role)
            chain.append(role as? String ?? "?")
            AXUIElementCopyAttributeValue(item, kAXParentAttribute as CFString, &parent)
            current = parent.map { $0 as! AXUIElement }
        }
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        return "\(app) trusted=\(AXIsProcessTrusted()) status=\(status.rawValue) chain=\(chain.joined(separator: " < ")) show=\(editableUnderPointer())"
    }

    /// One line of state for `--indicator-demo`.
    func debugState() -> String {
        let cursor = NSCursor.currentSystem
        let size = cursor?.image.size ?? .zero
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        let iBeam = cursor.map(isIBeam) ?? false
        return "\(app) cursor=\(cursor == nil ? "nil" : "\(size.width)x\(size.height)@\(cursor!.hotSpot.x),\(cursor!.hotSpot.y)") "
            + "iBeam=\(iBeam) hiddenUntilMove=\(hiddenUntilMove) visible=\(panel.isVisible) onScreen=\(panel.isOnActiveSpace) "
            + "frame=\(NSStringFromRect(panel.frame)) mouse=\(NSStringFromPoint(NSEvent.mouseLocation)) monitors=\(monitors.count)"
    }

    /// For the self-test: the standard cursors are told apart, the flag follows the layout.
    func selfCheck() -> (iBeam: Bool, arrow: Bool, hand: Bool, label: String) {
        let saved = pointerScale
        defer { pointerScale = saved }
        return (isIBeam(.iBeam), isIBeam(.arrow), isIBeam(.pointingHand), label)
    }

    private var forcedForTest = false
    private var savedForTest = Options()

    /// Self-test of "hide while typing": shows the flag as if the pointer were over text.
    func beginTypingTest() -> Bool {
        savedForTest = options
        options.enabled = true
        options.hideWhileTyping = true
        forcedForTest = true
        hiddenUntilMove = false
        check()
        return panel.isVisible
    }

    /// Ends the test; true if typing hid the flag.
    func endTypingTest() -> Bool {
        let hidden = !panel.isVisible
        forcedForTest = false
        options = savedForTest
        hiddenUntilMove = false
        check()
        return hidden
    }

    // MARK: Events

    private func startMonitors() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handle($0) }) {
            monitors.append(global)
        }
        // Global monitors do not see events sent to this app's own windows.
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handle($0); return $0 }) {
            monitors.append(local)
        }
    }

    private func stopMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    private func handle(_ event: NSEvent) {
        if event.type == .scrollWheel {
            // The text under a still pointer moves: hide the flag until the mouse moves.
            if event.phase == .began || event.phase == [] && event.momentumPhase == [] {
                hiddenUntilMove = true
                hide()
            }
            return
        }
        hiddenUntilMove = false
        if panel.isVisible { place() }
        scheduleCheck()
    }

    /// Reads the cursor at most every 50 ms, with a trailing check after the last move.
    private func scheduleCheck() {
        let now = CACurrentMediaTime()
        let wait = 0.05 - (now - lastCheck)
        if wait <= 0 {
            check()
        } else if !checkPending {
            checkPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                self?.checkPending = false
                self?.check()
            }
        }
    }

    private func check() {
        lastCheck = CACurrentMediaTime()
        guard options.enabled, !hiddenUntilMove, overText() else {
            hide()
            return
        }
        show()
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        if options.hideWhileTyping {
            // A key pressed after the flag appeared hides it until the mouse moves.
            let sinceKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
            if sinceKey < now - shownAt {
                hiddenUntilMove = true
                hide()
                return
            }
        }
        let caps = Self.capsLockOn()
        if caps != capsLock {
            capsLock = caps
            refreshImage()
        }
        // The pointer can leave text without moving: a window closed or another app came forward.
        if now - lastCheck > 0.1 { check() }
    }

    // MARK: Detection

    private func overText() -> Bool {
        if forcedForTest { return true }
        guard let cursor = NSCursor.currentSystem, isIBeam(cursor) else { return false }
        return !options.editableOnly || FocusProbe.disabled || editableUnderPointer()
    }

    private func isIBeam(_ cursor: NSCursor) -> Bool {
        let size = cursor.image.size
        guard size.height > 0, size.width > 0 else { return false }
        let aspect = size.width / size.height
        let hotX = cursor.hotSpot.x / size.width, hotY = cursor.hotSpot.y / size.height
        for reference in references where abs(aspect - reference.aspect) < 0.04
            && abs(hotX - reference.hotX) < 0.08 && abs(hotY - reference.hotY) < 0.08 {
            pointerScale = max(1, size.height / reference.height)
            return true
        }
        // Apps draw their own I-beams (Sublime Text: white on dark schemes). Their shape is read
        // from the picture once per cursor kind; the answer is cached by size and hot spot.
        let key = "\(size.width)x\(size.height)@\(cursor.hotSpot.x),\(cursor.hotSpot.y)/\(cursor.image.representations.count)"
        let decision: Bool
        if let cached = shapes[key] {
            decision = cached
        } else {
            decision = Self.looksLikeIBeam(cursor)
            shapes[key] = decision
            noteCursor(cursor, key: key, iBeam: decision)
        }
        if decision { pointerScale = max(1, size.height / 18) }
        return decision
    }

    private var shapes: [String: Bool] = [:]

    /// Opaque outline of the cursor picture: a tall, narrow shape with the hot spot in its middle and
    /// flat bars at the top and bottom (or a plain thin line). Arrows (hot spot in a corner), the
    /// up-down resize cursor (pointed ends), hands and crosshairs (square) do not pass.
    static func looksLikeIBeam(_ cursor: NSCursor) -> Bool {
        let size = cursor.image.size
        guard size.width >= 3, size.height >= 8, size.width <= 128, size.height <= 128 else { return false }
        let scale: CGFloat = 2
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        var rect = NSRect(origin: .zero, size: size)
        guard let image = cursor.image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
        else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        // Row 0 of the buffer is the top of the picture, as the hot spot counts.
        func rowSpan(_ y: Int) -> (Int, Int)? {
            var first = -1, last = -1
            for x in 0..<width where data[y * width + x] > 96 {
                if first < 0 { first = x }
                last = x
            }
            return first < 0 ? nil : (first, last)
        }
        var top = -1, bottom = -1, left = width, right = -1
        for y in 0..<height {
            guard let (first, last) = rowSpan(y) else { continue }
            if top < 0 { top = y }
            bottom = y
            left = min(left, first)
            right = max(right, last)
        }
        guard top >= 0 else { return false }
        let boxWidth = CGFloat(right - left + 1), boxHeight = CGFloat(bottom - top + 1)
        guard boxHeight >= 8 * scale, boxWidth / boxHeight <= 0.6 else { return false }
        let hotX = (cursor.hotSpot.x * scale - CGFloat(left)) / boxWidth
        let hotY = (cursor.hotSpot.y * scale - CGFloat(top)) / boxHeight
        guard (0.15...0.85).contains(hotX), (0.25...0.75).contains(hotY) else { return false }
        // A plain thin line is an I-beam too.
        if boxWidth <= 3 * scale { return true }
        func spanWidth(_ y: Int) -> CGFloat { rowSpan(y).map { CGFloat($0.1 - $0.0 + 1) } ?? 0 }
        let serif = max(spanWidth(top), spanWidth(top + 1)), foot = max(spanWidth(bottom), spanWidth(bottom - 1))
        // The narrowest row of the middle half: the system I-beam has a crossbar in the very middle.
        let quarter = (bottom - top) / 4
        let stem = (top + quarter...bottom - quarter).map(spanWidth).filter { $0 > 0 }.min() ?? boxWidth
        return serif >= boxWidth * 0.6 && foot >= boxWidth * 0.6 && stem <= boxWidth * 0.5
    }

    /// `--cursor-check`: the shape test over the standard cursors and drawn I-beams like apps make.
    static func printShapeCheck(extra: [String] = []) {
        var cursors: [(String, NSCursor, Bool)] = [
            ("iBeam", .iBeam, true), ("arrow", .arrow, false), ("pointingHand", .pointingHand, false),
            ("openHand", .openHand, false), ("closedHand", .closedHand, false), ("crosshair", .crosshair, false),
            ("resizeUpDown", .resizeUpDown, false), ("resizeLeftRight", .resizeLeftRight, false),
            ("resizeUp", .resizeUp, false), ("resizeDown", .resizeDown, false), ("operationNotAllowed", .operationNotAllowed, false),
            ("dragCopy", .dragCopy, false), ("dragLink", .dragLink, false), ("contextualMenu", .contextualMenu, false),
            ("disappearingItem", .disappearingItem, false),
        ]
        // Drawn I-beams: white with a dark edge, plain line, padded square canvas.
        func drawn(_ canvas: NSSize, beam: NSRect, serif: CGFloat, hot: NSPoint) -> NSCursor {
            let image = NSImage(size: canvas, flipped: true) { _ in
                let path = NSBezierPath()
                path.move(to: NSPoint(x: beam.midX, y: beam.minY)); path.line(to: NSPoint(x: beam.midX, y: beam.maxY))
                if serif > 0 {
                    path.move(to: NSPoint(x: beam.midX - serif, y: beam.minY)); path.line(to: NSPoint(x: beam.midX + serif, y: beam.minY))
                    path.move(to: NSPoint(x: beam.midX - serif, y: beam.maxY)); path.line(to: NSPoint(x: beam.midX + serif, y: beam.maxY))
                }
                NSColor.black.setStroke(); path.lineWidth = 3; path.stroke()
                NSColor.white.setStroke(); path.lineWidth = 1.2; path.stroke()
                return true
            }
            return NSCursor(image: image, hotSpot: hot)
        }
        cursors.append(("drawn 7x16", drawn(NSSize(width: 9, height: 18), beam: NSRect(x: 1, y: 1.5, width: 7, height: 15), serif: 3, hot: NSPoint(x: 4.5, y: 9)), true))
        cursors.append(("drawn 32x32", drawn(NSSize(width: 32, height: 32), beam: NSRect(x: 12, y: 6, width: 8, height: 20), serif: 3.5, hot: NSPoint(x: 16, y: 16)), true))
        cursors.append(("drawn line", drawn(NSSize(width: 6, height: 20), beam: NSRect(x: 1, y: 1, width: 4, height: 18), serif: 0, hot: NSPoint(x: 3, y: 10)), true))
        // Extra pictures as path:x,y (hot spot in points), expected to be I-beams.
        for argument in extra {
            let parts = argument.split(separator: ":")
            guard parts.count == 2, let image = NSImage(contentsOfFile: String(parts[0])) else { continue }
            let hot = parts[1].split(separator: ",").compactMap { Double($0) }
            guard hot.count == 2 else { continue }
            cursors.append((String(parts[0].split(separator: "/").last ?? ""), NSCursor(image: image, hotSpot: NSPoint(x: hot[0], y: hot[1])), true))
        }
        var failures = 0
        for (name, cursor, expected) in cursors {
            let result = looksLikeIBeam(cursor)
            if result != expected { failures += 1 }
            print("\(result == expected ? "OK  " : "FAIL") \(name): \(cursor.image.size) hot \(cursor.hotSpot) → \(result ? "I-beam" : "нет")")
        }
        print(failures == 0 ? "ИТОГ: OK" : "ИТОГ: ошибок \(failures)")
    }

    // MARK: Diagnostics

    /// Cursor kinds met that are not the system I-beam: app, size, hot spot, decision. For the
    /// statistics report; the pictures go to ~/Library/Logs/i18n-switcher/cursors.
    private(set) var seenCursors: [String] = []

    private func noteCursor(_ cursor: NSCursor, key: String, iBeam: Bool) {
        guard seenCursors.count < 30 else { return }
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        seenCursors.append("\(app): \(key) → \(iBeam ? "I-beam" : "нет")")
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/i18n-switcher/cursors")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let tiff = cursor.image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            let name = key.replacingOccurrences(of: "/", with: "_") + (iBeam ? "-ibeam" : "") + ".png"
            try? png.write(to: directory.appendingPathComponent(name))
        }
    }

    private static let editableRoles: Set<String> = [
        kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String, "AXSearchField",
    ]
    /// Text that can be selected but not typed into: page text, labels, headings, links.
    private static let readOnlyTextRoles: Set<String> = [
        kAXStaticTextRole as String, "AXHeading", "AXLink",
    ]
    private static let containerRoles: Set<String> = [kAXWindowRole as String, kAXApplicationRole as String]

    /// False only when Accessibility shows read-only text under the pointer. Apps that tell nothing
    /// (Sublime Text, editors drawn on their own) keep the flag: there the I-beam is all we know.
    private func editableUnderPointer() -> Bool {
        let mouse = NSEvent.mouseLocation
        guard let mainHeight = NSScreen.screens.first?.frame.maxY else { return true }
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(mouse.x), Float(mainHeight - mouse.y), &element) == .success,
              var current = element else { return true }
        for _ in 0..<6 {
            var role: AnyObject?
            let known = AXUIElementCopyAttributeValue(current, kAXRoleAttribute as CFString, &role) == .success
            let name = known ? role as? String ?? "" : ""
            if Self.editableRoles.contains(name) { return true }
            // WebKit and Chromium mark text inside contenteditable with its editable ancestor.
            var ancestor: AnyObject?
            if AXUIElementCopyAttributeValue(current, "AXEditableAncestor" as CFString, &ancestor) == .success, ancestor != nil {
                return true
            }
            if Self.readOnlyTextRoles.contains(name) { return false }
            if Self.containerRoles.contains(name) { return true }
            var parent: AnyObject?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success,
                  let next = parent, CFGetTypeID(next) == AXUIElementGetTypeID() else { return true }
            current = next as! AXUIElement
        }
        return true
    }

    private static func capsLockOn() -> Bool {
        CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
    }

    // MARK: Panel

    private func refreshImage() {
        let image = Flags.indicatorImage(label: label, height: options.small ? 12 : 16, capsLock: capsLock)
        imageView.image = image
        var frame = panel.frame
        frame.size = image.size
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    private func show() {
        place()
        guard !panel.isVisible else { return }
        let caps = Self.capsLockOn()
        if caps != capsLock {
            capsLock = caps
            refreshImage()
        }
        panel.orderFrontRegardless()
        shownAt = CACurrentMediaTime()
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.15, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func hide() {
        timer?.invalidate()
        timer = nil
        if panel.isVisible { panel.orderOut(nil) }
    }

    /// Below and to the right of the I-beam; flipped to the other side at a screen edge.
    private func place() {
        let mouse = NSEvent.mouseLocation
        if !NSMouseInRect(mouse, screenFrame, false) {
            screenFrame = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }?.frame ?? .zero
        }
        let size = panel.frame.size
        let dx = 6 * pointerScale, dy = 3 * pointerScale
        var origin = NSPoint(x: mouse.x + dx, y: mouse.y - dy - size.height)
        if origin.x + size.width > screenFrame.maxX { origin.x = mouse.x - dx - size.width }
        if origin.y < screenFrame.minY { origin.y = mouse.y + dy }
        panel.setFrameOrigin(NSPoint(x: origin.x.rounded(), y: origin.y.rounded()))
    }
}
