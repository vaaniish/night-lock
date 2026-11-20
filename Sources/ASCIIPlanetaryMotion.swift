import Foundation

enum ASCIIPlanetaryMotion {
    static func earth(_ phase: Double, in canvas: ASCIICanvas) {
        let cycle = turn(phase)
        let angle = 0.20 - cycle
        let rotationCosine = cos(angle)
        let rotationSine = sin(angle)
        let axialTilt = 0.16
        let tiltCosine = cos(axialTilt)
        let tiltSine = sin(axialTilt)
        let aspect = max(canvas.halfWidth, canvas.halfHeight)
        let smallDisplay = ramp(0.048, 0.13, canvas.rowStep)
        let radius = 0.82 + 0.04 * ramp(1, 1.4, aspect) - 0.13 * smallDisplay
        let cloudDrift = 0.17 * sin(cycle)
        let atlas = earthAtlas
        let moonRadius = max(0.14, min(0.21, 1.65 * canvas.rowStep))
        let orbitInset = moonRadius + max(0.065, 2.6 * canvas.rowStep)
        let majorSpan = max(0, aspect - orbitInset)
        let minorSpan = max(0, 1 - orbitInset)
        // Use the corners on square displays and follow the long axis on rectangular ones.
        let skew = 0.40 + 0.94 * ramp(1, 1.42, aspect)
        let majorPhase = 0.5 * atan2(minorSpan * minorSpan * sin(2 * skew),
                                     majorSpan * majorSpan + minorSpan * minorSpan * cos(2 * skew))
        let orbit = cycle + majorPhase + 0.24
        let along = majorSpan * cos(orbit)
        let across = minorSpan * cos(orbit - skew)
        let portrait = canvas.halfHeight > canvas.halfWidth
        let moonX = portrait ? across : along
        let moonY = portrait ? along : across
        let moonInFront = sin(orbit - majorPhase) > 0
        let glyphClearance = 0.26 * canvas.columnStep

        drawStars(cycle, in: canvas, earthRadius: radius, moonX: moonX, moonY: moonY, moonRadius: moonRadius)

        scan(canvas, width: radius, height: radius) { x, y, grain in
            let sphereX = x / radius
            let sphereY = y / radius
            let distanceSquared = sphereX * sphereX + sphereY * sphereY
            guard distanceSquared <= 1 else { return }
            // Glyphs are batched by color, so mask the occulted samples before plotting.
            guard !moonInFront || hypot(x - moonX, y - moonY) > moonRadius + glyphClearance else { return }

            let sphereZ = sqrt(1 - distanceSquared)
            let globeY = sphereY * tiltCosine + sphereZ * tiltSine
            let untiltedZ = sphereZ * tiltCosine - sphereY * tiltSine
            let globeX = sphereX * rotationCosine + untiltedZ * rotationSine
            let globeZ = untiltedZ * rotationCosine - sphereX * rotationSine
            let longitude = atan2(globeX, globeZ) * 180 / .pi
            let latitude = asin(min(1, max(-1, globeY))) * 180 / .pi
            let tile = atlas[atlasIndex(longitude, latitude)]

            let sun = -0.76 * sphereX + 0.28 * sphereY + 0.59 * sphereZ
            let daylight = ramp(-0.12, 0.77, sun)
            let dark = 1 - ramp(-0.28, 0.015, sun)
            let limb = ramp(0.89, 1, distanceSquared)
            let current = 0.52 + 0.23 * sin(12 * globeX + 17 * globeY + 14 * globeZ)
                + 0.25 * sin(23 * globeX - 18 * globeY + 20 * globeZ)
            let clouds = sin(21 * globeY + 9 * globeX + 14 * globeZ + cloudDrift)
                + 0.63 * sin(42 * globeY - 6 * globeX + 10 * globeZ)
                + 0.36 * sin(26 * globeX + 7 * globeY - 28 * globeZ)
            let cloudCover = ramp(1.16, 1.91, clouds) * (0.69 + 0.31 * grain)

            if tile.lights > 0.09 && dark > 0.19 {
                let lights = dark * tile.lights * (0.62 + 0.38 * grain) * (0.88 - 0.20 * cloudCover)
                let ink: ASCIIInk = lights > 0.58 ? .cream : .gold
                let character: Character = lights > 0.57 ? "*" : (lights > 0.31 ? "+" : ".")
                canvas.plot(x, y, character, 0.12 + 0.74 * lights, ink)
                return
            }

            let ink: ASCIIInk
            let surface: Double
            if cloudCover > 0.38 || tile.terrain == .ice {
                ink = sun > -0.10 ? .cream : .blue
                surface = 0.44 + 0.27 * cloudCover
            } else if limb > 0.35 && sun > -0.12 {
                ink = .cyan
                surface = 0.40 + 0.20 * limb
            } else {
                switch tile.terrain {
                case .water:
                    ink = daylight > 0.28 && current > 0.71 ? .cyan : .blue
                    surface = 0.28 + 0.17 * current
                case .vegetation:
                    ink = .green
                    surface = 0.39 + 0.22 * current
                case .dry:
                    ink = .sand
                    surface = 0.35 + 0.17 * current
                case .ice:
                    ink = .cream
                    surface = 0.50
                }
            }

            let brightness = 0.105 + surface * daylight * (0.80 + 0.20 * grain)
                + limb * (0.023 + daylight * 0.065)
            canvas.plot(x, y, glyph(brightness, grain), brightness, ink)
        }

        scan(canvas, width: moonRadius, height: moonRadius) { x, y, grain in
            let sphereX = x / moonRadius
            let sphereY = y / moonRadius
            let distanceSquared = sphereX * sphereX + sphereY * sphereY
            guard distanceSquared <= 1 else { return }
            guard moonInFront || hypot(moonX + x, moonY + y) > radius + glyphClearance else { return }

            let sphereZ = sqrt(1 - distanceSquared)
            let sun = -0.76 * sphereX + 0.28 * sphereY + 0.59 * sphereZ
            let daylight = ramp(-0.28, 0.91, sun)
            let maria = peak(hypot(sphereX + 0.29, 1.3 * (sphereY - 0.21)), 0.60)
                + 0.65 * peak(hypot(1.3 * (sphereX - 0.24), sphereY + 0.22), 0.46)
            let crater = hypot(sphereX + 0.32, sphereY + 0.43)
            let craterRim = peak(crater - 0.23, 0.10) * 0.13
            let texture = 0.68 - 0.27 * maria + craterRim + 0.11 * grain
            let brightness = 0.16 + daylight * texture
            canvas.plot(moonX + x, moonY + y, glyph(brightness, grain), brightness, .cream)
        }
    }

