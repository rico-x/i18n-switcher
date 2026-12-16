import AppKit

/// Stylized flags drawn in code: the menu bar label and the app icon share them.
/// The icon is a rounded square split along the diagonal: the US flag in the upper-left half
/// (its canton sits in that corner), the Russian tricolour in the lower-right half.
enum Flags {
    enum Kind { case us, russia }

    static func kind(forLabel label: String) -> Kind? {
        switch label {
        case "EN": return .us
        case "RU": return .russia
        default: return nil
        }
    }

    // A little softer than the official colours, so the two flags sit well side by side.
    private static let usRed = NSColor(srgbRed: 0.78, green: 0.15, blue: 0.21, alpha: 1)
    private static let usBlue = NSColor(srgbRed: 0.17, green: 0.21, blue: 0.45, alpha: 1)
    private static let ruBlue = NSColor(srgbRed: 0.00, green: 0.32, blue: 0.71, alpha: 1)
    private static let ruRed = NSColor(srgbRed: 0.85, green: 0.17, blue: 0.14, alpha: 1)
    private static let white = NSColor(srgbRed: 0.98, green: 0.98, blue: 0.98, alpha: 1)

    // MARK: Flags

    /// Fills `rect` with the flag; the caller sets the clip.
    static func draw(_ kind: Kind, in rect: NSRect, stripes: Int = 7, stars: Bool) {
        switch kind {
        case .us: drawUS(in: rect, stripes: stripes, stars: stars)
        case .russia: drawRussia(in: rect)
        }
    }

    private static func drawUS(in rect: NSRect, stripes: Int, stars: Bool) {
        let stripe = rect.height / CGFloat(stripes)
        for index in 0..<stripes {
            // Red at the top and bottom, as on the real flag.
            (index.isMultiple(of: 2) ? usRed : white).setFill()
            NSRect(x: rect.minX, y: rect.maxY - stripe * CGFloat(index + 1), width: rect.width, height: stripe + 0.01).fill()
        }
        let cantonStripes = (stripes + 1) / 2
        let canton = NSRect(x: rect.minX, y: rect.maxY - stripe * CGFloat(cantonStripes),
                            width: rect.width * 0.42, height: stripe * CGFloat(cantonStripes))
        usBlue.setFill()
        canton.fill()
        guard stars else { return }
        // Three staggered rows: 3, 2, 3.
        white.setFill()
        let radius = min(canton.width / 6, canton.height / 4) * 0.62
        for row in 0..<3 {
            let columns: [CGFloat] = row == 1 ? [2, 4] : [1, 3, 5]
            let y = canton.maxY - canton.height * CGFloat(row + 1) / 4
            for column in columns {
                star(center: NSPoint(x: canton.minX + canton.width * column / 6, y: y), radius: radius).fill()
            }
        }
    }

    private static func drawRussia(in rect: NSRect) {
        let third = rect.height / 3
        for (index, color) in [ruRed, ruBlue, white].enumerated() {
            color.setFill()
            NSRect(x: rect.minX, y: rect.minY + third * CGFloat(index), width: rect.width, height: third + 0.01).fill()
        }
    }

    private static func star(center: NSPoint, radius: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        for point in 0..<10 {
            let angle = CGFloat.pi / 2 + CGFloat(point) * CGFloat.pi / 5
            let length = point.isMultiple(of: 2) ? radius : radius * 0.4
            let vertex = NSPoint(x: center.x + cos(angle) * length, y: center.y + sin(angle) * length)
            point == 0 ? path.move(to: vertex) : path.line(to: vertex)
        }
        path.close()
        return path
    }

    // MARK: Menu bar

    static let menuBarSize = NSSize(width: 19, height: 13)

    /// Flag of the current layout for the status item. Dimmed while correction is off.
    static func menuBarImage(_ kind: Kind, dimmed: Bool) -> NSImage {
        // The edge colour follows the light or dark menu bar, so the image is redrawn on every use.
        flagImage(kind, size: menuBarSize, dimmed: dimmed, edge: .labelColor, cached: false)
    }

