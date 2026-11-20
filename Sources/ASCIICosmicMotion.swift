import Foundation

enum ASCIICosmicMotion {
    private static let turn = 2 * Double.pi
    private static let waveGlyphs: [Character] = [".", ":", "-", "=", "+", "*"]

    static func radioWaves(_ phase: Double, in canvas: ASCIICanvas) {
        let progress = fraction(phase)
        let time = turn * progress
        let width = min(canvas.halfWidth * 0.94, 1.62)
        let height = min(canvas.halfHeight * 0.93, 1.12)
        let stepX = max(canvas.columnStep, width / 57)
        let stepY = max(canvas.rowStep, height / 29)
        let columns = Int(width / stepX)
        let rows = Int(height / stepY)

        for row in -rows...rows {
            let y = Double(row) * stepY
            let vertical = y / height
            for column in -columns...columns {
                let x = Double(column) * stepX
                let horizontal = x / width
                let radius = hypot(horizontal, vertical)
                guard radius > 0.12, radius < 1 else { continue }

                let angle = atan2(vertical, horizontal)
                let distortion = 0.037 * sin(4 * angle - time) + 0.014 * cos(6 * angle + time)
                let wave = 5.6 * radius * (1 + distortion) - 5 * progress
                let crestDistance = abs(wave - wave.rounded())
                guard crestDistance < 0.23 else { continue }

                let crest = 1 - smooth(0.025, 0.23, crestDistance)
                let aperture = smooth(0.12, 0.26, radius)
                let decay = 1 - smooth(0.68, 1.0, radius)
                let shimmer = 0.91 + 0.09 * cos(8 * angle + time + 11 * radius)
                let opacity = crest * aperture * decay * shimmer * (0.77 - 0.27 * radius)
                guard opacity > 0.022 else { continue }

                let density = min(waveGlyphs.count - 1, Int(crest * aperture * decay * 6))
                let ink: ASCIIInk
                if radius < 0.41 {
                    ink = .accent
                } else if cos(2 * angle + time) > 0.17 {
                    ink = .cyan
                } else {
                    ink = .blue
                }
                canvas.plot(x, y, waveGlyphs[density], opacity, ink)
            }
        }
    }

    private struct GalaxyPoint {
        let radius: Double
        let angle: Double
        let shift: Double
        let strength: Double
        let glyph: Character
        let ink: ASCIIInk
    }

    private static let galaxyPoints: [GalaxyPoint] = {
        var random = ParticleRandom(seed: 23)
        var points: [GalaxyPoint] = []
        for _ in 0..<510 {
            let radius = 0.08 + 0.87 * pow(random.next(), 0.84)
            let spread = random.next() + random.next() + random.next() - 1.5
            let angle = 0.24 + 4.7 * pow(radius, 0.81) + spread * (0.38 + 0.38 * (1 - radius))
            let brightness = random.next()
            let hue = random.next()
            let glyph: Character = brightness > 0.93 ? "+" : brightness > 0.59 ? ":" : "."
            let ink: ASCIIInk = hue > 0.93 ? .cream : hue > 0.59 ? .rose : hue > 0.30 ? .violet : .blue
            points.append(GalaxyPoint(radius: radius, angle: angle, shift: random.next() * turn,
                                      strength: 0.22 + 0.52 * brightness, glyph: glyph, ink: ink))
        }
        for _ in 0..<125 {
            let radius = 0.245 * pow(random.next(), 1.2)
            let brightness = random.next()
            let glyph: Character = brightness > 0.94 ? "*" : brightness > 0.68 ? "+" : ":"
            let ink: ASCIIInk = brightness > 0.67 ? .cream : brightness > 0.38 ? .gold : .rose
            points.append(GalaxyPoint(radius: radius, angle: random.next() * turn, shift: random.next() * turn,
                                      strength: 0.31 + 0.44 * brightness, glyph: glyph, ink: ink))
        }
        return points
    }()

    static func galaxy(_ phase: Double, in canvas: ASCIICanvas) {
        let time = turn * fraction(phase)
        let width = min(canvas.halfWidth * 0.93, 1.49)
        let height = min(canvas.halfHeight * 0.91, 1.07)
        let tilt = 0.30 + 0.13 * sin(time)
        let tiltCosine = cos(tilt)
        let tiltSine = sin(tilt)
        let foreshortening = 0.76 + 0.07 * cos(time)
        drawDust(time, strength: 0.82, in: canvas)

        for point in galaxyPoints {
            let radius = point.radius
            let angle = point.angle + time + 0.12 * (1 - radius) * sin(time)
            let horizontal = radius * cos(angle)
            let vertical = radius * sin(angle) * foreshortening
            let x = (horizontal * tiltCosine - vertical * tiltSine) * width
            let y = (horizontal * tiltSine + vertical * tiltCosine) * height
            let twinkle = 0.88 + 0.12 * cos(2 * time + point.shift)
            let falloff = 1 - 0.65 * smooth(0.58, 0.97, radius)
            let opacity = point.strength * falloff * twinkle
            plotPair(x, y, point.glyph, opacity, point.ink, in: canvas)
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
                        depthRange: 0.79 + 0.13 * random.next(), strength: 0.31 + 0.49 * brightness,
                        glyph: glyph, ink: ink, drawsTrail: brightness > 0.79)
        }
    }()

    static func starfield(_ phase: Double, in canvas: ASCIICanvas) {
        let progress = fraction(phase)
        let time = turn * progress
        drawDust(time, strength: 1, in: canvas)

        for star in stars {
            let age = fraction(star.offset + 2 * progress)
            let depth = 0.06 + star.depthRange * age * (0.36 + 0.64 * age)
            let directionX = star.directionX * canvas.halfWidth
            let directionY = star.directionY * canvas.halfHeight
            let x = directionX * depth
            let y = directionY * depth
            let fade = smooth(0.015, 0.22, age) * (1 - smooth(0.79, 0.995, age))
            let twinkle = 0.88 + 0.12 * cos(3 * time + star.offset * turn)
            let opacity = star.strength * fade * twinkle * (0.68 + 0.32 * depth)
            if star.drawsTrail && opacity > 0.04 {
                let trail = opacity * smooth(0.24, 0.72, depth) * 0.37
                if trail > 0.02 {
                    plotPair(directionX * (depth - 0.036), directionY * (depth - 0.036),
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
        return (0..<106).map { _ in
            Dust(x: 1.94 * random.next() - 0.97, y: 1.94 * random.next() - 0.97,
                 shift: random.next() * turn, strength: 0.065 + 0.17 * random.next(),
                 ink: random.next() > 0.46 ? .blue : .violet)
        }
    }()

    private static func drawDust(_ time: Double, strength: Double, in canvas: ASCIICanvas) {
        for point in dust {
            let opacity = point.strength * strength * (0.79 + 0.21 * cos(time + point.shift))
            plotPair(point.x * canvas.halfWidth, point.y * canvas.halfHeight,
                     ".", opacity, point.ink, in: canvas)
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
