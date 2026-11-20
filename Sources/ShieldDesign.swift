import AppKit
import CoreText

enum ShieldDesign {
    static var accent: NSColor { AppPreferences.accent.color }

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func remaining(until deadline: Double?, now: Double) -> String {
        guard let deadline, deadline.isFinite, now.isFinite else { return "––:––:––" }
        let seconds = Int(min(ceil(max(0, deadline - now)), 359_999))
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}

/// Native button tracking and accessibility, with the same styling in both windows.
final class NightActionButton: NSButton {
    var emphasized = false { didSet { needsDisplay = true } }
    private var hoverArea: NSTrackingArea?
    private var hovered = false
    private let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)

    override var intrinsicContentSize: NSSize {
        let size = (title as NSString).size(withAttributes: [.font: titleFont])
        return NSSize(width: ceil(size.width) + 32, height: 36)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp,
                                                       .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let dark = ShieldDesign.isDark(effectiveAppearance)
        let active = isEnabled && (hovered || isHighlighted)
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let outline = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
        let color = ShieldDesign.accent
        let fill = emphasized && isEnabled ? color.withAlphaComponent(active ? 0.88 : 1)
            : color.withAlphaComponent(active ? 0.15 : 0.055)
        fill.setFill()
        outline.fill()
        if !emphasized || !isEnabled {
            color.withAlphaComponent(active ? 0.52 : 0.22).setStroke()
            outline.stroke()
        }
        let foreground = emphasized && isEnabled
            ? (dark ? NSColor(srgbRed: 0.04, green: 0.12, blue: 0.09, alpha: 1) : .white)
            : (isEnabled ? NSColor.labelColor : NSColor.disabledControlTextColor)
        let attributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: foreground]
        let text = title as NSString
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributes)
    }
}

final class ShieldBackdrop: NSView {
    let tunnel = ASCIITunnelView()
    override var isOpaque: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        tunnel.frame = bounds
        tunnel.autoresizingMask = [.width, .height]
        addSubview(tunnel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let dark = ShieldDesign.isDark(effectiveAppearance)
        let edge = dark ? NSColor(srgbRed: 0.046, green: 0.060, blue: 0.065, alpha: 1)
                        : NSColor(srgbRed: 0.934, green: 0.949, blue: 0.939, alpha: 1)
        let center = dark ? NSColor(srgbRed: 0.098, green: 0.161, blue: 0.147, alpha: 1)
                          : NSColor(srgbRed: 0.986, green: 0.992, blue: 0.983, alpha: 1)
        edge.setFill()
        dirtyRect.fill()
        NSGradient(starting: center, ending: edge)?.draw(fromCenter: NSPoint(x: bounds.midX, y: bounds.midY),
            radius: 0, toCenter: NSPoint(x: bounds.midX, y: bounds.midY),
            radius: max(bounds.width, bounds.height) * 0.54, options: [.drawsAfterEndingLocation])
    }
}

/// ASCII rings shrink toward the center and fade before returning to the edge.
final class ASCIITunnelView: NSView {
    private struct Mark {
        let direction: CGVector
        let glyph: CGGlyph
        let strength: Double
    }

