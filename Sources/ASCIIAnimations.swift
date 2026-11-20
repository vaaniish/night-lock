import AppKit
import CoreText

enum ShieldAnimation: String, CaseIterable {
    case tunnel, radioWaves, starfield, jellyfish, plasma, earth

    var labelKey: String { "animation-\(rawValue)" }
}

enum ASCIIInk: Int, CaseIterable {
    case accent, violet, blue, cyan, green, cream, gold, rose, sand
}

struct ASCIICanvas {
    let halfWidth: Double
    let halfHeight: Double
    let columnStep: Double
    let rowStep: Double
    let plot: (Double, Double, Character, Double, ASCIIInk) -> Void
}

enum ASCIIAnimations {
    private struct Batch {
        var glyphs: [CGGlyph] = []
        var points: [CGPoint] = []
    }

    private static let fontSizes = 9...28
    private static let fonts = fontSizes.map { CTFontCreateWithName("Menlo-Regular" as CFString, CGFloat($0), nil) }
    private static let glyphs: [CGGlyph] = {
        let characters = (32...126).map(UInt16.init)
        var glyphs = Array(repeating: CGGlyph(), count: characters.count)
        CTFontGetGlyphsForCharacters(fonts[0], characters, &glyphs, characters.count)
        return glyphs
    }()
    static let duration: Double = 36

    static func draw(_ animation: ShieldAnimation, elapsed: Double, in bounds: CGRect, dark: Bool, context: CGContext) {
        let scale = min(bounds.width, bounds.height) / 2
        let halfWidth = bounds.width / (2 * scale)
        let halfHeight = bounds.height / (2 * scale)
        let size = min(fontSizes.upperBound, max(fontSizes.lowerBound, Int((scale * 0.0325).rounded())))
        let font = fonts[size - fontSizes.lowerBound]
        let pitch = Double(size) * max(1, halfWidth / 2.5, halfHeight / 2.5)
        let quietWidth = min(345, bounds.width * 0.43)
        let quietHeight = min(275, bounds.height * 0.39)
        let edgeInset = min(8, scale * 0.035)
        let edgeFade = min(44, scale * 0.13)
        let bands = 16
        var batches = Array(repeating: Batch(), count: ASCIIInk.allCases.count * bands)
        let canvas = ASCIICanvas(halfWidth: halfWidth, halfHeight: halfHeight,
                                 columnStep: 0.62 * pitch / scale, rowStep: 1.04 * pitch / scale) { x, y, glyph, opacity, ink in
            guard let ascii = glyph.asciiValue, (33...126).contains(ascii),
                  x.isFinite, y.isFinite, opacity.isFinite else { return }
            let edge = min(halfWidth - abs(x), halfHeight - abs(y)) * scale
            guard edge > edgeInset else { return }
            let center = min(1, hypot(x * scale / quietWidth, y * scale / quietHeight))
            let quiet = 0.34 + 0.66 * center * center * (3 - 2 * center)
            let alpha = min(1, max(0, opacity * quiet * min(1, (edge - edgeInset) / edgeFade)))
            let band = Int(alpha * Double(bands - 1))
            guard band > 0 else { return }
            let batch = ink.rawValue * bands + band
            batches[batch].glyphs.append(glyphs[Int(ascii) - 32])
            batches[batch].points.append(CGPoint(x: bounds.midX + x * scale - Double(size) * 0.30,
                                                y: bounds.midY + y * scale - Double(size) * 0.32))
        }
        let phase = elapsed.truncatingRemainder(dividingBy: duration) / duration
        switch animation {
        case .tunnel: return
        case .radioWaves: ASCIICosmicMotion.radioWaves(phase, in: canvas)
        case .starfield: ASCIICosmicMotion.starfield(phase, in: canvas)
        case .jellyfish: ASCIIOrganicMotion.jellyfish(phase, in: canvas)
        case .plasma: ASCIIOrganicMotion.plasma(phase, in: canvas)
        case .earth: ASCIIPlanetaryMotion.earth(phase, in: canvas)
        }
        let palette = colors(for: animation, dark: dark)
        context.saveGState()
        for (index, batch) in batches.enumerated() where !batch.glyphs.isEmpty {
            let alpha = (dark ? 0.90 : 0.76) * Double(index % bands) / Double(bands - 1)
            context.setFillColor(palette[index / bands].withAlphaComponent(alpha).cgColor)
            CTFontDrawGlyphs(font, batch.glyphs, batch.points, batch.glyphs.count, context)
        }
        context.restoreGState()
    }

