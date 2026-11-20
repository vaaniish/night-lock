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
    var animation: ShieldAnimation {
        get { tunnel.animation }
        set { tunnel.animation = newValue }
    }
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
        let accent = AppPreferences.accent.resolvedColor(dark: dark)
        let edgeBase = dark ? NSColor(srgbRed: 0.042, green: 0.052, blue: 0.062, alpha: 1)
                            : NSColor(srgbRed: 0.948, green: 0.951, blue: 0.956, alpha: 1)
        let centerBase = dark ? NSColor(srgbRed: 0.073, green: 0.086, blue: 0.099, alpha: 1)
                              : NSColor(srgbRed: 0.988, green: 0.989, blue: 0.992, alpha: 1)
        let edge = edgeBase.blended(withFraction: dark ? 0.022 : 0.025, of: accent) ?? edgeBase
        let center = centerBase.blended(withFraction: dark ? 0.075 : 0.015, of: accent) ?? centerBase
        edge.setFill()
        dirtyRect.fill()
        NSGradient(starting: center, ending: edge)?.draw(fromCenter: NSPoint(x: bounds.midX, y: bounds.midY),
            radius: 0, toCenter: NSPoint(x: bounds.midX, y: bounds.midY),
            radius: max(bounds.width, bounds.height) * 0.54, options: [.drawsAfterEndingLocation])
    }
}

/// Layers of ASCII arcs converge and break into smaller marks near the center.
final class ASCIITunnelView: NSView {
    private struct Mark {
        let direction: CGVector
        let glyph: CGGlyph
        let fragment: CGGlyph
        let strength: Double
        let breakupAt: Double
        let drift: Double
    }

    private struct Layer {
        let font: CTFont
        let rings: [[Mark]]
        let travel: Double
        let offset: Double
        let intensity: Double
    }

    private struct GlyphBatch {
        var glyphs: [CGGlyph] = []
        var points: [CGPoint] = []
    }

    private static let loopDuration: TimeInterval = 18
    private static let frameInterval: TimeInterval = 1.0 / 24
    private static let quadrants: [CGVector] = [
        CGVector(dx: 1, dy: 1), CGVector(dx: -1, dy: 1),
        CGVector(dx: 1, dy: -1), CGVector(dx: -1, dy: -1)
    ]
    private static let layers: [Layer] = [
        makeLayer(size: 8, ringCount: 9, marksPerQuadrant: 56, seed: 27,
                  travel: 0.49, offset: 0.05, intensity: 0.49, characters: "....:::++*"),
        makeLayer(size: 11, ringCount: 8, marksPerQuadrant: 45, seed: 73,
                  travel: 0.58, offset: 0.02, intensity: 0.65, characters: "..::+**=/#@"),
        makeLayer(size: 17, ringCount: 7, marksPerQuadrant: 33, seed: 121,
                  travel: 0.65, offset: 0.08, intensity: 1, characters: "#++**=:/@@")
    ]
    private var birth = ProcessInfo.processInfo.systemUptime
    private var timer: Timer?
    private var tunnelTextScale: CGFloat = 0
    private var tunnelFonts: [CTFont] = []
    var previewTime: TimeInterval? { didSet { needsDisplay = true } }
    var animation: ShieldAnimation = .tunnel {
        didSet {
            guard oldValue != animation else { return }
            birth = ProcessInfo.processInfo.systemUptime
            needsDisplay = true
        }
    }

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

