import Foundation

enum ASCIIPlanetaryMotion {
    enum Planet: String, CaseIterable {
        case sun, mercury, venus, earth, mars, jupiter, saturn, uranus, neptune

        fileprivate var orbit: Orbit? {
            switch self {
            case .sun: return nil
            // These display orbits reserve room for each moving disc, including
            // Mercury's larger radial swing. The bodies and paths share the projection.
            case .mercury: return Orbit(0.182, 0.120, 92, 1.49, 0.21)
            case .venus: return Orbit(0.322, 0.007, 138, 2.69, 0.23)
            case .earth: return Orbit(0.437, 0.016, 182, 1.26, 0.14)
            case .mars: return Orbit(0.540, 0.036, 242, 3.68, 0.22)
            case .jupiter: return Orbit(0.662, 0.037, 388, 4.41, 0.18)
            case .saturn: return Orbit(0.796, 0.039, 565, 0.44, 0.25)
            case .uranus: return Orbit(0.913, 0.019, 780, 2.12, 0.20)
            case .neptune: return Orbit(1.000, 0.010, 1040, 5.95, 0.15)
            }
        }

        fileprivate var radius: Double {
            switch self {
            case .sun: return 0.077
            case .mercury: return 0.024
            case .venus: return 0.042
            case .earth: return 0.043
            case .mars: return 0.028
            case .jupiter: return 0.052
            case .saturn: return 0.044
            case .uranus: return 0.030
            case .neptune: return 0.028
            }
        }

        fileprivate var spin: Double {
            switch self {
            case .sun: return 118
            case .mercury: return 235
            case .venus: return -275
            case .earth: return 87
            case .mars: return 93
            case .jupiter: return 54
            case .saturn: return 63
            case .uranus: return -91
            case .neptune: return 79
            }
        }

        fileprivate var ink: ASCIIInk {
            switch self {
            case .sun: return .solarGold
            case .saturn: return .gold
            case .mercury: return .cream
            case .venus, .jupiter: return .sand
            case .earth, .uranus: return .cyan
            case .mars: return .rose
            case .neptune: return .blue
            }
        }

        fileprivate var rings: Ring? {
            switch self {
            case .jupiter: return Ring(inner: 1.44, outer: 1.80, flattening: 0.30, tilt: 0.15, strength: 0.32)
            case .saturn: return Ring(inner: 1.24, outer: 2.27, flattening: 0.33, tilt: 0.29, strength: 0.82)
            case .uranus: return Ring(inner: 1.52, outer: 2.02, flattening: 0.42, tilt: 1.16, strength: 0.55)
            case .neptune: return Ring(inner: 1.64, outer: 2.32, flattening: 0.27, tilt: -0.26, strength: 0.44)
            default: return nil
            }
        }

        fileprivate var moons: (major: Int, minor: Int) {
            switch self {
            case .earth: return (1, 0)
            case .mars: return (2, 0)
            case .jupiter: return (4, 111)
            case .saturn: return (3, 290)
            case .uranus: return (5, 24)
            case .neptune: return (3, 13)
            default: return (0, 0)
            }
        }
    }

    struct Placement {
        let planet: Planet
        let center: CGPoint
        let radius: CGFloat
    }

    private struct MoonPlacement {
        let center: CGPoint
        let radius: Double
        let isFront: Bool
    }

    private struct SatelliteOrbit {
        let orbit: Orbit
        let opening: Double
        let tilt: Double

        func project(_ point: CGPoint) -> (point: CGPoint, front: Bool) {
            let y = point.y * opening
            return (CGPoint(x: point.x * cos(tilt) - y * sin(tilt),
                            y: point.x * sin(tilt) + y * cos(tilt)), point.y < 0)
        }
    }

    fileprivate struct Orbit {
        let axis: Double
        let eccentricity: Double
        let period: Double
        let initial: Double
        let perihelion: Double

        init(_ axis: Double, _ eccentricity: Double, _ period: Double, _ initial: Double, _ perihelion: Double) {
            self.axis = axis
            self.eccentricity = eccentricity
            self.period = period
            self.initial = initial
            self.perihelion = perihelion
        }

        func position(at elapsed: Double) -> CGPoint {
            let mean = (initial + elapsed / period * 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi)
            var anomaly = mean
            for _ in 0..<4 {
                anomaly -= (anomaly - eccentricity * sin(anomaly) - mean) / (1 - eccentricity * cos(anomaly))
            }
            return position(anomaly: anomaly)
        }

        func position(anomaly: Double) -> CGPoint {
            let x = axis * (cos(anomaly) - eccentricity)
            let y = axis * sqrt(1 - eccentricity * eccentricity) * sin(anomaly)
            return CGPoint(x: x * cos(perihelion) - y * sin(perihelion),
                           y: x * sin(perihelion) + y * cos(perihelion))
        }
    }