    private static let loopDuration: TimeInterval = 18
    private static let frameInterval: TimeInterval = 1.0 / 24
    private static let ringCount = 8
    private static let marksPerRing = 360
    private static let font = CTFontCreateWithName("Menlo-Regular" as CFString, 10, nil)
    private static let glyphs: [CGGlyph] = {
        let characters = Array("..::--=+*#@".utf16)
        var glyphs = Array(repeating: CGGlyph(), count: characters.count)
        CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count)
        return glyphs
    }()
    private static let marks: [Mark] = (0..<(ringCount * marksPerRing)).map { index in
        let seed = hash(UInt32(index + 1) &* 2_654_435_761)
        let spacing = 2 * Double.pi / Double(marksPerRing)
        let jitter = (Double(seed & 255) / 255 - 0.5) * spacing
        let angle = Double(index % marksPerRing) * spacing + jitter
        let contour = 1 + 0.025 * cos(3 * angle) + 0.012 * sin(5 * angle)
        let thickness = 0.042 * (Double((seed >> 8) & 255) / 255 - 0.5)
        let radius = contour + thickness
        let glyph = glyphs[Int((seed >> 16) % UInt32(glyphs.count))]
        let strength = 0.28 + 0.72 * Double(seed >> 24) / 255
        return Mark(direction: CGVector(dx: radius * cos(angle), dy: radius * sin(angle)),
                    glyph: glyph, strength: strength)
    }
    private let birth = ProcessInfo.processInfo.systemUptime
    private var timer: Timer?
    var previewTime: TimeInterval? { didSet { needsDisplay = true } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        let animation = Timer(timeInterval: Self.frameInterval, repeats: true) { [weak self] _ in
            guard let self, self.previewTime == nil, self.window?.isVisible == true else { return }
            self.needsDisplay = true
        }
        animation.tolerance = 0.008
        RunLoop.main.add(animation, forMode: .common)
        timer = animation
        needsDisplay = true
    }

    deinit { timer?.invalidate() }

    private static func hash(_ seed: UInt32) -> UInt32 {
        let mixed = (seed ^ (seed >> 16)) &* 2_246_822_519
        return mixed ^ (mixed >> 13)
    }

    private static func smooth(_ begin: Double, _ end: Double, _ value: Double) -> Double {
        let t = min(1, max(0, (value - begin) / (end - begin)))
        return t * t * (3 - 2 * t)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, bounds.height > 0,
              let context = NSGraphicsContext.current?.cgContext else { return }
        let elapsed = previewTime ?? (window?.isVisible == true ? ProcessInfo.processInfo.systemUptime - birth : 0)
        let cycle = elapsed.truncatingRemainder(dividingBy: Self.loopDuration) / Self.loopDuration
        let scale = min(bounds.width, bounds.height)
        let center = CGPoint(x: bounds.midX + scale * 0.045, y: bounds.midY + scale * 0.055)
        let radiusX = bounds.width * 0.56
        let radiusY = min(bounds.height * 0.63, radiusX * 0.73)
        let quietWidth = min(bounds.width * 0.42, 305)
        let quietHeight = min(bounds.height * 0.42, 290)
        let opacity = ShieldDesign.isDark(effectiveAppearance) ? 0.38 : 0.32
        let bands = 24
        var glyphGroups = Array(repeating: [CGGlyph](), count: bands + 1)
        var positionGroups = Array(repeating: [CGPoint](), count: bands + 1)
        for ring in 0..<Self.ringCount {
            let progress = (cycle + Double(ring) / Double(Self.ringCount)).truncatingRemainder(dividingBy: 1)
            let shrink = 1 - 0.60 * progress
            let fade = Self.smooth(0, 0.16, progress) * (1 - Self.smooth(0.74, 1, progress))
            let start = ring * Self.marksPerRing
            for mark in Self.marks[start..<(start + Self.marksPerRing)] {
                let x = center.x + mark.direction.dx * radiusX * shrink
                let y = center.y + mark.direction.dy * radiusY * shrink
                let quiet = hypot((x - bounds.midX) / quietWidth, (y - bounds.midY) / quietHeight)
                let edge = min(x - bounds.minX, bounds.maxX - x, y - bounds.minY, bounds.maxY - y)
                let light = mark.strength * fade * Self.smooth(0.82, 1.30, quiet) * Self.smooth(10, 84, edge)
                let band = Int(light * Double(bands))
                guard band > 0 else { continue }
                glyphGroups[band].append(mark.glyph)
                positionGroups[band].append(CGPoint(x: x - 3, y: y - 3))
            }
        }
        context.saveGState()
        let color = ShieldDesign.accent
        for band in 1...bands where !glyphGroups[band].isEmpty {
            context.setFillColor(color.withAlphaComponent(opacity * Double(band) / Double(bands)).cgColor)
            CTFontDrawGlyphs(Self.font, glyphGroups[band], positionGroups[band], glyphGroups[band].count, context)
        }
        context.restoreGState()
    }
}

final class ShieldCodeDisplay: NSView {
    var digits = "" {
        didSet {
            setAccessibilityValue("\(digits.count) / 6")
            needsDisplay = true
        }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 294, height: 48) }

    override func draw(_ dirtyRect: NSRect) {
        let entered = Array(digits)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 25, weight: .medium)
        for index in 0..<6 {
            let rect = NSRect(x: bounds.midX - 147 + CGFloat(index) * 50, y: 1, width: 44, height: 46)
            let box = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
            let current = index == entered.count
            let color = current ? ShieldDesign.accent : NSColor.labelColor
            color.withAlphaComponent(current ? 0.10 : 0.045).setFill()
            box.fill()
            color.withAlphaComponent(current ? 0.68 : 0.16).setStroke()
            box.stroke()
            if index < entered.count {
                let value = String(entered[index]) as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
                let size = value.size(withAttributes: attributes)
                value.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
            } else {
                color.withAlphaComponent(current ? 0.80 : 0.26).setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.midX - 2, y: rect.midY - 2, width: 4, height: 4)).fill()
            }
        }
    }
}