    private static func drawStars(
        _ cycle: Double,
        in canvas: ASCIICanvas,
        earthRadius: Double,
        moonX: Double,
        moonY: Double,
        moonRadius: Double
    ) {
        let spacing = max(0.18, 4.8 * canvas.columnStep, 3.2 * canvas.rowStep)
        let edgeInset = max(0.055, 2.15 * canvas.rowStep)
        let width = max(0, canvas.halfWidth - edgeInset)
        let height = max(0, canvas.halfHeight - edgeInset)
        let columns = Int(width / spacing)
        let rows = Int(height / spacing)
        let clearance = 0.55 * canvas.rowStep
        for row in -rows...rows {
            for column in -columns...columns {
                let grain = grainAt(column + 53, row + 79)
                guard grain > 0.25 else { continue }
                let jitterX = (grainAt(column + 277, row - 31) - 0.5) * 0.82
                let jitterY = (grainAt(column - 151, row + 137) - 0.5) * 0.82
                let x = (Double(column) + jitterX) * spacing
                let y = (Double(row) + jitterY) * spacing
                guard abs(x) < width, abs(y) < height,
                      hypot(x, y) > earthRadius + clearance,
                      hypot(x - moonX, y - moonY) > moonRadius + clearance else { continue }
                let shimmer = 0.89 + 0.11 * cos(cycle + 6 * grain)
                let brightness = (0.15 + 0.20 * grain) * shimmer
                let character: Character = grain > 0.96 ? "+" : grain > 0.81 ? "'" : "."
                let ink: ASCIIInk = grain > 0.66 ? .cream : .blue
                canvas.plot(x, y, character, brightness, ink)
            }
        }
    }