    fileprivate struct Ring {
        let inner: Double
        let outer: Double
        let flattening: Double
        let tilt: Double
        let strength: Double

        func coordinates(_ x: Double, _ y: Double, radius: Double) -> (distance: Double, isFront: Bool) {
            let u = x * cos(tilt) + y * sin(tilt)
            let v = y * cos(tilt) - x * sin(tilt)
            return (hypot(u, v / flattening) / radius, v < 0)
        }

        func contains(_ distance: Double, for body: Planet) -> Bool {
            guard (inner...outer).contains(distance) else { return false }
            if body == .saturn { return !(1.92...2.02).contains(distance) }
            if body == .neptune { return abs(distance - 1.75) < 0.05 || abs(distance - 2.27) < 0.06 }
            if body == .uranus { return abs(distance - 1.67) < 0.05 || abs(distance - 1.96) < 0.06 }
            return true
        }
    }

    private struct Layout {
        let wide: Bool
        let major: Double
        let minor: Double

        init(width: Double, height: Double) {
            wide = width >= height
            major = max(width, height)
            minor = min(width, height)
        }

        var sun: CGPoint { project(.zero) }

        func project(_ point: CGPoint) -> CGPoint {
            let perspective = 1 - 0.14 * point.x
            return screen(x: (-0.18 + 0.76 * point.x / perspective) * major,
                          y: (0.012 + 0.80 * point.y / perspective) * minor)
        }

        private func screen(x: Double, y: Double) -> CGPoint {
            wide ? CGPoint(x: x, y: y) : CGPoint(x: -y, y: x)
        }

        func placement(of planet: Planet, at point: CGPoint) -> Placement {
            // Near-square screens leave less room between the projected paths.
            let density = 0.78 + 0.22 * min(1, (major / minor - 1) / 0.40)
            return Placement(planet: planet, center: project(point), radius: planet.radius * minor * density)
        }

        func positions(at elapsed: Double) -> [Placement] {
            Planet.allCases.map { placement(of: $0, at: $0.orbit?.position(at: elapsed) ?? .zero) }
        }

        func detail(_ planet: Planet) -> Placement {
            if planet == .earth {
                let offset = major * 0.34
                let horizontalRoom = wide ? major - offset : minor
                let radius = min(minor * 0.63, (horizontalRoom - 0.08 * minor) / 1.90)
                let center = wide ? CGPoint(x: offset, y: 0) : CGPoint(x: 0, y: -offset)
                return Placement(planet: planet, center: center, radius: radius)
            }
            let offset = major * (planet.rings == nil ? 0.49 : 0.37)
            let radius = min(minor * 0.68, (major - offset - 0.10 * minor) / (planet.rings?.outer ?? 1))
            let center = wide ? CGPoint(x: offset, y: 0) : CGPoint(x: 0, y: -offset)
            return Placement(planet: planet, center: center, radius: radius)
        }

        func camera(_ planet: Planet, elapsed: Double, progress: Double) -> Placement {
            let overview = placement(of: planet, at: planet.orbit?.position(at: elapsed) ?? .zero)
            let closeup = detail(planet)
            let fraction = min(1, max(0, progress))
            return Placement(planet: planet,
                center: CGPoint(x: overview.center.x + (closeup.center.x - overview.center.x) * fraction,
                                y: overview.center.y + (closeup.center.y - overview.center.y) * fraction),
                radius: overview.radius + (closeup.radius - overview.radius) * fraction)
        }
    }

    private static let paths: [Planet: [CGPoint]] = Dictionary(uniqueKeysWithValues: Planet.allCases.compactMap { planet in
        guard let orbit = planet.orbit else { return nil }
        return (planet, (0...156).map { orbit.position(anomaly: Double($0) * 2 * .pi / 156) })
    })

    static func planetPlacements(_ elapsed: Double, in bounds: CGRect) -> [Placement] {
        projectedPlacements(in: bounds) { $0.positions(at: elapsed) }
    }

    static func cameraPlacement(for planet: Planet, elapsed: Double, progress: Double, in bounds: CGRect) -> Placement? {
        projectedPlacements(in: bounds) { [$0.camera(planet, elapsed: elapsed, progress: progress)] }.first
    }

    #if !NIGHTLOCK_RELEASE
    static func orbitPlacements(for planet: Planet, in bounds: CGRect) -> [Placement] {
        projectedPlacements(in: bounds) { layout in
            (paths[planet] ?? [.zero]).map { layout.placement(of: planet, at: $0) }
        }
    }
    #endif

