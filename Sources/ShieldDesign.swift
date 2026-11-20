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

/// ASCII particles spiral toward a shared center. A new particle fades in at the edge
/// as its predecessor vanishes into the center, so the field keeps falling inward.
final class ASCIITunnelView: NSView {
    private struct Particle {
        let angle: Double
        let edge: Double
        let offset: Double
        let duration: Double
        let brightness: Double
        let seed: UInt32
    }

    private static let loopDuration: TimeInterval = 18
    private static let frameInterval: TimeInterval = 1.0 / 20
    private static let font = CTFontCreateWithName("Menlo-Regular" as CFString, 10, nil)
    private static let glyphs: [CGGlyph] = {
        let characters = Array("..::--=+*#@".utf16)
        var glyphs = Array(repeating: CGGlyph(), count: characters.count)
        CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count)
        return glyphs
    }()
    private static let particles: [Particle] = (0..<1800).map { index in
        let seed = UInt32(index + 1) &* 2_654_435_761
        func fraction(_ salt: UInt32) -> Double {
            let value = hash(seed &+ salt &* 1_668_211)
            return Double(value >> 8) / 16_777_216
        }
        let arm = Double(index % 4) * 2 * .pi / 4
        let dispersed = index % 5 < 2
        let dispersion = (fraction(1) - fraction(2)) * (dispersed ? 4.5 : 0.44)
        let duration = fraction(3) < 0.32 ? 6.0 : 9.0
        return Particle(angle: arm + dispersion, edge: 0.88 + fraction(4) * 0.22,
            offset: duration * fraction(5), duration: duration,
            brightness: (dispersed ? 0.42 : 1) * (0.38 + fraction(6) * 0.62),
            seed: seed)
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
        animation.tolerance = 0.009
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

    private func point(for particle: Particle, progress: Double, extent: Double) -> CGPoint {
        let p = progress
        // The derivative of the radial drop grows throughout the fall. The
        // late angular turn gives the stream its tighter curl near the center.
        let drop = p * p * (0.36 + 0.64 * p)
        let radius = extent * (particle.edge * (1 - drop) + 0.065 * drop)
        let angle = particle.angle + 0.66 * p + 2.85 * p * p * p
        let x = cos(angle) * radius
        let y = sin(angle) * radius * 0.69
        return CGPoint(x: bounds.midX + x + y * 0.36, y: bounds.midY + y - x * 0.13)
    }

    private func screenFade(at point: CGPoint) -> Double {
        let quietRadius = hypot((point.x - bounds.midX) / min(bounds.width * 0.42, 270),
                                (point.y - bounds.midY) / min(bounds.height * 0.43, 249))
        let quiet = 0.038 + 0.962 * Self.smooth(0.45, 1.16, quietRadius)
        let edge = min(point.x, bounds.width - point.x, point.y, bounds.height - point.y)
        return quiet * Self.smooth(8, 78, edge)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, bounds.height > 0,
              let context = NSGraphicsContext.current?.cgContext else { return }
        let elapsed = previewTime ?? (window?.isVisible == true ? ProcessInfo.processInfo.systemUptime - birth : 0)
        let timeInLoop = elapsed.truncatingRemainder(dividingBy: Self.loopDuration)
        let extent = max(bounds.width * 0.66, bounds.height * 0.85)
        let dark = ShieldDesign.isDark(effectiveAppearance)
        let alpha = dark ? [0.08, 0.14, 0.21, 0.30, 0.42, 0.55, 0.66]
                         : [0.06, 0.11, 0.17, 0.24, 0.33, 0.43, 0.55]
        var glyphGroups = Array(repeating: [CGGlyph](), count: alpha.count)
        var positionGroups = Array(repeating: [CGPoint](), count: alpha.count)
        func add(_ glyph: CGGlyph, at point: CGPoint, intensity: Double) {
            guard intensity > 0.054 else { return }
            let band = min(alpha.count - 1, Int(intensity * Double(alpha.count)))
            glyphGroups[band].append(glyph)
            positionGroups[band].append(CGPoint(x: point.x.rounded() - 3, y: point.y.rounded() - 3))
        }
        for particle in Self.particles {
            let age = (timeInLoop + particle.offset).truncatingRemainder(dividingBy: particle.duration)
            let progress = age / particle.duration
            let point = point(for: particle, progress: progress, extent: extent)
            let envelope = Self.smooth(0, 0.14, progress) * (1 - Self.smooth(0.83, 1, progress))
            let glow = particle.brightness * envelope * (0.62 + 0.38 * progress)
            let intensity = glow * screenFade(at: point)
            guard intensity > 0.054 else { continue }

            let beat = UInt32(age * 2)
            let sample = Self.hash(particle.seed &+ beat &* 2_654_435_761)
            let glyph = Self.glyphs[Int(sample % UInt32(Self.glyphs.count))]
            add(glyph, at: point, intensity: intensity)
            // Past positions spread farther apart as the stream accelerates.
            if progress > 0.29, particle.seed % 3 == 0 {
                for step in 1...4 {
                    let lag = Double(step) * 0.042 / particle.duration
                    let trail = self.point(for: particle, progress: progress - lag, extent: extent)
                    let strength = (5 - Double(step)) * 0.125
                    add(Self.glyphs[step - 1], at: trail, intensity: glow * strength * screenFade(at: trail))
                }
            }
        }
        context.saveGState()
        let color = ShieldDesign.accent
        for band in alpha.indices where !glyphGroups[band].isEmpty {
            context.setFillColor(color.withAlphaComponent(alpha[band]).cgColor)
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
