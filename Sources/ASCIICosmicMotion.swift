import Foundation

enum ASCIICosmicMotion {
    private static let turn = 2 * Double.pi
    private static let waveGlyphs: [Character] = [".", ":", "-", "=", "+", "*"]

    static func radioWaves(_ phase: Double, in canvas: ASCIICanvas) {
        let progress = fraction(phase)
        let time = turn * progress
        let width = canvas.halfWidth - 2 * canvas.columnStep
        let height = canvas.halfHeight - 1.4 * canvas.rowStep
        guard width >= canvas.columnStep, height >= canvas.rowStep else { return }
        let columns = Int(min(54, width / canvas.columnStep))
        let rows = Int(min(27, height / canvas.rowStep))

        for row in 0...rows {
            let vertical = Double(row) / Double(rows)
            let y = vertical * height
            for column in 0...columns {
                let horizontal = Double(column) / Double(columns)
                let radius = hypot(horizontal, vertical)
                guard radius > 0.10 else { continue }

                let axisBalance = (horizontal * horizontal - vertical * vertical) / (radius * radius)
                let contour = radius * (0.97 + 0.05 * axisBalance * axisBalance)
                let wave = 5.6 * contour - 4 * progress
                let crestDistance = abs(wave - wave.rounded())
                guard crestDistance < 0.24 else { continue }

                let crest = 1 - smooth(0.025, 0.24, crestDistance)
                let aperture = smooth(0.10, 0.27, radius)
                let decay = 1 - 0.38 * smooth(0.63, 1.42, radius)
                let shimmer = 0.96 + 0.04 * cos(time + 14 * radius)
                let opacity = crest * aperture * decay * shimmer * 0.79
                guard opacity > 0.022 else { continue }

                let density = min(waveGlyphs.count - 1, Int(crest * aperture * decay * 6))
                let glyph = waveGlyphs[density]
                let ink: ASCIIInk = radius < 0.38 ? .accent : (axisBalance > 0.18 ? .cyan : .blue)
                let x = horizontal * width
                plotPair(x, y, glyph, opacity, ink, in: canvas)
                if column > 0 && row > 0 {
                    plotPair(-x, y, glyph, opacity, ink, in: canvas)
                }
            }
        }
    }

    private static func plotPair(_ x: Double, _ y: Double, _ glyph: Character, _ opacity: Double,
                                 _ ink: ASCIIInk, in canvas: ASCIICanvas) {
        canvas.plot(x, y, glyph, opacity, ink)
        canvas.plot(-x, -y, glyph, opacity, ink)
    }

    private static func fraction(_ value: Double) -> Double {
        value - floor(value)
    }

    private static func smooth(_ lower: Double, _ upper: Double, _ value: Double) -> Double {
        let progress = min(1, max(0, (value - lower) / (upper - lower)))
        return progress * progress * (3 - 2 * progress)
    }
}