    private static func projectedPlacements(in bounds: CGRect, placements: (Layout) -> [Placement]) -> [Placement] {
        let unit = min(bounds.width, bounds.height) / 2
        guard unit > 0 else { return [] }
        let layout = Layout(width: bounds.width / (2 * unit), height: bounds.height / (2 * unit))
        return placements(layout).map {
            Placement(planet: $0.planet,
                      center: CGPoint(x: bounds.midX + $0.center.x * unit, y: bounds.midY + $0.center.y * unit),
                      radius: $0.radius * unit)
        }
    }

    static func solarSystem(_ elapsed: Double, in canvas: ASCIICanvas, focusedPlanet: Planet? = nil,
                            focusProgress: Double = 1, hoveredPlanet: Planet? = nil, hoverStrength: Double = 0) {
        let layout = Layout(width: canvas.halfWidth, height: canvas.halfHeight)
        let expansion = focusedPlanet == nil ? 0 : min(1, max(0, focusProgress))
        let overview = layout.positions(at: elapsed).filter { $0.planet != focusedPlanet }
        let camera = focusedPlanet.map { layout.camera($0, elapsed: elapsed, progress: expansion) }
        let starsOccluded = (expansion < 0.75 ? overview : []) + (camera.map { [$0] } ?? [])
        drawStars(elapsed, in: canvas, bodies: starsOccluded)
        if expansion < 0.999 {
            let background = expansion == 0 ? canvas : fading(canvas, opacity: 1 - expansion)
            drawOrbits(layout, in: background)
            drawAsteroids(elapsed, layout: layout, in: background)
            for body in overview {
                drawBody(body, elapsed: elapsed, sun: layout.sun, expansion: 0,
                         hover: body.planet == hoveredPlanet ? hoverStrength : 0, in: background)
            }
        }
        if let camera {
            let sun = layout.sun
            drawBody(camera, elapsed: elapsed, sun: sun, expansion: expansion,
                     hover: camera.planet == hoveredPlanet ? hoverStrength * (1 - expansion) : 0, in: canvas)
        }
    }

    private static func fading(_ canvas: ASCIICanvas, opacity: Double) -> ASCIICanvas {
        var result = ASCIICanvas(halfWidth: canvas.halfWidth, halfHeight: canvas.halfHeight,
            quietHalfWidth: canvas.quietHalfWidth, quietHalfHeight: canvas.quietHalfHeight,
            columnStep: canvas.columnStep, rowStep: canvas.rowStep,
            trace: canvas.trace.map { trace in { trace($0, $1 * opacity, $2) } },
            glow: canvas.glow.map { glow in { glow($0, $1, $2 * opacity, $3) } }) { x, y, glyph, alpha, ink in
                canvas.plot(x, y, glyph, alpha * opacity, ink)
            }
        result.finePlot = canvas.finePlot.map { plot in { plot($0, $1, $2, $3 * opacity, $4) } }
        return result
    }

    private static func drawOrbits(_ layout: Layout, in canvas: ASCIICanvas) {
        for planet in Planet.allCases {
            guard let path = paths[planet] else { continue }
            let points = path.map(layout.project)
            let opacity = planet == .earth ? 0.36 : 0.27
            if let trace = canvas.trace {
                trace(points, opacity, planet.ink)
            } else {
                for point in points {
                    canvas.plot(point.x, point.y, ".", opacity, planet.ink)
                }
            }
        }
    }

    private static func drawAsteroids(_ elapsed: Double, layout: Layout, in canvas: ASCIICanvas) {
        for i in 0..<113 {
            let grain = grainAt(i, -89)
            let angle = Double(i) * 2.399963 + elapsed * (0.013 + 0.002 * grain)
            let radius = 0.574 + 0.034 * grain
            let point = layout.project(CGPoint(x: radius * cos(angle), y: radius * sin(angle)))
            canvas.plot(point.x, point.y, ".", 0.11 + 0.13 * grain, .sand)
        }
    }

