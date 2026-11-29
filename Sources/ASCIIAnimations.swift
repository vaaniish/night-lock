import AppKit
import CoreText

enum ShieldAnimation: String, CaseIterable {
    case radioWaves, jellyfish, plasma, earth

    var labelKey: String { "animation-\(rawValue)" }
}

enum ASCIIInk: Int, CaseIterable {
    case accent, violet, blue, cyan, green, cream, gold, rose, sand
    case solarGold, solarHighlight, blueStarlight
}

struct ASCIICanvas {
    let halfWidth: Double
    let halfHeight: Double
    let quietHalfWidth: Double
    let quietHalfHeight: Double
    let columnStep: Double
    let rowStep: Double
    let trace: (([CGPoint], Double, ASCIIInk) -> Void)?
    var glow: ((CGPoint, Double, Double, ASCIIInk) -> Void)? = nil
    var finePlot: ((Double, Double, Character, Double, ASCIIInk) -> Void)? = nil
    let plot: (Double, Double, Character, Double, ASCIIInk) -> Void
}

enum ASCIIAnimations {
    private struct Batch {
        var glyphs: [CGGlyph] = []
        var points: [CGPoint] = []
    }

    private static let fontSizes = 3...28
    private static let fonts = fontSizes.map { CTFontCreateWithName("Menlo-Regular" as CFString, CGFloat($0), nil) }
    private static let glyphs: [CGGlyph] = {
        let characters = (32...126).map(UInt16.init)
        var glyphs = Array(repeating: CGGlyph(), count: characters.count)
        CTFontGetGlyphsForCharacters(fonts[0], characters, &glyphs, characters.count)
        return glyphs
    }()
    static let duration: Double = 36