    // Sample from the center outward so the silhouette stays centered on any display.
    private static func scan(
        _ canvas: ASCIICanvas,
        width: Double,
        height: Double,
        draw: (Double, Double, Double) -> Void
    ) {
        let width = min(width, canvas.halfWidth)
        let height = min(height, canvas.halfHeight)
        let estimatedCells = 4 * width * height / (canvas.columnStep * canvas.rowStep)
        let spacing = max(1, sqrt(estimatedCells / 3_700))
        let dx = canvas.columnStep * spacing
        let dy = canvas.rowStep * spacing
        let columns = Int(width / dx)
        let rows = Int(height / dy)
        for row in -rows...rows {
            for column in -columns...columns {
                let grain = grainAt(column, row)
                draw(Double(column) * dx, Double(row) * dy, grain)
            }
        }
    }

    private static func turn(_ phase: Double) -> Double {
        (phase - floor(phase)) * 2 * .pi
    }

    private static func grainAt(_ column: Int, _ row: Int) -> Double {
        let value = (column &* 73_856_093) ^ (row &* 19_349_663)
        let mixed = (value ^ (value >> 13)) &* 1_274_126_177
        return Double(mixed & 1023) / 1023
    }

    private static func ramp(_ from: Double, _ to: Double, _ value: Double) -> Double {
        let t = min(1, max(0, (value - from) / (to - from)))
        return t * t * (3 - 2 * t)
    }

    private static func peak(_ distance: Double, _ width: Double) -> Double {
        1 - ramp(0, width, abs(distance))
    }

    private static func glyph(_ brightness: Double, _ grain: Double) -> Character {
        let density = brightness + (grain - 0.5) * 0.14
        if density > 0.62 { return "#" }
        if density > 0.45 { return grain > 0.48 ? "*" : "+" }
        if density > 0.33 { return grain > 0.46 ? "+" : ":" }
        if density > 0.23 { return grain > 0.57 ? "-" : ":" }
        if density > 0.15 { return grain > 0.52 ? "'" : "." }
        return "."
    }
}

private extension ASCIIPlanetaryMotion {
    enum Terrain {
        case water, vegetation, dry, ice
    }

    struct EarthTile {
        let terrain: Terrain
        var lights = 0.0
    }

    struct Coastline {
        let points: [(longitude: Double, latitude: Double)]
        let longitudeRange: ClosedRange<Double>
        let latitudeRange: ClosedRange<Double>

        init(_ points: [(Double, Double)]) {
            self.points = points
            let longitudes = points.map(\.0)
            let latitudes = points.map(\.1)
            longitudeRange = longitudes.min()!...longitudes.max()!
            latitudeRange = latitudes.min()!...latitudes.max()!
        }

        func contains(_ longitude: Double, _ latitude: Double) -> Bool {
            guard longitudeRange.contains(longitude), latitudeRange.contains(latitude) else { return false }
            var isInside = false
            var previous = points[points.count - 1]
            for current in points {
                if (current.latitude > latitude) != (previous.latitude > latitude) {
                    let proportion = (latitude - current.latitude) / (previous.latitude - current.latitude)
                    let crossing = current.longitude + proportion * (previous.longitude - current.longitude)
                    if longitude < crossing { isInside.toggle() }
                }
                previous = current
            }
            return isInside
        }
    }