    private static func drawBody(_ body: Placement, elapsed: Double, sun: CGPoint, expansion: Double,
                                 hover: Double, in canvas: ASCIICanvas) {
        let planet = body.planet
        let radius = body.radius
        let center = body.center
        let phase = turn(elapsed / planet.spin)
        let sine = sin(phase)
        let cosine = cos(phase)
        let sunX = sun.x - center.x
        let sunY = sun.y - center.y
        let distance = max(0.001, hypot(sunX, sunY))
        let lightX = planet == .sun ? -0.64 : (1 - expansion) * 0.75 * sunX / distance - 0.64 * expansion
        let lightY = planet == .sun ? 0.28 : (1 - expansion) * 0.75 * sunY / distance + 0.28 * expansion

        let coarseWeight = canvas.finePlot == nil ? 1 : ramp(2.9, 4.5, radius / canvas.rowStep)
        let fineWeight = 1 - coarseWeight
        if fineWeight > 0 {
            let core = planet == .sun ? 0.48 : 0.43 + 0.10 * hover
            canvas.glow?(center, radius, core * fineWeight, planet.ink)
        }
        drawHalo(body, time: elapsed, expansion: expansion, hover: hover, in: canvas)
        if let ring = planet.rings { drawRings(ring, body: body, elapsed: elapsed, expansion: expansion, in: canvas) }
        let majorMoons = majorMoons(around: body, elapsed: elapsed, expansion: expansion, in: canvas)

        func drawSurface(spacing: Double, weight: Double,
                         plot: (Double, Double, Character, Double, ASCIIInk) -> Void) {
            scan(canvas, width: radius, height: radius, spacing: spacing) { x, y, grain in
                let u = x / radius
                let v = y / radius
                let d2 = u * u + v * v
                guard d2 <= 1 else { return }
                let surfacePoint = CGPoint(x: center.x + x, y: center.y + y)
                let feather = canvas.columnStep * spacing
                let visibility = majorMoons.reduce(1.0) { visible, moon in
                    guard moon.isFront, moon.radius > feather * 0.60 else { return visible }
                    return visible * outsideDisc(surfacePoint, center: moon.center, radius: moon.radius, feather: feather)
                }
                guard visibility > 0 else { return }
                let ringCoverage: Double
                if let ring = planet.rings {
                    let ringPoint = ring.coordinates(x, y, radius: radius)
                    ringCoverage = ringPoint.isFront && ring.contains(ringPoint.distance, for: planet)
                        ? 1 - 0.46 * ring.strength : 1
                } else { ringCoverage = 1 }
                let z = sqrt(1 - d2)
                let sunlit = lightX * u + lightY * v + 0.66 * z
                let illumination = ramp(-0.13, 0.87, sunlit)
                let limb = ramp(0.77, 1, d2)
                let sample: (opacity: Double, ink: ASCIIInk)
                let accentGlyph: Character?
                if planet == .earth {
                    let axisY = 0.987 * v + 0.161 * z
                    let axisZ = 0.987 * z - 0.161 * v
                    let earth = earthSurface(u: u * cosine + axisZ * sine, globeY: axisY,
                                             globeZ: axisZ * cosine - u * sine, sunlit: sunlit,
                                             illumination: illumination, limb: limb, grain: grain, elapsed: elapsed)
                    sample = (earth.opacity, earth.ink)
                    accentGlyph = earth.mark
                } else {
                    sample = planetSurface(planet, x: u * cosine + z * sine, y: v, z: z * cosine - u * sine,
                                           illumination: illumination,
                                           limb: limb, grain: grain, time: elapsed)
                    accentGlyph = nil
                }
                let tone = min(1, sample.opacity + fineWeight * 0.15 * (1 - 0.50 * illumination) + 0.10 * hover)
                let edge = 1 - ramp(0.88, 1.025, d2)
                let text = accentGlyph ?? glyph(tone, grain)
                plot(surfacePoint.x, surfacePoint.y, text, tone * visibility * edge * ringCoverage * weight, sample.ink)
            }
        }
        if fineWeight > 0, let finePlot = canvas.finePlot {
            drawSurface(spacing: 0.64, weight: fineWeight, plot: finePlot)
        }
        if coarseWeight > 0 {
            drawSurface(spacing: 1, weight: coarseWeight, plot: canvas.plot)
        }

        drawMoons(body, major: majorMoons, elapsed: elapsed, expansion: expansion, in: canvas)
    }

