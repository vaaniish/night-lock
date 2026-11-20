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

    private struct Star {
        let directionX: Double
        let directionY: Double
        let offset: Double
        let depthRange: Double
        let strength: Double
        let glyph: Character
        let ink: ASCIIInk
        let drawsTrail: Bool
    }

    private static let stars: [Star] = {
        var random = ParticleRandom(seed: 79)
        return (0..<340).map { index in
            let angle = Double.pi * (Double(index) + random.next()) / 340
            let x = cos(angle)
            let y = sin(angle)
            let boundary = max(abs(x), abs(y))
            let brightness = random.next()
            let hue = random.next()
            let glyph: Character = brightness > 0.96 ? "*" : brightness > 0.82 ? "+" : brightness > 0.48 ? ":" : "."
            let ink: ASCIIInk = hue > 0.9 ? .gold : hue > 0.64 ? .cyan : hue > 0.29 ? .cream : .blue
            return Star(directionX: x / boundary, directionY: y / boundary, offset: random.next(),
                        depthRange: 0.80 + 0.10 * random.next(), strength: 0.31 + 0.49 * brightness,
                        glyph: glyph, ink: ink, drawsTrail: brightness > 0.79)
        }
    }()

    static func starfield(_ phase: Double, in canvas: ASCIICanvas) {
        let progress = fraction(phase)
        let time = turn * progress
        let width = canvas.halfWidth - 2 * canvas.columnStep
        let height = canvas.halfHeight - 1.4 * canvas.rowStep
        guard width > 0, height > 0 else { return }

        for point in dust {
            let opacity = point.strength * (0.88 + 0.12 * cos(time + point.shift))
            plotPair(point.x * width, point.y * height, ".", opacity, point.ink, in: canvas)
        }

        let trailLength = max(canvas.columnStep / width, canvas.rowStep / height)
        for star in stars {
            let age = fraction(star.offset + progress)
            let depth = 0.09 + star.depthRange * age
            let directionX = star.directionX * width
            let directionY = star.directionY * height
            let x = directionX * depth
            let y = directionY * depth
            let fade = smooth(0.015, 0.22, age) * (1 - smooth(0.85, 0.995, age))
            let twinkle = 0.91 + 0.09 * cos(2 * time + star.offset * turn)
            let opacity = star.strength * fade * twinkle * (0.68 + 0.32 * depth)
            if star.drawsTrail && depth > trailLength && opacity > 0.04 {
                let trail = opacity * smooth(0.24, 0.72, depth) * 0.37
                if trail > 0.02 {
                    plotPair(directionX * (depth - trailLength), directionY * (depth - trailLength),
                             ".", trail, star.ink, in: canvas)
                }
            }
            if opacity > 0.014 {
                plotPair(x, y, star.glyph, opacity, star.ink, in: canvas)
            }
        }
    }

    private struct Dust {
        let x: Double
        let y: Double
        let shift: Double
        let strength: Double
        let ink: ASCIIInk
    }

    private static let dust: [Dust] = {
        var random = ParticleRandom(seed: 163)
        let columns = 14
        let rows = 12
        return (0..<(columns * rows)).map { index in
            let x = (Double(index % columns) + random.next()) / Double(columns)
            let y = 2 * (Double(index / columns) + random.next()) / Double(rows) - 1
            return Dust(x: x, y: y, shift: random.next() * turn, strength: 0.13 + 0.22 * random.next(),
                        ink: random.next() > 0.46 ? .blue : .violet)
        }
    }()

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

    private struct ParticleRandom {
        private var state: UInt64

        init(seed: UInt64) {
            state = seed
        }

        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / 9_007_199_254_740_992
        }
    }
}