    private static func makeLayer(size: CGFloat, ringCount: Int, marksPerQuadrant: Int, seed: UInt32,
                                  travel: Double, offset: Double, intensity: Double, characters: String) -> Layer {
        let font = CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)
        let codes = Array((characters + ".:").utf16)
        var glyphs = Array(repeating: CGGlyph(), count: codes.count)
        CTFontGetGlyphsForCharacters(font, codes, &glyphs, codes.count)
        let characterCount = codes.count - 2
        let spacing = Double.pi / (2 * Double(marksPerQuadrant))
        let rings: [[Mark]] = (0..<ringCount).map { ring in
            (0..<marksPerQuadrant).map { index in
                let sample = hash((UInt32(ring * marksPerQuadrant + index + 1) &* 2_654_435_761) ^ seed)
                let jitter = Double(sample & 255) / 255 - 0.5
                let spread = Double((sample >> 8) & 255) / 255 - 0.5
                let angle = (Double(index) + 0.5 + jitter) * spacing
                let contour = 1 + 0.025 * cos(4 * angle) + 0.012 * cos(8 * angle)
                let radius = contour + spread * 0.065
                let arc = 0.66 + 0.34 * cos(6 * angle) * cos(Double(ring))
                let variation = Double(sample >> 24) / 255
                let mark = Int((sample >> 16) % UInt32(characterCount))
                let fragment = characterCount + Int(sample & 1)
                return Mark(direction: CGVector(dx: radius * cos(angle), dy: radius * sin(angle)),
                            glyph: glyphs[mark], fragment: glyphs[fragment],
                            strength: (0.50 + 0.50 * variation) * arc,
                            breakupAt: 0.47 + 0.17 * arc + 0.07 * variation, drift: spread * 0.085)
            }
        }
        return Layer(font: font, rings: rings, travel: travel, offset: offset, intensity: intensity)
    }

    private static func smooth(_ begin: Double, _ end: Double, _ value: Double) -> Double {
        let t = min(1, max(0, (value - begin) / (end - begin)))
        return t * t * (3 - 2 * t)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, bounds.height > 0,
              let context = NSGraphicsContext.current?.cgContext else { return }
        let elapsed = previewTime ?? (window?.isVisible == true ? ProcessInfo.processInfo.systemUptime - birth : 0)
        let dark = ShieldDesign.isDark(effectiveAppearance)
        if animation != .tunnel {
            ASCIIAnimations.draw(animation, elapsed: elapsed, in: bounds, dark: dark, context: context)
            return
        }
        let cycle = elapsed.truncatingRemainder(dividingBy: Self.loopDuration) / Self.loopDuration
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radiusX = bounds.width * 0.57
        let radiusY = bounds.height * 0.57
        let quietWidth = min(bounds.width * 0.42, 305)
        let quietHeight = min(bounds.height * 0.42, 290)
        let opacity = dark ? 0.64 : 0.48
        let bands = 24
        var batches = Array(repeating: GlyphBatch(), count: Self.layers.count * bands)
        let textScale = min(1.65, max(0.68, min(bounds.width, bounds.height) / 800))
        if textScale != tunnelTextScale {
            tunnelTextScale = textScale
            tunnelFonts = Self.layers.map {
                CTFontCreateCopyWithAttributes($0.font, CTFontGetSize($0.font) * textScale, nil, nil)
            }
        }
        let sizes = tunnelFonts.map(CTFontGetSize)
        func add(_ glyph: CGGlyph, x: CGFloat, y: CGFloat, light: Double, layer: Int) {
            let band = Int(light * Double(bands - 1))
            guard band > 0 else { return }
            let batch = layer * bands + band
            batches[batch].glyphs.append(glyph)
            batches[batch].points.append(CGPoint(x: x - 0.30 * sizes[layer], y: y - 0.32 * sizes[layer]))
        }
        for (layerIndex, layer) in Self.layers.enumerated() {
            for (ringIndex, ring) in layer.rings.enumerated() {
                let offset = layer.offset + Double(ringIndex) / Double(layer.rings.count)
                let progress = (cycle + offset).truncatingRemainder(dividingBy: 1)
                let shrink = 1 - layer.travel * progress
                let fade = Self.smooth(0, 0.12, progress) * (1 - Self.smooth(0.79, 1, progress))
                for mark in ring {
                    let breakup = Self.smooth(mark.breakupAt, mark.breakupAt + 0.21, progress)
                    let distance = shrink + breakup * mark.drift
                    let dx = mark.direction.dx * radiusX * distance
                    let dy = mark.direction.dy * radiusY * distance
                    let edge = min(bounds.width / 2 - dx, bounds.height / 2 - dy)
                    let quiet = hypot(dx / quietWidth, dy / quietHeight)
                    let mask = Self.smooth(0.88, 1.33, quiet) * Self.smooth(4, 52, edge)
                    let light = mark.strength * layer.intensity * fade * mask
                    for quadrant in Self.quadrants {
                        let x = center.x + quadrant.dx * dx
                        let y = center.y + quadrant.dy * dy
                        add(mark.glyph, x: x, y: y, light: light * (1 - breakup), layer: layerIndex)
                        add(mark.fragment, x: x, y: y, light: light * breakup * 0.68, layer: 0)
                    }
                }
            }
        }
        context.saveGState()
        let color = ShieldDesign.accent
        for (index, batch) in batches.enumerated() where !batch.glyphs.isEmpty {
            let alpha = opacity * Double(index % bands) / Double(bands - 1)
            context.setFillColor(color.withAlphaComponent(alpha).cgColor)
            CTFontDrawGlyphs(tunnelFonts[index / bands], batch.glyphs, batch.points, batch.glyphs.count, context)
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