    static let atlasWidth = 360
    static let atlasHeight = 180

    static func atlasIndex(_ longitude: Double, _ latitude: Double) -> Int {
        let column = min(atlasWidth - 1, max(0, Int(longitude + 180)))
        let row = min(atlasHeight - 1, max(0, Int(latitude + 90)))
        return row * atlasWidth + column
    }

    static let earthAtlas: [EarthTile] = {
        var tiles: [EarthTile] = []
        tiles.reserveCapacity(atlasWidth * atlasHeight)
        for row in 0..<atlasHeight {
            let latitude = Double(row) - 89.5
            for column in 0..<atlasWidth {
                let longitude = Double(column) - 179.5
                let antarcticCoast = -72 + 5 * cos((longitude + 64) * .pi / 90) + 4 * sin(longitude * .pi / 60)
                if latitude < antarcticCoast {
                    tiles.append(EarthTile(terrain: .ice))
                } else if coastlines.contains(where: { $0.contains(longitude, latitude) })
                    && !inlandWater.contains(where: { $0.contains(longitude, latitude) }) {
                    let polar = latitude > 71 || latitude > 64 && (-67 ... -20).contains(longitude)
                    let desert = dryRegions.contains { $0.contains(longitude, latitude) }
                    let terrain: Terrain = polar ? .ice : (desert ? .dry : .vegetation)
                    tiles.append(EarthTile(terrain: terrain))
                } else {
                    tiles.append(EarthTile(terrain: .water))
                }
            }
        }

        for city in cities {
            let radius = 2.4 + 4.0 * city.intensity
            let longitudeScale = cos(city.latitude * .pi / 180)
            let centerRow = Int(city.latitude + 90)
            let centerColumn = Int(city.longitude + 180)
            let spread = Int(ceil(radius / longitudeScale))
            let latitudeSpread = Int(ceil(radius))
            for row in max(0, centerRow - latitudeSpread)...min(atlasHeight - 1, centerRow + latitudeSpread) {
                let dy = Double(row) - 89.5 - city.latitude
                for column in (centerColumn - spread)...(centerColumn + spread) {
                    let dx = (Double(column) - 179.5 - city.longitude) * longitudeScale
                    let intensity = city.intensity * peak(hypot(dx, dy), radius)
                    let wrappedColumn = (column + atlasWidth) % atlasWidth
                    let index = row * atlasWidth + wrappedColumn
                    tiles[index].lights = max(intensity, tiles[index].lights)
                }
            }
        }
        return tiles
    }()

