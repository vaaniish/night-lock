import Foundation

enum ASCIIOrganicMotion {
    private struct Point {
        let x: Double
        let y: Double
    }

    private struct Medusa {
        let side: Double
        let elevation: Double
        let size: Double
        let beatCount: Double
        let beatOffset: Double
        let bell: ASCIIInk
        let shadow: ASCIIInk
        let gleam: ASCIIInk
    }

    private static let medusae = [
        Medusa(side: -1, elevation: 0.04, size: 0.59, beatCount: 5, beatOffset: 2.1,
               bell: .rose, shadow: .violet, gleam: .rose),
        Medusa(side: 1, elevation: 0.16, size: 0.62, beatCount: 5, beatOffset: 4.4,
               bell: .cyan, shadow: .blue, gleam: .cyan),
        Medusa(side: 0, elevation: 0.24, size: 1, beatCount: 6, beatOffset: 0.8,
               bell: .cyan, shadow: .violet, gleam: .cream)
    ]
    private static let suspendedInks: [ASCIIInk] = [.blue, .violet, .cyan]
    private static let plasmaRamp = Array(".,:;~=+*#%@")
    private static let plasmaInks: [ASCIIInk] = [.blue, .violet, .rose, .gold, .cyan]
    private static let orderedDither = [
        0.0, 8.0, 2.0, 10.0,
        12.0, 4.0, 14.0, 6.0,
        3.0, 11.0, 1.0, 9.0,
        15.0, 7.0, 13.0, 5.0
    ]

    static func jellyfish(_ phase: Double, in canvas: ASCIICanvas) {
        let turn = angle(for: phase)
        suspendedParticles(turn, in: canvas)
        for medusa in medusae {
            draw(medusa, turn: turn, in: canvas)
        }
    }