    private struct Palette {
        let monochrome: [NSColor]
        let analogous: [NSColor]
        let earth: [NSColor]

        init(accent: InterfaceAccent, dark: Bool) {
            let base = accent.resolvedColor(dark: dark)
            monochrome = Array(repeating: base, count: ASCIIInk.allCases.count)
            analogous = ASCIIInk.allCases.map { ink in
                let shift: CGFloat
                let saturation: CGFloat
                let brightness: CGFloat
                switch ink {
                case .accent: return base
                case .violet: (shift, saturation, brightness) = (-0.09, 0.95, 0.90)
                case .blue: (shift, saturation, brightness) = (-0.06, 1.18, 0.85)
                case .cyan: (shift, saturation, brightness) = (0.05, 0.76, 1.04)
                case .green: (shift, saturation, brightness) = (0.09, 0.90, 0.90)
                case .cream: (shift, saturation, brightness) = (0.04, 0.33, 1.13)
                case .gold: (shift, saturation, brightness) = (0.075, 1.07, 1)
                case .rose: (shift, saturation, brightness) = (-0.035, 1.10, 1.04)
                case .sand: (shift, saturation, brightness) = (0.07, 0.66, 0.80)
                }
                let hue = (1 + base.hueComponent + shift).truncatingRemainder(dividingBy: 1)
                return NSColor(hue: hue, saturation: min(1, base.saturationComponent * saturation),
                               brightness: min(1, base.brightnessComponent * brightness), alpha: 1)
            }
            // Keep land, water, and lights readable while grading each toward the UI accent.
            earth = ASCIIInk.allCases.map { ink in
                let natural: (CGFloat, CGFloat, CGFloat)
                let blend: CGFloat
                switch ink {
                case .accent: return base
                case .blue: (natural, blend) = (dark ? (0.23, 0.49, 0.84) : (0.08, 0.29, 0.57), 0.43)
                case .cyan: (natural, blend) = (dark ? (0.39, 0.74, 0.88) : (0.10, 0.45, 0.58), 0.48)
                case .green: (natural, blend) = (dark ? (0.28, 0.60, 0.36) : (0.13, 0.40, 0.22), 0.38)
                case .sand: (natural, blend) = (dark ? (0.68, 0.49, 0.29) : (0.46, 0.29, 0.13), 0.51)
                case .gold: (natural, blend) = (dark ? (1.00, 0.79, 0.39) : (0.70, 0.39, 0.10), 0.48)
                case .cream: (natural, blend) = (dark ? (0.92, 0.93, 0.89) : (0.43, 0.46, 0.54), 0.46)
                case .violet, .rose: (natural, blend) = (dark ? (0.47, 0.45, 0.61) : (0.28, 0.25, 0.37), 0.66)
                }
                return NSColor(srgbRed: natural.0 * (1 - blend) + base.redComponent * blend,
                               green: natural.1 * (1 - blend) + base.greenComponent * blend,
                               blue: natural.2 * (1 - blend) + base.blueComponent * blend, alpha: 1)
            }
        }
    }

    private static let darkPalettes = Dictionary(uniqueKeysWithValues: InterfaceAccent.allCases.map {
        ($0, Palette(accent: $0, dark: true))
    })
    private static let lightPalettes = Dictionary(uniqueKeysWithValues: InterfaceAccent.allCases.map {
        ($0, Palette(accent: $0, dark: false))
    })

    private static func colors(for animation: ShieldAnimation, dark: Bool) -> [NSColor] {
        let palette = (dark ? darkPalettes : lightPalettes)[AppPreferences.accent]!
        switch animation {
        case .tunnel, .radioWaves, .starfield: return palette.monochrome
        case .jellyfish, .plasma: return palette.analogous
        case .earth: return palette.earth
        }
    }
}