    // Simplified equirectangular silhouettes, in longitude/latitude degrees.
    static let coastlines = [
        // North America
        Coastline([
            (-168, 66), (-165, 60), (-156, 57), (-147, 60), (-140, 59), (-131, 54),
            (-126, 50), (-124, 41), (-117, 32), (-111, 23), (-109, 24), (-114, 31),
            (-109, 30), (-106, 24), (-102, 20), (-96, 18), (-92, 16), (-89, 16),
            (-86, 20), (-88, 22), (-93, 19), (-97, 23), (-97, 27), (-91, 29),
            (-85, 29), (-81, 25), (-79, 26), (-81, 31), (-78, 34), (-75, 36),
            (-74, 41), (-70, 43), (-67, 46), (-61, 45), (-60, 47), (-66, 49),
            (-59, 51), (-56, 53), (-60, 58), (-64, 61), (-70, 60), (-74, 55),
            (-77, 51), (-81, 52), (-84, 55), (-90, 57), (-93, 60), (-90, 63),
            (-85, 65), (-88, 69), (-98, 71), (-110, 68), (-122, 70), (-135, 69),
            (-143, 70), (-153, 72), (-162, 70), (-164, 66)
        ]),
        Coastline([(-90, 18), (-85, 16), (-84, 12), (-82, 9), (-78, 9), (-77, 7), (-82, 8), (-86, 11), (-90, 13), (-93, 16)]),
        Coastline([(-85, 23), (-79, 23), (-73, 21), (-75, 19), (-83, 21)]),
        Coastline([(-72, 19), (-67, 19), (-68, 17), (-73, 18)]),
        Coastline([(-58, 51), (-53, 49), (-52, 46), (-57, 47), (-60, 48)]),
        Coastline([(-125, 72), (-112, 77), (-99, 79), (-92, 75), (-103, 72), (-116, 71)]),
        Coastline([(-92, 74), (-82, 74), (-69, 78), (-62, 82), (-76, 84), (-88, 80)]),
        Coastline([(-86, 72), (-80, 74), (-72, 72), (-62, 66), (-65, 62), (-72, 64), (-79, 68)]),
        // Greenland
        Coastline([(-73, 79), (-63, 82), (-49, 83), (-30, 83), (-18, 80), (-20, 73), (-25, 68), (-37, 65), (-44, 59), (-49, 63), (-53, 68), (-55, 74)]),
        // South America
        Coastline([
            (-78, 8), (-75, 11), (-70, 12), (-66, 10), (-62, 10), (-58, 7),
            (-53, 5), (-50, 1), (-45, -2), (-39, -4), (-34, -7), (-36, -12),
            (-39, -16), (-40, -22), (-46, -24), (-49, -28), (-51, -32),
            (-56, -36), (-60, -39), (-63, -42), (-65, -47), (-69, -52),
            (-67, -54), (-72, -55), (-75, -49), (-74, -42), (-73, -35),
            (-71, -29), (-70, -21), (-73, -16), (-77, -12), (-81, -6), (-80, 0), (-78, 3)
        ]),
        // Africa and Madagascar
        Coastline([
            (-17, 21), (-13, 28), (-9, 32), (-5, 36), (0, 35), (10, 37),
            (12, 33), (19, 31), (26, 32), (33, 31), (35, 26), (38, 20),
            (42, 14), (45, 11), (51, 12), (50, 8), (46, 3), (42, -1),
            (40, -8), (41, -14), (36, -18), (35, -24), (31, -30),
            (27, -33), (18, -35), (15, -31), (12, -24), (11, -17), (13, -13),
            (12, -7), (9, -3), (8, 4), (3, 6), (-4, 5), (-9, 5), (-14, 9), (-17, 15)
        ]),
        Coastline([(49, -12), (51, -17), (47, -24), (44, -26), (43, -22), (44, -17)]),
        // Europe and Asia
        Coastline([
            (-10, 36), (-9, 43), (-4, 44), (-2, 47), (-5, 48), (3, 51),
            (8, 54), (8, 57), (12, 57), (12, 54), (17, 54), (21, 56),
            (27, 59), (24, 61), (18, 60), (19, 63), (22, 66), (16, 68),
            (12, 63), (8, 58), (5, 59), (5, 62), (12, 66), (20, 70),
            (30, 71), (40, 68), (44, 67), (48, 67), (53, 69), (59, 70),
            (65, 68), (70, 72), (77, 73), (85, 72), (94, 77), (108, 75),
            (113, 73), (122, 73), (132, 71), (141, 72), (150, 70), (163, 70),
            (173, 68), (180, 69), (180, 64), (165, 61), (169, 58), (163, 55),
            (158, 51), (155, 53), (157, 58), (152, 60), (144, 59), (139, 54),
            (142, 48), (136, 44), (131, 43), (129, 38), (126, 35), (124, 39),
            (120, 39), (121, 35), (122, 30), (120, 25), (116, 22), (110, 20),
            (107, 21), (109, 13), (106, 9), (103, 11), (100, 13), (100, 9),
            (104, 2), (101, 2), (98, 8), (96, 16), (92, 20), (90, 22),
            (87, 21), (83, 17), (80, 13), (77, 8), (74, 13), (72, 20),
            (68, 24), (62, 25), (56, 27), (53, 26), (48, 29), (49, 26),
            (55, 24), (59, 22), (56, 17), (50, 15), (44, 13), (42, 16),
            (40, 21), (35, 27), (34, 30), (35, 35), (31, 36), (28, 37),
            (26, 39), (30, 41), (36, 42), (39, 44), (35, 46), (31, 45),
            (27, 44), (28, 41), (24, 41), (23, 37), (20, 40), (16, 44),
            (13, 45), (14, 42), (17, 39), (15, 38), (12, 42), (8, 44),
            (4, 43), (0, 40), (-1, 38), (-6, 36)
        ]),
        Coastline([(-11, 51), (-8, 55), (-6, 54), (-6, 51)]),
        Coastline([(-6, 50), (1, 51), (2, 53), (-1, 55), (-3, 59), (-6, 58), (-5, 55), (-4, 52)]),
        Coastline([(-24, 64), (-15, 63), (-13, 65), (-19, 67), (-24, 66)]),
        Coastline([(130, 32), (135, 34), (140, 36), (142, 41), (146, 45), (142, 46), (139, 42), (137, 37), (131, 34)]),
        Coastline([(120, 22), (122, 26), (120, 25), (119, 23)]),
        Coastline([(119, 19), (122, 19), (125, 13), (126, 8), (123, 6), (122, 12), (120, 14)]),
        Coastline([(79, 9), (82, 7), (81, 5), (79, 6)]),
        Coastline([(95, 6), (101, 2), (106, -6), (105, -7), (101, -4), (97, 1)]),
        Coastline([(106, -6), (114, -7), (118, -8), (115, -9), (109, -8)]),
        Coastline([(109, -2), (109, 2), (115, 7), (118, 6), (117, 1), (115, -4), (111, -3)]),
        Coastline([(119, 2), (124, 2), (123, -1), (121, -2), (123, -5), (120, -6), (119, -4)]),
        Coastline([(131, -1), (138, -2), (145, -4), (151, -10), (147, -10), (141, -8), (137, -5), (132, -4)]),
        // Australia, Tasmania, and New Zealand
        Coastline([
            (113, -22), (116, -19), (122, -17), (125, -14), (130, -12), (136, -12),
            (136, -15), (141, -17), (142, -10), (145, -15), (146, -19), (150, -22),
            (153, -27), (153, -31), (150, -35), (145, -39), (141, -38), (138, -35),
            (135, -35), (132, -32), (127, -32), (123, -34), (116, -35), (114, -32), (113, -27)
        ]),
        Coastline([(144, -40), (149, -41), (147, -44), (145, -43)]),
        Coastline([(166, -46), (170, -46), (174, -42), (174, -40), (169, -43)]),
        Coastline([(173, -34), (178, -37), (176, -41), (174, -42), (175, -37)]),
        Coastline([(145, -6), (150, -5), (153, -3), (152, -6), (148, -7)])
    ]