    static func draw(_ animation: ShieldAnimation, elapsed: Double, in bounds: CGRect,
                     quietRect: CGRect, controls: [CGRect], context: CGContext,
                     focusedPlanet: ASCIIPlanetaryMotion.Planet? = nil, focusProgress: Double = 1,
                     hoveredPlanet: ASCIIPlanetaryMotion.Planet? = nil, hoverStrength: Double = 0) {
        let scale = min(bounds.width, bounds.height) / 2
        guard scale > 0 else { return }
        let halfWidth = bounds.width / (2 * scale)
        let halfHeight = bounds.height / (2 * scale)
        let solar = animation == .earth
        let size = min(fontSizes.upperBound, max(solar ? 7 : 9,
                       Int((scale * (solar ? 0.021 : 0.0325)).rounded())))
        let font = fonts[size - fontSizes.lowerBound]
        let fineSize = max(fontSizes.lowerBound, Int((Double(size) * 0.63).rounded()))
        let fineFont = fonts[fineSize - fontSizes.lowerBound]
        let pitch = Double(size) * max(1, halfWidth / 2.5, halfHeight / 2.5)
        let padding = max(14, Double(size))
        let availableMargin = max(bounds.width - quietRect.width, bounds.height - quietRect.height) / 2 - padding
        let quietFade = max(18, min(80, scale * 0.20, availableMargin * 0.55))
        let protectedAreas = (solar ? [] : [quietRect] + controls).filter { !$0.isEmpty }.map {
            $0.insetBy(dx: -padding, dy: -padding)
        }
        let edgeInset = min(8, scale * 0.035)
        let edgeFade = min(44, scale * 0.13)
        let bands = 16
        let palette = colors(for: animation, accent: AppPreferences.accent)
        let groupSize = (solar ? ASCIIInk.allCases.count : 1) * bands
        var batches = Array(repeating: Batch(), count: groupSize * (solar ? 2 : 1))
        func pointInView(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: bounds.midX + x * scale, y: bounds.midY + y * scale)
        }
        func trace(_ points: [CGPoint], opacity: Double, ink: ASCIIInk) {
            guard points.count > 1 else { return }
            context.saveGState()
            context.beginPath()
            context.addLines(between: points.map { pointInView($0.x, $0.y) })
            context.setLineWidth(max(0.6, min(1.15, scale / 470)))
            context.setLineJoin(.round)
            context.setStrokeColor(palette[ink.rawValue].withAlphaComponent(opacity).cgColor)
            context.strokePath()
            context.restoreGState()
        }
        func glow(_ point: CGPoint, radius: Double, opacity: Double, ink: ASCIIInk) {
            let strength = min(1, max(0, opacity))
            let color = palette[ink.rawValue]
            let gradientColors = [strength, strength * 0.31, 0].map { color.withAlphaComponent($0).cgColor }
            guard radius > 0, let gradient = CGGradient(colorsSpace: nil, colors: gradientColors as CFArray,
                                                        locations: [0, 0.46, 1]) else { return }
            let center = pointInView(point.x, point.y)
            context.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                       endCenter: center, endRadius: radius * scale, options: [])
        }
        func plot(_ x: Double, _ y: Double, _ glyph: Character, _ opacity: Double, _ ink: ASCIIInk,
                  fine: Bool = false) {
            guard let ascii = glyph.asciiValue, (33...126).contains(ascii),
                  x.isFinite, y.isFinite, opacity.isFinite else { return }
            let edge = min(halfWidth - abs(x), halfHeight - abs(y)) * scale
            guard edge > edgeInset else { return }
            let point = pointInView(x, y)
            var nearest = quietFade
            for area in protectedAreas {
                let dx = max(0, area.minX - point.x, point.x - area.maxX)
                let dy = max(0, area.minY - point.y, point.y - area.maxY)
                if dx == 0 && dy == 0 { return }
                if dx < nearest && dy < nearest { nearest = min(nearest, hypot(dx, dy)) }
            }
            let fraction = nearest / quietFade
            let quiet = fraction * fraction * (3 - 2 * fraction)
            let edgeOfText = min(point.x - quietRect.minX, quietRect.maxX - point.x,
                                 point.y - quietRect.minY, quietRect.maxY - point.y)
            let centerGain = solar ? 1 - 0.22 * min(1, max(0, edgeOfText) / 26) : 1
            let alpha = min(1, max(0, opacity * quiet * centerGain * min(1, (edge - edgeInset) / edgeFade)))
            let band = Int(alpha * Double(bands - 1))
            guard band > 0 else { return }
            let inkIndex = solar ? ink.rawValue : ASCIIInk.accent.rawValue
            let batch = (fine ? groupSize : 0) + inkIndex * bands + band
            let glyphSize = Double(fine ? fineSize : size)
            batches[batch].glyphs.append(glyphs[Int(ascii) - 32])
            batches[batch].points.append(CGPoint(x: point.x - glyphSize * 0.30, y: point.y - glyphSize * 0.32))
        }
        let finePlot: ((Double, Double, Character, Double, ASCIIInk) -> Void)? = solar
            ? { plot($0, $1, $2, $3, $4, fine: true) } : nil
        let canvas = ASCIICanvas(halfWidth: halfWidth, halfHeight: halfHeight,
                                 quietHalfWidth: quietRect.isEmpty ? 0 : (quietRect.width / 2 + padding) / scale,
                                 quietHalfHeight: quietRect.isEmpty ? 0 : (quietRect.height / 2 + padding) / scale,
                                 columnStep: 0.62 * pitch / scale, rowStep: 1.04 * pitch / scale,
                                 trace: solar ? trace : nil, glow: solar ? glow : nil, finePlot: finePlot) {
            plot($0, $1, $2, $3, $4)
        }
        let phase = elapsed.truncatingRemainder(dividingBy: duration) / duration
        switch animation {
        case .radioWaves: ASCIICosmicMotion.radioWaves(phase, in: canvas)
        case .jellyfish: ASCIIOrganicMotion.jellyfish(phase, in: canvas)
        case .plasma: ASCIIOrganicMotion.plasma(phase, in: canvas)
        case .earth: ASCIIPlanetaryMotion.solarSystem(elapsed, in: canvas, focusedPlanet: focusedPlanet,
                            focusProgress: focusProgress, hoveredPlanet: hoveredPlanet, hoverStrength: hoverStrength)
        }
        context.saveGState()
        for (index, batch) in batches.enumerated() where !batch.glyphs.isEmpty {
            let alpha = 0.90 * Double(index % bands) / Double(bands - 1)
            context.setFillColor(palette[(index % groupSize) / bands].withAlphaComponent(alpha).cgColor)
            CTFontDrawGlyphs(index < groupSize ? font : fineFont, batch.glyphs, batch.points, batch.glyphs.count, context)
        }
        context.restoreGState()
    }

    private struct Palette {
        let monochrome: [NSColor]
        let solar: [NSColor]

        init(accent: InterfaceAccent) {
            let base = accent.color
            monochrome = Array(repeating: base, count: ASCIIInk.allCases.count)
            // Keep the bodies' surface colors and the stars' temperature readable across accents.
            solar = ASCIIInk.allCases.map { ink in
                let natural: (CGFloat, CGFloat, CGFloat)
                let blend: CGFloat
                switch ink {
                case .accent: return base
                case .blue: (natural, blend) = ((0.23, 0.49, 0.84), 0.16)
                case .cyan: (natural, blend) = ((0.39, 0.74, 0.88), 0.15)
                case .green: (natural, blend) = ((0.28, 0.60, 0.36), 0.13)
                case .sand: (natural, blend) = ((0.68, 0.49, 0.29), 0.13)
                case .gold: (natural, blend) = ((0.91, 0.74, 0.47), 0.12)
                case .cream: (natural, blend) = ((0.93, 0.92, 0.87), 0.10)
                case .rose: (natural, blend) = ((0.95, 0.53, 0.42), 0.12)
                case .violet: (natural, blend) = ((0.62, 0.52, 0.84), 0.17)
                case .solarGold: (natural, blend) = ((1.00, 0.80, 0.47), 0.09)
                case .solarHighlight: (natural, blend) = ((1.00, 0.94, 0.75), 0.08)
                case .blueStarlight: (natural, blend) = ((0.72, 0.84, 1.00), 0.13)
                }
                return NSColor(srgbRed: natural.0 * (1 - blend) + base.redComponent * blend,
                               green: natural.1 * (1 - blend) + base.greenComponent * blend,
                               blue: natural.2 * (1 - blend) + base.blueComponent * blend, alpha: 1)
            }
        }
    }

    private static let palettes = Dictionary(uniqueKeysWithValues: InterfaceAccent.allCases.map {
        ($0, Palette(accent: $0))
    })

    static func colors(for animation: ShieldAnimation, accent: InterfaceAccent) -> [NSColor] {
        let palette = palettes[accent]!
        return animation == .earth ? palette.solar : palette.monochrome
    }
}