    private static func draw(_ medusa: Medusa, turn: Double, in canvas: ASCIICanvas) {
        let size = medusa.size
        let trailPhase = turn + medusa.beatOffset
        let beat = medusa.beatCount * turn + medusa.beatOffset
        let contraction = 0.5 + 0.5 * cos(beat)
        let width = size * (0.43 - 0.059 * contraction)
        let height = size * (0.255 + 0.059 * contraction)
        let sideDistance = min(0.64 * canvas.halfWidth, 1.40)
        let x = sideDistance * medusa.side + (0.035 + 0.017 * size) * sin(trailPhase)
        let y = medusa.elevation + 0.061 * cos(trailPhase) + size * 0.018 * sin(beat)
        let tilt = size * 0.095 * sin(trailPhase + 0.7) - medusa.side * 0.11
        let cosine = cos(tilt)
        let sine = sin(tilt)
        let strength = 0.71 + 0.29 * size

        func point(_ localX: Double, _ localY: Double) -> Point {
            Point(x: x + localX * cosine - localY * sine,
                  y: y + localX * sine + localY * cosine)
        }

        func rim(_ span: Double) -> Double {
            let depth = sqrt(max(0, 1 - span * span))
            let scallop = cos(5 * .pi * span + 0.32 * sin(beat))
            return -size * depth * (0.058 + 0.014 * scallop)
        }

        // Contraction radiates down the filaments with a growing delay.
        let tendrilSteps = steps(0.67 * size / canvas.rowStep, limit: 43)
        for lane in -4...4 {
            let span = Double(lane) / 4
            let root = 0.88 * span
            let lag = Double(lane) * 0.61
            let length = size * (0.59 + 0.086 * cos(lag))
            trace(tendrilSteps, in: canvas, curve: { depth in
                let wave = beat - 7.2 * depth + lag
                let current = 0.033 * sin(trailPhase + 2.1 * depth)
                    + 0.056 * sin(wave) + 0.021 * sin(2 * wave + depth)
                let localX = width * root * (1 - 0.22 * depth) + size * depth * current
                let localY = rim(root) - length * depth + size * 0.026 * depth * sin(wave)
                return point(localX, localY)
            }, ink: lane.isMultiple(of: 2) ? medusa.shadow : medusa.bell) { depth, glyph in
                let fade = 1 - smooth(0.47, 1, depth)
                let light = 0.75 + 0.25 * cos(11 * depth - beat + lag)
                return (depth > 0.84 ? "." : glyph, strength * fade * light * 0.80)
            }
        }

        let armSteps = steps(0.39 * size / canvas.rowStep, limit: 27)
        for lane in -1...1 {
            let span = Double(lane)
            trace(armSteps, in: canvas, curve: { depth in
                let curl = sin(beat - 9.4 * depth + span * 2)
                let localX = size * (span * 0.068 + (0.014 + 0.044 * depth) * curl)
                let localY = -size * (0.05 + (0.35 - 0.035 * abs(span)) * depth)
                return point(localX, localY)
            }, ink: medusa.bell) { depth, glyph in
                let fold = 0.5 + 0.5 * cos(6 * .pi * depth - beat)
                let light = strength * (0.78 - 0.44 * depth) * (0.52 + 0.48 * fold)
                return (fold > 0.66 ? ":" : glyph, light)
            }
        }

        let bellSteps = steps(2.3 * size * 0.43 / canvas.columnStep, limit: 92)
        trace(bellSteps, in: canvas, curve: { position in
            let longitude = .pi * position
            return point(-width * cos(longitude), size * 0.042 * sin(longitude))
        }, ink: medusa.shadow) { position, glyph in
            (glyph, strength * (0.33 + 0.20 * abs(cos(.pi * position))))
        }

        let ribSteps = steps(0.27 * size / canvas.rowStep, limit: 23)
        for rib in -3...3 {
            let span = Double(rib) / 3.5
            trace(ribSteps, in: canvas, curve: { depth in
                let ribSpan = span * (0.22 + 0.72 * depth)
                let localY = height * (0.83 - 0.23 * abs(span)) * pow(1 - depth, 1.25)
                return point(width * ribSpan, localY + rim(ribSpan) * depth)
            }, ink: medusa.shadow) { depth, glyph in
                let offset = depth - 0.64
                let light = 0.20 + 0.26 * exp(-12 * offset * offset)
                return (abs(rib) < 2 ? "." : glyph, strength * light)
            }
        }

        trace(bellSteps, in: canvas, curve: { position in
            let longitude = .pi * position
            let arc = sin(longitude)
            return point(-width * cos(longitude), height * arc * (0.89 + 0.11 * arc))
        }, ink: medusa.bell) { position, glyph in
            let crown = sin(.pi * position)
            let light = strength * (0.64 + 0.27 * crown + 0.09 * contraction)
            return (glyph, light)
        }

        trace(bellSteps, in: canvas, curve: { position in
            let span = -cos(.pi * position)
            return point(width * span, rim(span))
        }, ink: medusa.bell) { position, glyph in
            let scallop = cos(10 * .pi * position + 0.32 * sin(beat))
            let character: Character = scallop > 0.86 ? ":" : glyph
            return (character, strength * (0.76 + 0.11 * contraction + 0.13 * scallop))
        }

        let glints = steps(0.31 * size / canvas.columnStep, limit: 22)
        for index in 0..<glints {
            let fraction = Double(index) / Double(glints - 1)
            let longitude = .pi * (0.22 + 0.54 * fraction)
            let arc = sin(longitude)
            let shimmer = 0.5 + 0.5 * sin(8 * fraction - beat)
            let mark = point(-width * cos(longitude), height * arc * (0.89 + 0.11 * arc) - size * 0.025)
            canvas.plot(mark.x, mark.y, index.isMultiple(of: 5) ? "*" : ".",
                        strength * (0.31 + 0.48 * shimmer), medusa.gleam)
        }
    }

    private static func suspendedParticles(_ turn: Double, in canvas: ASCIICanvas) {
        let count = min(102, Int(54 * canvas.halfWidth))
        for index in 0..<count {
            let seed = Double(index + 1)
            let fractionX = (seed * 0.7548776662).truncatingRemainder(dividingBy: 1)
            let fractionY = (seed * 0.5698402910).truncatingRemainder(dividingBy: 1)
            let x = canvas.halfWidth * (fractionX * 1.82 - 0.91) + 0.032 * cos(turn + seed)
            let y = canvas.halfHeight * (fractionY * 1.78 - 0.89) + 0.038 * sin(turn + 2 * seed)
            let shimmer = 0.5 + 0.5 * cos(2 * turn + seed)
            let edge = 1 - smooth(0.67, 0.96, max(abs(x / canvas.halfWidth), abs(y / canvas.halfHeight)))
            canvas.plot(x, y, index.isMultiple(of: 9) ? ":" : ".",
                        edge * (0.11 + 0.18 * shimmer), suspendedInks[index % suspendedInks.count])
        }
    }