    private static func earthSurface(u: Double, globeY: Double, globeZ: Double, sunlit: Double, illumination: Double,
                                     limb: Double, grain: Double, elapsed: Double) -> (opacity: Double, ink: ASCIIInk, mark: Character?) {
        let longitude = atan2(u, globeZ) * 180 / .pi
        let latitude = asin(min(1, max(-1, globeY))) * 180 / .pi
        let tile = earthAtlas[atlasIndex(longitude, latitude)]
        let slow = elapsed * 0.045
        let winds = sin(21 * globeY + 10 * u + 14 * globeZ + slow)
            + 0.63 * sin(41 * globeY - 6 * u + 10 * globeZ - 0.7 * slow)
            + 0.34 * sin(25 * u + 7 * globeY - 28 * globeZ + 1.8 * slow)
        let cloud = ramp(0.82, 1.74, winds)
        let fog = ramp(0.50, 0.94, 0.50 + 0.50 * sin(11 * globeY - 8 * u + 5 * globeZ - 0.7 * slow))
        let night = 1 - ramp(-0.30, 0.20, sunlit)
        let storm = peak((elapsed + 3.6).truncatingRemainder(dividingBy: 17.6) - 0.70, 0.62)
        let stormCore = peak(hypot(u - 0.30, 1.4 * (globeY + 0.23)), 0.18)
        if cloud > 0.47 && stormCore > 0.05 && storm > 0 {
            let charge = min(0.9, 0.23 + 0.63 * storm * stormCore)
            return (max(illumination * 0.4, charge), .violet, "*")
        }
        if tile.lights > 0.13 && night > 0.18 {
            let lights = night * tile.lights * (0.59 + 0.41 * grain) * (0.94 - 0.41 * cloud)
            return (0.12 + 0.81 * lights + 0.10 * illumination, lights > 0.49 ? .cream : .gold, nil)
        }
        let rain = sin(42 * globeY + 8 * u - elapsed * 1.25)
        if cloud > 0.75 && rain > 0.62 && grain > 0.68 {
            return (0.20 + 0.25 * illumination, .cyan, "/")
        }
        if cloud > 0.59 || tile.terrain == .ice {
            return (0.13 + illumination * (0.51 + 0.29 * cloud) + fog * 0.03, sunlit > -0.03 ? .cream : .cyan, nil)
        }
        if limb > 0.48 && sunlit > -0.12 {
            return (0.18 + 0.31 * illumination + 0.17 * limb, .cyan, nil)
        }
        let currents = 0.5 + 0.5 * sin(19 * u + 10 * globeY - 12 * globeZ + slow)
        let ink: ASCIIInk
        let tone: Double
        switch tile.terrain {
        case .water:
            ink = currents > 0.69 && illumination > 0.35 ? .cyan : .blue
            tone = 0.33 + 0.18 * currents
        case .vegetation:
            ink = .green
            tone = 0.42 + 0.22 * currents
        case .dry:
            ink = .sand
            tone = 0.42 + 0.12 * currents
        case .ice:
            ink = .cream
            tone = 0.53
        }
        return (0.12 + (tone + fog * 0.08) * illumination + 0.08 * cloud, ink, nil)
    }

    private static func planetSurface(_ planet: Planet, x: Double, y: Double, z: Double, illumination: Double,
                                      limb: Double, grain: Double, time: Double) -> (Double, ASCIIInk) {
        let noise = sin(12 * x + 17 * y + 10 * z) * sin(18 * x - 5 * y - 16 * z)
        let drift = time * 0.048
        let atmosphere = sin(15 * y + 3 * x + 4 * z + drift)
        if planet == .sun {
            let fabric = 0.51 + 0.17 * sin(12 * x - 6 * y + 13 * z + drift)
                + 0.18 * noise + 0.14 * grain
            let highlight = ramp(0.47, 0.85, fabric)
            return (0.48 + fabric * 0.41 + limb * 0.08, highlight > 0.56 ? .solarHighlight : .solarGold)
        }

        let tone: Double
        let ink: ASCIIInk
        switch planet {
        case .mercury:
            let crater = hypot(x + 0.24, 1.3 * (y - 0.27))
            tone = 0.53 + 0.17 * noise + 0.25 * peak(crater - 0.33, 0.10)
            ink = .cream
        case .venus:
            tone = 0.62 + 0.14 * atmosphere + 0.13 * noise
            ink = atmosphere > 0.15 ? .gold : .cream
        case .mars:
            let desert = sin(8 * x + 9 * z + 4 * y) * cos(10 * y - 9 * z)
            tone = 0.46 + 0.23 * desert + 0.20 * abs(y)
            ink = abs(y) > 0.87 ? .cream : (desert > 0.29 ? .sand : .rose)
        case .jupiter:
            let bands = sin(19 * y + 0.73 * sin(8 * x + 7 * z) + drift)
            let storm = hypot(1.1 * (x + 0.20), 2.25 * (y + 0.32))
            tone = 0.55 + 0.16 * bands + 0.10 * noise + 0.13 * peak(storm - 0.12, 0.12)
            ink = storm < 0.22 && z > -0.18 ? .rose : (bands > 0.25 ? .cream : .sand)
        case .saturn:
            let banding = sin(17 * y + 0.21 * noise)
            tone = 0.57 + 0.13 * banding + 0.10 * atmosphere
            ink = banding > 0.43 ? .cream : .gold
        case .uranus:
            let slant = 0.6 * y - 0.8 * x
            tone = 0.57 + 0.12 * sin(14 * slant + 0.33 * noise)
            ink = slant > 0.15 ? .cyan : .green
        case .neptune:
            let weather = sin(18 * y - 3 * x + drift)
            tone = 0.54 + 0.15 * weather + 0.12 * noise
            ink = weather > 0.40 ? .cyan : .blue
        case .sun, .earth:
            tone = 0.54
            ink = planet.ink
        }
        let brighterRim = planet == .venus || planet == .uranus || planet == .neptune
        return (0.12 + tone * illumination * (0.92 + 0.18 * grain) + limb * (brighterRim ? 0.14 : 0.08), ink)
    }