    static let inlandWater = [
        Coastline([(-93, 49), (-87, 49), (-83, 47), (-85, 45), (-82, 44), (-77, 45), (-76, 43), (-82, 41), (-85, 42), (-89, 47)]),
        Coastline([(46, 47), (52, 46), (54, 43), (51, 39), (54, 37), (49, 36), (47, 40), (47, 44)])
    ]

    static let dryRegions = [
        Coastline([(-19, 27), (-6, 34), (8, 32), (16, 34), (33, 32), (40, 31), (56, 30), (59, 21), (50, 14), (42, 19), (31, 15), (17, 13), (4, 15), (-13, 16), (-19, 22)]),
        Coastline([(45, 41), (51, 36), (65, 26), (74, 30), (69, 35), (80, 37), (94, 43), (107, 41), (111, 46), (96, 51), (78, 48), (63, 45)]),
        Coastline([(14, -12), (24, -17), (26, -25), (23, -31), (17, -33), (12, -25)]),
        Coastline([(115, -23), (120, -19), (132, -19), (144, -21), (146, -29), (135, -33), (126, -31), (118, -29)]),
        Coastline([(-120, 36), (-112, 41), (-104, 35), (-100, 28), (-104, 21), (-112, 24), (-116, 30)]),
        Coastline([(-77, -11), (-73, -13), (-69, -20), (-66, -33), (-68, -43), (-65, -50), (-71, -54), (-74, -43), (-73, -27)]),
        Coastline([(40, 9), (48, 12), (52, 12), (49, 0), (39, 0)])
    ]