    static func plasma(_ phase: Double, in canvas: ASCIICanvas) {
        let turn = angle(for: phase)
        let nativeColumns = 2 * canvas.halfWidth / canvas.columnStep
        let nativeRows = 2 * canvas.halfHeight / canvas.rowStep
        let stride = max(1, sqrt(nativeColumns * nativeRows / 2_700))
        let columns = max(1, Int(nativeColumns / stride))
        let rows = max(1, Int(nativeRows / stride))
        let halfFieldWidth = min(canvas.halfWidth, 2.5)
        let halfFieldHeight = min(canvas.halfHeight, 1.5)
        let left = Point(x: -0.56 + 0.24 * sin(turn), y: 0.20 * cos(2 * turn))
        let right = Point(x: 0.62 + 0.20 * cos(turn), y: -0.26 * sin(2 * turn + 0.8))

        for row in 0..<rows {
            let unitY = 2 * (Double(row) + 0.5) / Double(rows) - 1
            let y = unitY * halfFieldHeight
            let driftX = 0.19 * cos(turn + y * 2.2)
            let edgeY = 1 - smooth(0.60, 1, abs(unitY))
            guard edgeY > 0.04 else { continue }
            for column in 0..<columns {
                let unitX = 2 * (Double(column) + 0.5) / Double(columns) - 1
                let x = unitX * halfFieldWidth
                let edgeX = 1 - smooth(0.62, 1, abs(unitX))
                let edge = edgeX * edgeY
                guard edge > 0.04 else { continue }

                let warpedX = x + driftX
                let warpedY = y + 0.15 * sin(turn - 2.1 * x)
                let leftDistance = hypot(warpedX - left.x, warpedY - left.y)
                let rightDistance = hypot(warpedX - right.x, warpedY - right.y)
                let diagonal = cos(4.2 * (warpedX + 0.44 * warpedY) - 2 * turn)
                let sheet = sin(5.4 * (warpedY - 0.26 * warpedX) + turn)
                let interference = cos(6.4 * leftDistance + turn) - sin(5.3 * rightDistance - 2 * turn)
                let field = 0.42 * diagonal + 0.33 * sheet + 0.23 * interference
                let density = 0.5 + 0.5 * sin(2.58 * field + 0.45 * sin(turn))
                let opacity = edge * (0.065 + 0.67 * density * density)
                guard opacity > 0.023 else { continue }

                let dither = (orderedDither[(row % 4) * 4 + column % 4] + 0.5) / 16 - 0.5
                let tone = 0.5 + 0.5 * sin(turn + 1.22 * warpedX - 1.1 * warpedY + 0.85 * field)
                let ink = Int((tone * Double(plasmaInks.count - 1) + 0.48 * dither).rounded())
                let glyph = Int((density * Double(plasmaRamp.count - 1) + dither).rounded())
                canvas.plot(unitX * canvas.halfWidth, unitY * canvas.halfHeight,
                            plasmaRamp[glyph], opacity, plasmaInks[ink])
            }
        }
    }

    private static func trace(_ steps: Int, in canvas: ASCIICanvas, curve: (Double) -> Point,
                              ink: ASCIIInk, style: (Double, Character) -> (Character, Double)) {
        var before = curve(0)
        var current = before
        for index in 0...steps {
            let fraction = Double(index) / Double(steps)
            let next = curve(Double(min(steps, index + 1)) / Double(steps))
            let dx = next.x - before.x
            let dy = next.y - before.y
            let glyph: Character
            if abs(dy) < 0.55 * abs(dx) {
                glyph = "-"
            } else if abs(dy) > 2.3 * abs(dx) {
                glyph = "|"
            } else {
                glyph = dx * dy > 0 ? "/" : "\\"
            }
            let (character, opacity) = style(fraction, glyph)
            canvas.plot(current.x, current.y, character, opacity, ink)
            before = current
            current = next
        }
    }

    private static func steps(_ cells: Double, limit: Int) -> Int {
        max(4, min(limit, Int(cells.rounded())))
    }

    private static func angle(for phase: Double) -> Double {
        2 * .pi * phase.truncatingRemainder(dividingBy: 1)
    }

    private static func smooth(_ start: Double, _ end: Double, _ value: Double) -> Double {
        let progress = min(1, max(0, (value - start) / (end - start)))
        return progress * progress * (3 - 2 * progress)
    }
}