    private static func drawRings(_ ring: Ring, body: Placement, elapsed: Double, expansion: Double,
                                  in canvas: ASCIICanvas) {
        let radius = body.radius
        let planet = body.planet
        let lanes: [Double]
        switch planet {
        case .saturn: lanes = [1.29, 1.43, 1.59, 1.76, 1.86, 2.07, 2.17, 2.24]
        case .jupiter: lanes = [1.49, 1.74]
        case .uranus: lanes = [1.67, 1.96]
        default: lanes = [1.75, 2.27]
        }
        let tiltCos = cos(ring.tilt), tiltSin = sin(ring.tilt)
        func project(_ angle: Double, at lane: Double) -> (point: CGPoint, front: Bool) {
            let u = lane * radius * cos(angle)
            let v = lane * radius * ring.flattening * sin(angle)
            return (CGPoint(x: body.center.x + u * tiltCos - v * tiltSin,
                            y: body.center.y + u * tiltSin + v * tiltCos), v < 0)
        }
        let overviewCount = planet == .saturn ? 124 : 64
        let closeupCount = planet == .saturn ? 370 : 175
        let feather = 0.8 * canvas.columnStep
        let plot = canvas.finePlot ?? canvas.plot
        for index in 0..<closeupCount {
            let appearance = index < overviewCount ? 1 : ramp(0.16, 0.82, expansion)
            guard appearance > 0 else { continue }
            let dust = grainAt(index, 473)
            let size = grainAt(index, 291)
            let band = lanes[index % lanes.count]
            let spread = planet == .saturn ? 0.047 : 0.032
            let distance = band + (dust - 0.5) * 2 * spread
            guard ring.contains(distance, for: planet) else { continue }
            // Faster particles follow the inner bands of the same inclined ring plane.
            let period = 20 * pow(distance / ring.inner, 1.5)
            let angle = turn(elapsed / period + Double(index) * 0.618033989)
            let sample = project(angle, at: distance)
            let coverage = sample.front ? 1 : outsideDisc(sample.point, center: body.center, radius: radius, feather: feather)
            guard coverage > 0 else { continue }
            let brightness = (0.20 + 0.56 * size + 0.12 * expansion) * (0.56 + 0.44 * ring.strength)
            let ink: ASCIIInk = size > 0.61 ? .cream : planet.ink
            let mark: Character = size > 0.94 ? "*" : size > 0.77 ? "+" : size > 0.57 ? ":" : "."
            plot(sample.point.x, sample.point.y, mark, brightness * coverage * appearance, ink)
        }
    }

    private static func drawHalo(_ body: Placement, time: Double, expansion: Double, hover: Double,
                                 in canvas: ASCIICanvas) {
        let isSun = body.planet == .sun
        let strength = isSun ? 0.25 + 0.025 * sin(time * 0.22) : 0.18 - 0.03 * expansion
        canvas.glow?(body.center, body.radius * (isSun ? 1.92 : 1.44), strength, body.planet.ink)
        if hover > 0 {
            let size = max(body.radius * 2.35, canvas.rowStep * 2.7)
            canvas.glow?(body.center, size, 0.41 * hover, body.planet.ink)
        }
        let atmosphere = body.planet != .mercury && body.planet != .mars ? ramp(0.16, 0.93, expansion) : 0
        let extra = isSun ? 46 : 47
        let base = isSun ? 46 : 0
        for i in 0..<(base + extra) {
            let presence = i < base ? 1 : (isSun ? expansion : atmosphere)
            guard presence > 0 else { continue }
            let grain = grainAt(i, 173)
            let angle = Double(i) * 2.399963 + 0.052 * time
            let blow = sin(3 * angle + time * 0.18)
            let distance = body.radius * (1.06 + (isSun ? 0.30 : 0.11) * grain + 0.043 * blow)
            let brightness = (isSun ? 0.18 : 0.10) + (isSun ? 0.23 : 0.11) * grain
            canvas.plot(body.center.x + distance * cos(angle), body.center.y + distance * sin(angle),
                        grain > 0.68 && isSun ? ":" : ".", brightness * presence, body.planet.ink)
        }
    }