    // Approximate urban clusters in longitude/latitude degrees with a relative light intensity.
    static let cities: [(longitude: Double, latitude: Double, intensity: Double)] = [
        // Americas
        (-123, 49, 0.60), (-122, 38, 0.80), (-118, 34, 0.99), (-112, 33, 0.60),
        (-105, 40, 0.61), (-97, 33, 0.74), (-95, 30, 0.74), (-88, 42, 0.89),
        (-84, 34, 0.75), (-80, 26, 0.71), (-79, 44, 0.80), (-77, 39, 0.86),
        (-74, 41, 1.00), (-71, 42, 0.76), (-99, 20, 0.94), (-104, 21, 0.56),
        (-90, 15, 0.52), (-82, 23, 0.55), (-70, 19, 0.53), (-74, 5, 0.68),
        (-67, 10, 0.65), (-77, -12, 0.70), (-70, -33, 0.71), (-58, -35, 0.83),
        (-46, -24, 0.98), (-43, -23, 0.81), (-48, -16, 0.54), (-38, -13, 0.65),
        (-35, -8, 0.56), (-60, -3, 0.48), (-157, 21, 0.49),
        // Europe, Africa, and the Middle East
        (-10, 39, 0.65), (-4, 40, 0.76), (2, 41, 0.69), (2, 49, 0.98),
        (0, 52, 0.99), (-2, 53, 0.76), (5, 52, 0.88), (8, 51, 0.85),
        (10, 45, 0.83), (12, 42, 0.68), (13, 53, 0.78), (19, 52, 0.65),
        (16, 48, 0.62), (18, 59, 0.60), (24, 60, 0.57), (24, 38, 0.64),
        (29, 41, 0.82), (31, 30, 0.83), (38, 56, 0.85), (30, 60, 0.62),
        (28, 44, 0.60), (30, 50, 0.60), (-8, 34, 0.59), (3, 37, 0.58),
        (3, 7, 0.58), (15, -4, 0.48), (37, -1, 0.54), (28, -26, 0.65),
        (18, -34, 0.59), (35, 33, 0.65), (44, 33, 0.61), (47, 25, 0.65),
        (55, 25, 0.78), (51, 36, 0.76),
        // South, East, and Southeast Asia
        (67, 25, 0.73), (74, 31, 0.75), (77, 29, 0.93), (73, 19, 0.93),
        (78, 18, 0.70), (77, 13, 0.74), (80, 13, 0.65), (88, 23, 0.72),
        (90, 24, 0.72), (96, 17, 0.55), (101, 14, 0.71), (107, 11, 0.73),
        (106, 21, 0.63), (102, 3, 0.70), (104, 1, 0.75), (107, -6, 0.79),
        (113, -7, 0.61), (121, 15, 0.80), (104, 31, 0.68), (114, 31, 0.81),
        (114, 23, 0.99), (118, 32, 0.87), (121, 31, 0.99), (117, 40, 0.95),
        (123, 42, 0.70), (121, 25, 0.77), (127, 38, 0.97), (129, 36, 0.70),
        (136, 35, 0.85), (140, 36, 1.00), (131, 34, 0.68), (142, 43, 0.63),
        // Oceania
        (116, -32, 0.56), (139, -35, 0.55), (145, -38, 0.69), (151, -34, 0.80),
        (153, -27, 0.61), (175, -37, 0.58), (167, -22, 0.40)
    ]
}