    /// Rounded flag with a hairline edge that keeps the white stripes visible on light backgrounds.
    static func flagImage(_ kind: Kind, size: NSSize, dimmed: Bool = false, edge: NSColor, cached: Bool = true) -> NSImage {
        let image = NSImage(size: size, flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setAlpha(dimmed ? 0.4 : 1)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            drawFlag(kind, in: bounds, edge: edge)
            context.endTransparencyLayer()
            return true
        }
        if !cached { image.cacheMode = .never }
        image.accessibilityDescription = kind == .us ? "Английская раскладка" : "Русская раскладка"
        return image
    }

    private static func drawFlag(_ kind: Kind, in rect: NSRect, edge: NSColor) {
        let radius = max(2, rect.height * 0.19)
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        draw(kind, in: rect, stripes: 7, stars: false)
        NSGraphicsContext.restoreGraphicsState()
        edge.withAlphaComponent(0.3).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()
    }

    // MARK: Cursor indicator

    /// Indicator next to the mouse pointer: the flag (or the language code for a layout without one)
    /// and, while Caps Lock is on, a ⇪ tag after it.
    static func indicatorImage(label: String, height: CGFloat, capsLock: Bool) -> NSImage {
        let flagSize = NSSize(width: (height * 1.5).rounded(), height: height)
        let gap = (height * 0.15).rounded()
        let width = flagSize.width + (capsLock ? gap + height : 0)
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            let flagRect = NSRect(origin: .zero, size: flagSize)
            if let kind = kind(forLabel: label) {
                drawFlag(kind, in: flagRect, edge: .black)
            } else {
                drawTag(label, in: flagRect)
            }
            if capsLock {
                drawTag("⇪", in: NSRect(x: flagSize.width + gap, y: 0, width: height, height: height))
            }
            return true
        }
        image.accessibilityDescription = label + (capsLock ? ", Caps Lock" : "")
        return image
    }

    /// Dark rounded tag with white text: readable on any background, unlike translucent system icons.
    private static func drawTag(_ text: String, in rect: NSRect) {
        let radius = max(2, rect.height * 0.19)
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
        NSColor(white: 0.18, alpha: 0.92).setFill()
        shape.fill()
        // Edge for dark pages.
        NSColor(white: 1, alpha: 0.3).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()
        let font = NSFont.systemFont(ofSize: rect.height * 0.62, weight: .bold)
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
        let size = string.size()
        string.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }

    // MARK: Menu bar app icon

    /// The app icon for the status item (the "app icon" menu bar style).
    static func menuBarIcon(dimmed: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setAlpha(dimmed ? 0.4 : 1)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            drawIcon(side: bounds.width)
            context.endTransparencyLayer()
            return true
        }
        image.accessibilityDescription = "i18n-switcher"
        return image
    }

    // MARK: App icon

    /// The app icon at `pixels`×`pixels`, on the macOS icon grid (824 of 1024 with a shadow).
    static func iconBitmap(pixels: Int) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: pixels, height: pixels)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        drawIcon(side: CGFloat(pixels))
        NSGraphicsContext.restoreGraphicsState()
        return rep.retagging(with: .sRGB) ?? rep
    }

    private static func drawIcon(side: CGFloat) {
        let small = side <= 32
        let inset = small ? side * 0.06 : side * 100 / 1024
        let content = NSRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
            .offsetBy(dx: 0, dy: small ? 0 : side * 0.008)
        let radius = content.width * (small ? 0.2 : 0.225)
        let shape = NSBezierPath(roundedRect: content, xRadius: radius, yRadius: radius)

        if !small {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowOffset = NSSize(width: 0, height: -side * 0.012)
            shadow.shadowBlurRadius = side * 0.03
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
            shadow.set()
            usBlue.setFill()
            shape.fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        // Upper-left half: the US flag, its canton in the corner.
        NSGraphicsContext.saveGraphicsState()
        triangle(content.minX, content.minY, content.minX, content.maxY, content.maxX, content.maxY).addClip()
        draw(.us, in: content, stripes: side >= 128 ? 7 : 5, stars: side >= 64)
        NSGraphicsContext.restoreGraphicsState()
        // Lower-right half: the tricolour.
        NSGraphicsContext.saveGraphicsState()
        triangle(content.minX, content.minY, content.maxX, content.minY, content.maxX, content.maxY).addClip()
        draw(.russia, in: content, stars: false)
        NSGraphicsContext.restoreGraphicsState()

        // White seam along the diagonal; its soft shadow keeps it apart from the white stripes.
        let seam = NSBezierPath()
        seam.move(to: NSPoint(x: content.minX - radius, y: content.minY - radius))
        seam.line(to: NSPoint(x: content.maxX + radius, y: content.maxY + radius))
        seam.lineWidth = max(1, content.width * 0.03)
        NSGraphicsContext.saveGraphicsState()
        if !small {
            let shadow = NSShadow()
            shadow.shadowOffset = NSSize(width: side * 0.004, height: -side * 0.004)
            shadow.shadowBlurRadius = side * 0.012
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
            shadow.set()
        }
        white.setStroke()
        seam.stroke()
        NSGraphicsContext.restoreGraphicsState()

        // Soft light from the top and shade at the bottom.
        NSGradient(colorsAndLocations:
            (NSColor.white.withAlphaComponent(0.22), 0),
            (NSColor.white.withAlphaComponent(0), 0.45),
            (NSColor.black.withAlphaComponent(0), 0.6),
            (NSColor.black.withAlphaComponent(0.12), 1))?.draw(in: content, angle: -90)
        NSGraphicsContext.restoreGraphicsState()

        NSColor.black.withAlphaComponent(0.14).setStroke()
        shape.lineWidth = max(1, content.width * 0.008)
        shape.stroke()
    }

    private static func triangle(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat,
                                 _ x3: CGFloat, _ y3: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x1, y: y1))
        path.line(to: NSPoint(x: x2, y: y2))
        path.line(to: NSPoint(x: x3, y: y3))
        path.close()
        return path
    }

    // MARK: Files

    /// Writes AppIcon.iconset PNGs into `directory` (for `iconutil -c icns`).
    static func writeIconset(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
                let data = iconBitmap(pixels: points * scale).representation(using: .png, properties: [:])!
                try data.write(to: directory.appendingPathComponent(name))
            }
        }
    }

    /// Preview of the menu bar flags (normal and dimmed, light and dark bar) at 4×, for checking by eye.
    static func writeMenuBarPreview(to file: URL) throws {
        let scale: CGFloat = 4
        let cell = NSSize(width: 40, height: 24)
        let pixels = NSSize(width: cell.width * 4 * scale, height: cell.height * 2 * scale)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pixels.width), pixelsHigh: Int(pixels.height),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: cell.width * 4, height: cell.height * 2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        for (row, appearanceName) in [NSAppearance.Name.aqua, .darkAqua].enumerated() {
            let appearance = NSAppearance(named: appearanceName)!
            (row == 0 ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.16, alpha: 1)).setFill()
            NSRect(x: 0, y: cell.height * CGFloat(1 - row), width: cell.width * 4, height: cell.height).fill()
            appearance.performAsCurrentDrawingAppearance {
                for (column, (kind, dimmed)) in [(Kind.us, false), (.russia, false), (.us, true), (.russia, true)].enumerated() {
                    let origin = NSPoint(x: cell.width * CGFloat(column) + (cell.width - menuBarSize.width) / 2,
                                         y: cell.height * CGFloat(1 - row) + (cell.height - menuBarSize.height) / 2)
                    menuBarImage(kind, dimmed: dimmed).draw(in: NSRect(origin: origin, size: menuBarSize))
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try rep.representation(using: .png, properties: [:])!.write(to: file)
        try writeIndicatorPreview(to: file.deletingPathExtension().appendingPathExtension("indicator.png"))
    }

    /// Cursor indicators on a white and a dark page: EN, RU, EN with Caps Lock, another language, small.
    private static func writeIndicatorPreview(to file: URL) throws {
        let scale: CGFloat = 4
        let size = NSSize(width: 300, height: 60)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 30, width: size.width, height: 30).fill()
        NSColor(white: 0.12, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: size.width, height: 30).fill()
        let samples: [(String, CGFloat, Bool)] = [("EN", 16, false), ("RU", 16, false), ("EN", 16, true), ("DE", 16, false), ("RU", 12, false), ("EN", 12, true)]
        for row in 0..<2 {
            var x: CGFloat = 10
            for (label, height, caps) in samples {
                let image = indicatorImage(label: label, height: height, capsLock: caps)
                image.draw(in: NSRect(x: x, y: CGFloat(row) * 30 + (30 - height) / 2, width: image.size.width, height: height))
                x += image.size.width + 14
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try rep.representation(using: .png, properties: [:])!.write(to: file)
    }
}