    private static func majorMoons(around body: Placement, elapsed: Double, expansion: Double,
                                   in canvas: ASCIICanvas) -> [MoonPlacement] {
        let planet = body.planet
        let radius = body.radius
        let base = (planet.rings?.outer ?? 1) + 0.25
        return (0..<planet.moons.major).map { index in
            let isEarth = planet == .earth
            let first = isEarth ? 1.53 : base
            let axis = first + 0.42 * Double(index)
            let period = (isEarth ? 27.3 : 13.7) * pow(axis / first, 1.5)
            let eccentricity = isEarth ? 0.055 : 0.025 + 0.06 * grainAt(index, 151)
            let tilt = (planet.rings?.tilt ?? 0.14) + 0.13 * Double(index)
            let opening = 0.285 + 0.055 * Double(index)
            let orbit = Orbit(radius * axis, eccentricity, period, turn(0.21 + 0.37 * Double(index)), 0.19)
            let path = SatelliteOrbit(orbit: orbit, opening: opening, tilt: tilt)
            let guide = isEarth ? 0.11 * (1 - expansion) : 0
            if let trace = canvas.trace, guide > 0.015 {
                var segment: [CGPoint] = []
                for i in 0...72 {
                    let sample = path.project(orbit.position(anomaly: turn(Double(i) / 72)))
                    let point = CGPoint(x: body.center.x + sample.point.x, y: body.center.y + sample.point.y)
                    if sample.front || outsideDisc(point, center: body.center, radius: radius, feather: 0) > 0 {
                        segment.append(point)
                    } else if !segment.isEmpty {
                        trace(segment, guide, .cream)
                        segment.removeAll(keepingCapacity: true)
                    }
                }
                if !segment.isEmpty { trace(segment, guide, .cream) }
            }
            let sample = path.project(orbit.position(at: elapsed))
            let moonRadius = radius * (isEarth ? 0.264 : max(0.046, 0.08 - 0.007 * Double(index)))
            return MoonPlacement(center: CGPoint(x: body.center.x + sample.point.x, y: body.center.y + sample.point.y),
                                 radius: moonRadius, isFront: sample.front)
        }
    }

    private static func drawMoons(_ body: Placement, major: [MoonPlacement], elapsed: Double,
                                  expansion: Double, in canvas: ASCIICanvas) {
        let planet = body.planet
        let radius = body.radius
        let moons = planet.moons
        let outerRing = planet.rings?.outer ?? 1
        let feather = 0.9 * canvas.columnStep
        let plot = canvas.finePlot ?? canvas.plot
        for moon in major {
            let centerCoverage = moon.isFront ? 1 : outsideDisc(moon.center, center: body.center, radius: radius,
                                                                 feather: max(feather, 2 * moon.radius))
            let detail = ramp(0.54, 1.45, moon.radius / canvas.rowStep)
            if centerCoverage > 0 && detail < 1 {
                plot(moon.center.x, moon.center.y, planet == .earth ? "o" : "+",
                     (planet == .earth ? 0.88 : 0.72) * centerCoverage * (1 - detail), .cream)
            }
            if detail > 0 {
                let distance = hypot(moon.center.x - body.center.x, moon.center.y - body.center.y)
                if moon.isFront || distance + moon.radius + feather * 0.5 > radius {
                    drawMoon(moon, around: body, opacity: detail, in: canvas)
                }
            }
        }

        let overviewCount = min(moons.minor, moons.major * 5)
        for index in 0..<moons.minor {
            let presence = index < overviewCount ? 1 : ramp(0.25, 0.83, expansion)
            guard presence > 0 else { continue }
            let grain = grainAt(index, 41 + moons.minor)
            let distance = outerRing + 0.22 + 0.78 * grain
            let orbit = Orbit(radius * distance, 0.035 + 0.08 * grain, 20 * pow(distance, 1.5),
                              turn(Double(index) * 0.618033989), grain * 0.75)
            let path = SatelliteOrbit(orbit: orbit, opening: 0.31 + 0.22 * grain,
                                      tilt: (planet.rings?.tilt ?? 0.08) + 0.55 * (grain - 0.5))
            let sample = path.project(orbit.position(at: elapsed))
            let point = CGPoint(x: body.center.x + sample.point.x, y: body.center.y + sample.point.y)
            let coverage = sample.front ? 1 : outsideDisc(point, center: body.center, radius: radius, feather: feather)
            plot(point.x, point.y, grain > 0.86 ? ":" : ".", (0.16 + 0.16 * grain) * coverage * presence, .cream)
        }
    }

