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

/// Fixed ASCII cells with softly lit rings receding toward the center.
final class ASCIITunnelView: NSView {
    private struct Cell {
        let point: CGPoint
        let glyph: CGGlyph
        let phase: Double
        let strength: Double
    }

    private static let loopDuration: TimeInterval = 18
    private static let frameInterval: TimeInterval = 1.0 / 24
    private static let font = CTFontCreateWithName("Menlo-Regular" as CFString, 10, nil)
    private static let glyphs: [CGGlyph] = {
        let characters = Array("..::--=+*#@".utf16)
        var glyphs = Array(repeating: CGGlyph(), count: characters.count)
        CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count)
        return glyphs
    }()
    private let birth = ProcessInfo.processInfo.systemUptime
    private var timer: Timer?
    private var gridBounds = NSRect.zero
    private var cells = [Cell]()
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

    private func updateGrid() {
        guard gridBounds != bounds else { return }
        gridBounds = bounds
        cells.removeAll(keepingCapacity: true)
        let scale = min(bounds.width, bounds.height)
        let step = max(12, ceil(max(bounds.width, bounds.height) / 150))
        let inset = step / 2
        let quietWidth = min(bounds.width * 0.42, 305)
        let quietHeight = min(bounds.height * 0.42, 290)
        let edgeWidth = max(10, bounds.width * 0.11)
        let edgeHeight = max(22, min(145, bounds.height * 0.24))
        let depthScale = log(1.19)
        for (row, y) in stride(from: bounds.minY + inset, to: bounds.maxY - inset, by: step).enumerated() {
            for (column, x) in stride(from: bounds.minX + inset, to: bounds.maxX - inset, by: step).enumerated() {
                let dx = x - bounds.midX
                let dy = y - bounds.midY
                let clearCenter = Self.smooth(0.82, 1.36, hypot(dx / quietWidth, dy / quietHeight))
                let edgeX = Self.smooth(9, edgeWidth, min(x - bounds.minX, bounds.maxX - x))
                let edgeY = Self.smooth(21, edgeHeight, min(y - bounds.minY, bounds.maxY - y))
                let fade = clearCenter * edgeX * edgeY
                guard fade > 0.015 else { continue }

                let seed = Self.hash(UInt32(row + 1) &* 2_654_435_761 ^ UInt32(column + 1) &* 1_668_211)
                guard seed % 7 != 0 else { continue }
                let glyph = Self.glyphs[Int((seed >> 8) % UInt32(Self.glyphs.count))]
                let texture = 0.37 + 0.63 * Double(seed >> 24) / 255
                let u = dx - scale * 0.045
                let v = (dy - scale * 0.055) * 1.38
                let radius = max(1, hypot(u, v))
                let angle = atan2(v, u)
                let depth = log(radius / (scale * 0.18)) / depthScale + 0.10 * cos(3 * angle)
                cells.append(Cell(point: CGPoint(x: x - 3, y: y - 3), glyph: glyph,
                                  phase: 2 * .pi * depth, strength: fade * texture))
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, bounds.height > 0,
              let context = NSGraphicsContext.current?.cgContext else { return }
        updateGrid()
        let elapsed = previewTime ?? (window?.isVisible == true ? ProcessInfo.processInfo.systemUptime - birth : 0)
        let phase = 2 * .pi * elapsed.truncatingRemainder(dividingBy: Self.loopDuration) / Self.loopDuration
        let radialPhase = 3 * phase + 0.2 * sin(phase)
        let opacity = ShieldDesign.isDark(effectiveAppearance) ? 0.46 : 0.35
        let bands = 28
        var glyphGroups = Array(repeating: [CGGlyph](), count: bands + 1)
        var positionGroups = Array(repeating: [CGPoint](), count: bands + 1)
        for cell in cells {
            // Advance the light across stationary glyphs without turning the pattern.
            let wave = (1 + cos(cell.phase + radialPhase)) * 0.5
            let light = cell.strength * (0.13 + 0.87 * wave * wave)
            let band = min(bands, Int(light * Double(bands)))
            guard band > 0 else { continue }
            glyphGroups[band].append(cell.glyph)
            positionGroups[band].append(cell.point)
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
