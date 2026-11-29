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
        Medusa(side: -1, elevation: -0.02, size: 0.72, beatCount: 5, beatOffset: 2.1,
               bell: .rose, shadow: .violet, gleam: .rose),
        Medusa(side: 1, elevation: 0.035, size: 0.75, beatCount: 5, beatOffset: 4.4,
               bell: .cyan, shadow: .blue, gleam: .cyan)
    ]
    private static let distantMedusae = [
        Medusa(side: -1, elevation: 0.015, size: 0.49, beatCount: 4, beatOffset: 5.2,
               bell: .cyan, shadow: .blue, gleam: .cyan),
        Medusa(side: 1, elevation: -0.025, size: 0.47, beatCount: 4, beatOffset: 3.3,
               bell: .rose, shadow: .violet, gleam: .rose)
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
        let portrait = smooth(1, 1.75, canvas.halfHeight)
        let landscape = smooth(1, 1.65, canvas.halfWidth)
        let sideSpace = max(0, canvas.halfWidth - canvas.quietHalfWidth)
        let verticalSpace = max(0, canvas.halfHeight - canvas.quietHalfHeight)
        let inSideBands = sideSpace >= verticalSpace
        let sizeScale = min(1, max(0.30, max(sideSpace, verticalSpace) / 0.57))
        let sideBandX = canvas.quietHalfWidth + 0.57 * sideSpace
        let outerX = inSideBands ? sideBandX : canvas.halfWidth * (0.65 - 0.09 * portrait)
        let upperX = inSideBands ? sideBandX : canvas.halfWidth * (0.51 + 0.03 * portrait)
        let upperY = inSideBands ? canvas.halfHeight * (0.50 - 0.07 * landscape)
            : canvas.quietHalfHeight + 0.52 * verticalSpace
        let lowerY = inSideBands ? canvas.halfHeight * (-0.39 - 0.19 * portrait)
            : -(canvas.quietHalfHeight + 0.39 * verticalSpace)
        suspendedParticles(turn, in: canvas)
        for medusa in distantMedusae {
            let center = Point(x: outerX * medusa.side, y: lowerY + medusa.elevation * sizeScale)
            draw(medusa, at: center, sizeScale: sizeScale, turn: turn, in: canvas)
        }
        for medusa in medusae {
            let center = Point(x: upperX * medusa.side, y: upperY + medusa.elevation * sizeScale)
            draw(medusa, at: center, sizeScale: sizeScale, turn: turn, in: canvas)
        }
    }

    private static func draw(_ medusa: Medusa, at center: Point, sizeScale: Double, turn: Double, in canvas: ASCIICanvas) {
        let size = medusa.size * sizeScale
        let trailPhase = turn + medusa.beatOffset
        let beat = medusa.beatCount * turn + medusa.beatOffset
        let contraction = 0.5 + 0.5 * cos(beat)
        let width = size * (0.43 - 0.059 * contraction)
        let height = size * (0.255 + 0.059 * contraction)
        let x = center.x + sizeScale * (0.035 + 0.017 * size) * sin(trailPhase)
        let y = center.y + sizeScale * 0.061 * cos(trailPhase) + size * 0.018 * sin(beat)
        let tilt = size * 0.095 * sin(trailPhase + 0.7) - medusa.side * 0.11
        let cosine = cos(tilt)
        let sine = sin(tilt)
        let strength = 0.58 + 0.37 * size
        // Keep the silhouettes within the frame budget when the font size reaches its cap.
        let columnStep = max(0.011, canvas.columnStep)
        let rowStep = max(0.018, canvas.rowStep)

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
        let tendrilSteps = steps(0.67 * size / rowStep, limit: 43)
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
                let fade = 1 - smooth(0.53, 1, depth)
                let light = 0.75 + 0.25 * cos(11 * depth - beat + lag)
                return (depth > 0.84 ? "." : glyph, strength * fade * light * 0.84)
            }
        }

        let armSteps = steps(0.39 * size / rowStep, limit: 27)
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

        let bellSteps = steps(2.3 * size * 0.43 / columnStep, limit: 92)
        trace(bellSteps, in: canvas, curve: { position in
            let longitude = .pi * position
            return point(-width * cos(longitude), size * 0.042 * sin(longitude))
        }, ink: medusa.shadow) { position, glyph in
            (glyph, strength * (0.33 + 0.20 * abs(cos(.pi * position))))
        }

        let ribSteps = steps(0.27 * size / rowStep, limit: 23)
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

        let glints = steps(0.31 * size / columnStep, limit: 22)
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
        let longSide = max(canvas.halfWidth, canvas.halfHeight)
        let count = min(260, Int(190 + 42 * (longSide - 1)))
        for index in 0..<count {
            let seed = Double(index + 1)
            let fractionX = (seed * 0.7548776662).truncatingRemainder(dividingBy: 1)
            let fractionY = (seed * 0.5698402910).truncatingRemainder(dividingBy: 1)
            let x = canvas.halfWidth * (fractionX * 1.89 - 0.945) + 0.022 * cos(turn + seed)
            let y = canvas.halfHeight * (fractionY * 1.89 - 0.945) + 0.027 * sin(turn + 2 * seed)
            let shimmer = 0.5 + 0.5 * cos(2 * turn + seed)
            let distance = max(abs(x / canvas.halfWidth), abs(y / canvas.halfHeight))
            let edge = 1 - 0.53 * smooth(0.80, 0.98, distance)
            canvas.plot(x, y, index.isMultiple(of: 7) ? ":" : ".",
                        edge * (0.105 + 0.16 * shimmer), suspendedInks[index % suspendedInks.count])
        }
    }

    static func plasma(_ phase: Double, in canvas: ASCIICanvas) {
        let turn = angle(for: phase)
        let nativeColumns = 2 * canvas.halfWidth / canvas.columnStep
        let nativeRows = 2 * canvas.halfHeight / canvas.rowStep
        let stride = max(1, sqrt(nativeColumns * nativeRows / 2_700))
        let columns = max(1, Int(nativeColumns / stride))
        let rows = max(1, Int(nativeRows / stride))
        let left = Point(x: canvas.halfWidth * (-0.43 + 0.12 * sin(turn)),
                         y: canvas.halfHeight * (0.25 + 0.14 * cos(2 * turn)))
        let right = Point(x: canvas.halfWidth * (0.43 + 0.12 * cos(turn)),
                          y: canvas.halfHeight * (-0.25 - 0.14 * sin(2 * turn + 0.8)))

        for row in 0..<rows {
            let unitY = 2 * (Double(row) + 0.5) / Double(rows) - 1
            let y = unitY * canvas.halfHeight
            let driftX = 0.19 * cos(turn + y * 2.2)
            let edgeY = 1 - 0.42 * smooth(0.81, 1, abs(unitY))
            for column in 0..<columns {
                let unitX = 2 * (Double(column) + 0.5) / Double(columns) - 1
                let x = unitX * canvas.halfWidth
                let edgeX = 1 - 0.42 * smooth(0.81, 1, abs(unitX))
                let edge = edgeX * edgeY

                let warpedX = x + driftX
                let warpedY = y + 0.15 * sin(turn - 2.1 * x)
                let leftDistance = hypot(warpedX - left.x, warpedY - left.y)
                let rightDistance = hypot(warpedX - right.x, warpedY - right.y)
                let diagonal = cos(4.2 * (warpedX + 0.44 * warpedY) - 2 * turn)
                let sheet = sin(5.4 * (warpedY - 0.26 * warpedX) + turn)
                let interference = cos(6.4 * leftDistance + turn) - sin(5.3 * rightDistance - 2 * turn)
                let field = 0.42 * diagonal + 0.33 * sheet + 0.23 * interference
                let density = 0.5 + 0.5 * sin(2.58 * field)
                let opacity = edge * (0.14 + 0.55 * density * density)

                let dither = (orderedDither[(row % 4) * 4 + column % 4] + 0.5) / 16 - 0.5
                let tone = 0.5 + 0.5 * sin(turn + 1.22 * warpedX - 1.1 * warpedY + 0.85 * field)
                let ink = Int((tone * Double(plasmaInks.count - 1) + 0.48 * dither).rounded())
                let glyph = Int((density * Double(plasmaRamp.count - 1) + dither).rounded())
                canvas.plot(x, y, plasmaRamp[glyph], opacity, plasmaInks[ink])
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