    private static func outsideDisc(_ point: CGPoint, center: CGPoint, radius: Double, feather: Double) -> Double {
        let distance = hypot(point.x - center.x, point.y - center.y) - radius
        return feather > 0 ? ramp(-feather * 0.5, feather * 0.5, distance) : (distance >= 0 ? 1 : 0)
    }

    private static func drawMoon(_ moon: MoonPlacement, around body: Placement, opacity: Double, in canvas: ASCIICanvas) {
        let radius = moon.radius
        let center = moon.center
        let feather = 0.92 * canvas.columnStep
        let fine = radius < 2.8 * canvas.rowStep ? canvas.finePlot : nil
        let plot = fine ?? canvas.plot
        let spacing = fine == nil ? 1.0 : 0.64
        scan(canvas, width: radius, height: radius, spacing: spacing) { x, y, grain in
            let u = x / radius
            let v = y / radius
            let squared = u * u + v * v
            guard squared <= 1 else { return }
            let point = CGPoint(x: center.x + x, y: center.y + y)
            let coverage = moon.isFront ? 1 : outsideDisc(point, center: body.center, radius: body.radius,
                                                          feather: feather * spacing)
            guard coverage > 0 else { return }
            let daylight = ramp(-0.22, 0.86, -0.72 * u + 0.21 * v + 0.66 * sqrt(1 - squared))
            let maria = peak(hypot(u + 0.32, 1.3 * (v - 0.18)), 0.59)
                + 0.48 * peak(hypot(1.3 * (u - 0.23), v + 0.43), 0.43)
            let texture = 0.70 - 0.24 * maria + 0.12 * grain
            let brightness = 0.17 + daylight * texture
            let limb = 1 - ramp(0.83, 1.03, squared)
            plot(point.x, point.y, glyph(brightness, grain), brightness * coverage * limb * opacity, .cream)
        }
    }

    private static func drawStars(_ elapsed: Double, in canvas: ASCIICanvas, bodies: [Placement]) {
        let spacing = max(0.23, 7.3 * canvas.columnStep, 4.3 * canvas.rowStep)
        let width = max(0, canvas.halfWidth - 2.0 * canvas.columnStep)
        let height = max(0, canvas.halfHeight - 1.1 * canvas.rowStep)
        let columns = Int(width / spacing)
        let rows = Int(height / spacing)
        for row in -rows...rows {
            for column in -columns...columns {
                let grain = grainAt(column + 53, row + 79)
                guard grain > 0.22 else { continue }
                let x = (Double(column) + (grainAt(column + 277, row - 31) - 0.5) * 0.83) * spacing
                let y = (Double(row) + (grainAt(column - 151, row + 137) - 0.5) * 0.83) * spacing
                guard abs(x) < width, abs(y) < height,
                      !bodies.contains(where: { hypot(x - $0.center.x, y - $0.center.y) < $0.radius * 1.12 }) else { continue }
                let shimmer = 0.87 + 0.13 * cos(elapsed * 0.19 + 10 * grain)
                let brightness = (0.14 + 0.24 * grain) * shimmer
                let character: Character = grain > 0.97 ? "+" : grain > 0.87 ? "'" : "."
                canvas.plot(x, y, character, brightness, grain > 0.57 ? .cream : .blueStarlight)
            }
        }
    }

    // Use the same cell lattice relative to the body's center on every frame.
    private static func scan(_ canvas: ASCIICanvas, width: Double, height: Double,
                             spacing: Double = 1, draw: (Double, Double, Double) -> Void) {
        let width = min(width, canvas.halfWidth)
        let height = min(height, canvas.halfHeight)
        let estimatedCells = 4 * width * height / (canvas.columnStep * canvas.rowStep)
        let spacing = max(spacing, sqrt(estimatedCells / 2_650))
        let dx = canvas.columnStep * spacing
        let dy = canvas.rowStep * spacing
        let columns = Int(width / dx)
        let rows = Int(height / dy)
        for row in -rows...rows {
            for column in -columns...columns {
                draw(Double(column) * dx, Double(row) * dy, grainAt(column, row))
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
        let density = brightness + (grain - 0.5) * 0.15
        if density > 0.83 { return grain > 0.40 ? "@" : "#" }
        if density > 0.64 { return grain > 0.25 ? "#" : "%" }
        if density > 0.46 { return grain > 0.48 ? "*" : "+" }
        if density > 0.33 { return grain > 0.46 ? "+" : ":" }
        if density > 0.22 { return grain > 0.57 ? "-" : ":" }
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
