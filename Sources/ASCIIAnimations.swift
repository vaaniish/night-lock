import AppKit
import CoreText

enum ShieldAnimation: String, CaseIterable {
    case tunnel, radioWaves, galaxy, starfield, jellyfish, plasma, blackHole, planet, earth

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

    private static let font = CTFontCreateWithName("Menlo-Regular" as CFString, 13, nil)
    private static let glyphs: [CGGlyph] = {
        let characters = (32...126).map(UInt16.init)
        var glyphs = Array(repeating: CGGlyph(), count: characters.count)
        CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count)
        return glyphs
    }()
    static let duration: Double = 36

    static func draw(_ animation: ShieldAnimation, elapsed: Double, in bounds: CGRect, dark: Bool, context: CGContext) {
        let scale = min(bounds.width, bounds.height) / 2
        let halfWidth = bounds.width / (2 * scale)
        let halfHeight = bounds.height / (2 * scale)
        let pitch = max(1, bounds.width / 1700, bounds.height / 1100)
        let bands = 16
        var batches = Array(repeating: Batch(), count: ASCIIInk.allCases.count * bands)
        let canvas = ASCIICanvas(halfWidth: halfWidth, halfHeight: halfHeight,
                                 columnStep: 8 * pitch / scale, rowStep: 13.5 * pitch / scale) { x, y, glyph, opacity, ink in
            guard let ascii = glyph.asciiValue, (33...126).contains(ascii),
                  x.isFinite, y.isFinite, opacity.isFinite else { return }
            let edge = min(halfWidth - abs(x), halfHeight - abs(y)) * scale
            guard edge > 8 else { return }
            let center = min(1, hypot(x * scale / 345, y * scale / 275))
            let quiet = 0.34 + 0.66 * center * center * (3 - 2 * center)
            let alpha = min(1, max(0, opacity * quiet * min(1, (edge - 8) / 44)))
            let band = Int(alpha * Double(bands - 1))
            guard band > 0 else { return }
            let batch = ink.rawValue * bands + band
            batches[batch].glyphs.append(glyphs[Int(ascii) - 32])
            batches[batch].points.append(CGPoint(x: bounds.midX + x * scale - 3.9,
                                                y: bounds.midY + y * scale - 4.2))
        }
        let phase = elapsed.truncatingRemainder(dividingBy: duration) / duration
        switch animation {
        case .tunnel: return
        case .radioWaves: ASCIICosmicMotion.radioWaves(phase, in: canvas)
        case .galaxy: ASCIICosmicMotion.galaxy(phase, in: canvas)
        case .starfield: ASCIICosmicMotion.starfield(phase, in: canvas)
        case .jellyfish: ASCIIOrganicMotion.jellyfish(phase, in: canvas)
        case .plasma: ASCIIOrganicMotion.plasma(phase, in: canvas)
        case .blackHole: ASCIIPlanetaryMotion.blackHole(phase, in: canvas)
        case .planet: ASCIIPlanetaryMotion.planet(phase, in: canvas)
        case .earth: ASCIIPlanetaryMotion.earth(phase, in: canvas)
        }
        let palette = colors(dark: dark)
        context.saveGState()
        for (index, batch) in batches.enumerated() where !batch.glyphs.isEmpty {
            let alpha = (dark ? 0.90 : 0.76) * Double(index % bands) / Double(bands - 1)
            context.setFillColor(palette[index / bands].withAlphaComponent(alpha).cgColor)
            CTFontDrawGlyphs(font, batch.glyphs, batch.points, batch.glyphs.count, context)
        }
        context.restoreGState()
    }

    private static func colors(dark: Bool) -> [NSColor] {
        let components: [(CGFloat, CGFloat, CGFloat)] = dark
            ? [(0.72, 0.55, 1), (0.34, 0.64, 1), (0.42, 0.92, 0.97), (0.34, 0.76, 0.49),
               (0.91, 0.92, 0.97), (1, 0.75, 0.32), (1, 0.49, 0.68), (0.70, 0.54, 0.31)]
            : [(0.40, 0.19, 0.69), (0.11, 0.32, 0.70), (0.05, 0.45, 0.57), (0.11, 0.45, 0.26),
               (0.40, 0.43, 0.53), (0.66, 0.34, 0.08), (0.63, 0.19, 0.38), (0.50, 0.30, 0.16)]
        return [ShieldDesign.accent] + components.map {
            NSColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: 1)
        }
    }
}
