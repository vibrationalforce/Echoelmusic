import Foundation

/// A dish of water on a speaker (the earlier app's `FaradayDish`, ported as its proven core): the
/// surface answers a vertical drive at HALF the drive frequency (Faraday, 1831; Benjamin–Ursell
/// 1954), and the wavenumber that survives obeys the gravity–capillary relation
/// `ω² = (g·k + σ·k³/ρ)·tanh(k·h)` with `ω = 2π·f/2`. The drive's acceleration against the
/// viscous threshold `8·ν·k·ω / tanh(k·h)` decides whether a pattern appears at all — silence is
/// a mirror — and the share of capillary restoring force chooses square (gravity side) or
/// hexagonal (capillary side) lattices. Pure; valid for ONE driving frequency (a chord forces
/// combination tongues no superposition reproduces), which is why the Field drives it with the
/// strongest partial only.
public enum FaradayDish {
    /// Water at room temperature in a shallow dish, 3 mm deep.
    public struct Fluid: Equatable, Sendable {
        public var surfaceTension: Double
        public var density: Double
        public var kinematicViscosity: Double
        public var depth: Double

        public static let water = Fluid(surfaceTension: 0.0728, density: 998.0,
                                        kinematicViscosity: 1.0e-6, depth: 0.003)
    }

    /// What the surface does under one drive.
    public struct Response: Equatable, Sendable {
        /// The surface's own frequency: half the drive's.
        public var responseHz: Double
        /// Radians per metre.
        public var wavenumber: Double
        /// The capillary share of the restoring force, 0 (gravity) … 1 (surface tension).
        public var capillaryFraction: Double
        /// 0 below the threshold (a flat mirror) … 1 at a full lattice.
        public var patternStrength: Double
    }

    public static let gravity = 9.81
    public static let driveHzRange: ClosedRange<Double> = 20...20_000
    /// The acceleration of the speaker cone at full drive, m/s²: a choice (a small speaker, loud).
    public static let speakerAccelerationAtFullDrive = 200.0
    /// The excess over threshold at which the lattice is fully formed.
    public static let saturationExcess = 1.0
    static let bisectionSteps = 64
    public static let squareLatticeCapillaryFraction = 0.90
    public static let hexagonalLatticeCapillaryFraction = 0.985

    static func omegaSquared(wavenumber k: Double, fluid: Fluid) -> Double {
        (gravity * k + fluid.surfaceTension * k * k * k / fluid.density) * Foundation.tanh(k * fluid.depth)
    }

    /// The wavenumber whose waves ring at `responseHz`, by bisection over ten decades.
    public static func wavenumber(responseHz: Double, fluid: Fluid = .water) -> Double? {
        guard responseHz.isFinite, responseHz > 0 else { return nil }
        let omega = 2 * Double.pi * responseHz
        let target = omega * omega
        var low = 1e-3, high = 1e7
        for _ in 0..<bisectionSteps {
            let middle = (low * high).squareRoot()
            if omegaSquared(wavenumber: middle, fluid: fluid) < target { low = middle } else { high = middle }
        }
        return (low * high).squareRoot()
    }

    /// The surface under a drive of `driveHz` at `drive` (0 … 1 of full); nil for no frequency.
    public static func response(driveHz: Double, drive: Double, fluid: Fluid = .water) -> Response? {
        guard driveHz.isFinite, driveHz > 0 else { return nil }
        let hertz = Swift.min(Swift.max(driveHz, driveHzRange.lowerBound), driveHzRange.upperBound)
        let level = drive.isFinite ? Swift.min(Swift.max(drive, 0), 1) : 0
        let responseHz = hertz / 2
        guard let k = wavenumber(responseHz: responseHz, fluid: fluid), k > 0 else { return nil }
        let gravityTerm = gravity * k
        let capillaryTerm = fluid.surfaceTension * k * k * k / fluid.density
        let omega = 2 * Double.pi * responseHz
        let threshold = 8 * fluid.kinematicViscosity * k * omega / Foundation.tanh(k * fluid.depth)
        let excess = level * speakerAccelerationAtFullDrive / threshold - 1
        let strength = excess <= 0 ? 0 : Swift.min(1, (excess / saturationExcess).squareRoot())
        return Response(responseHz: responseHz, wavenumber: k,
                        capillaryFraction: capillaryTerm / (gravityTerm + capillaryTerm),
                        patternStrength: strength)
    }

    /// 0 = square lattice, 1 = hexagonal, smoothly between the two capillary fractions.
    public static func latticeHexagonality(capillaryFraction: Double) -> Double {
        guard capillaryFraction.isFinite else { return 0 }
        let span = hexagonalLatticeCapillaryFraction - squareLatticeCapillaryFraction
        let t = Swift.min(Swift.max((capillaryFraction - squareLatticeCapillaryFraction) / span, 0), 1)
        return t * t * (3 - 2 * t)
    }
}

/// The four looks the earlier app's Field proved on stage — Dish, Water, Aurora, Depth — as pure
/// functions on the CPU, the same arithmetic the Metal shader runs (`FieldShader.field`), so the
/// flash law can be measured here, frame by frame, without a GPU. Every look returns a scalar
/// field 0 … 1; the picture's light is `FieldPulse.ambient + (1 − ambient) · energy`, coloured by
/// the key's tone like the rings and the plate.
///
/// The rates that move a look are its `phase` multipliers on the song's bar phase (capped at
/// `FieldPulse.maximumRateHz` turns a second): Dish 0.4, Water 0.4 (its fastest wave 1.7× that),
/// Aurora 0.25, Depth 0.30 — each under one hertz of drift, and none squares its phase.
public enum FieldLook {
    /// Shader literals: written from these numbers so the GPU cannot drift from the CPU mirror.
    public static let dishPhaseRate = 0.4
    public static let waterPhaseRate = 0.4
    /// 0.35 until 2026-11-06: at full level the curtains' sway alone flashed a point seven times
    /// a second (simulated per pixel); at 0.25 it is five, and 0.25 · 100 turns is still whole.
    public static let auroraPhaseRate = 0.25
    public static let depthPhaseRate = 0.30
    /// How much water the window shows edge to edge, metres: a macro view of the dish (a choice).
    public static let dishWindowMetres = 0.024
    /// The dish lattice's spatial frequency in the shader's coordinate, radians per unit: below 3
    /// a ripple is wider than the dish; above the ceiling it aliases on a phone's pixels.
    public static let dishKRange: ClosedRange<Double> = 3...110
    /// The pitch the water and aurora are anchored at: their scale at middle C.
    public static let anchorHz = 261.63
    /// Depth caustics: the focus number at a full lattice, the intensity ceiling, three depths.
    public static let depthFocusNumber = 3.0
    /// The ceiling equals `depthFullBright` (8 until 2026-11-06): a focus peak then reaches full
    /// light instead of spiking eight times past it and clipping, which flashed under a breath.
    public static let depthIntensityCeiling = 2.5
    public static let depthFullBright = 2.5
    public static let depthFocusRatios = SIMD3<Double>(1.0, 1.7, 2.89)
    public static let depthWeights = SIMD3<Double>(1.0, 0.55, 0.30)

    /// The moiré: two gratings at 0.2 rad to each other, each line this share of its period wide.
    public static let moireTilt = 0.2
    public static let moireLineWidth = 0.08
    /// How bright the two gratings light together, over the ambient.
    public static let moireGain = 0.45

    /// The thin film (`FieldPattern.film`): water's refractive index; its thickness in nanometres
    /// from the top of the picture to the bottom, the swirls' and the sound's ripple's depth
    /// (the ripple at full level); the share of the song's drift it moves at
    /// (`FieldLookMotion.Shown.filmPhase`). Measured in a simulation of the shader at full level,
    /// the song's fastest drift and the ripple sweeping (aspect 1 to 2.4): at most three light
    /// transitions a second at any point, against the law's six.
    public static let filmIndex = 1.33
    public static let filmThinnest = 10.0
    public static let filmThickest = 700.0
    public static let filmSwirlDepth = 40.0
    public static let filmRippleDepth = 35.0
    public static let filmPhaseRate = 0.15
    /// The water's net and the thin film's ripple: their wavenumber range (radians per unit) and
    /// how fast it may change — at the picture's farthest point (`rippleFarthest` units from the
    /// centre) a band then moves at most 0.8 bands a second when the pitch changes, slow enough
    /// that no point flashes. The dish's lattice (`FieldLookMotion.Shown.dishK`) moves at most
    /// as fast. Before 2026-11-06 the water's net and the lattice followed the pitch's 0.3 s and
    /// 0.4 s glides: at full level a jump of the pitch swept 20 to 45 bands a second across a
    /// point (simulated per pixel).
    public static let rippleKRange: ClosedRange<Double> = 3...24
    public static let rippleFarthest = 2.5
    public static let rippleKRate = 0.8 * 2 * Double.pi / rippleFarthest
    /// The aurora's ray count range and how fast it may change, rays a second (the heard pitch's,
    /// 3·f / 261.63): a faster re-spacing slid the rays across a point many times a second.
    public static let auroraRayRange: ClosedRange<Double> = 2...14
    public static let auroraRayRate = 0.5

    /// The aurora's ray count for a pitch.
    public static func auroraRays(toneHz: Double) -> Double {
        let hertz = toneHz.isFinite ? Swift.max(toneHz, 20) : anchorHz
        return clamp(3 * hertz / anchorHz, auroraRayRange.lowerBound, auroraRayRange.upperBound)
    }
    /// The wavelengths the light is summed over, nanometres, and the gain that balances a thick
    /// film to a pale grey.
    public static let filmFirstWavelength = 410.0
    public static let filmWavelengthStep = 40.0
    public static let filmWavelengthCount = 8
    public static var filmWavelengths: [Double] {
        (0..<filmWavelengthCount).map { filmFirstWavelength + Double($0) * filmWavelengthStep }
    }
    public static let filmGain = 1.0

    // MARK: - The looks, as the shader writes them

    /// A wavelength's colour in linear sRGB, 0 … 1 (the shader's `wavelengthToRGB`), from the one
    /// definition in `ToneLight.spectrum(nanometres:)`.
    static func spectrum(_ wavelength: Double) -> SIMD3<Double> {
        let c = ToneLight.spectrum(nanometres: wavelength)
        return SIMD3(c.red, c.green, c.blue)
    }

    /// The ripple's wavenumber for a pitch, as the water's spacing (k ∝ f^⅔), in `rippleKRange`.
    public static func rippleK(toneHz: Double) -> Double {
        let hertz = toneHz.isFinite ? Swift.max(toneHz, 20) : anchorHz
        return clamp(5.5 * pow(hertz / anchorHz, 0.6666667), rippleKRange.lowerBound, rippleKRange.upperBound)
    }

    /// The film's thickness in nanometres at (`x`, `y`) in the shader's coordinate (y up): it
    /// drains, so it is thinnest at the top; two slow swirls move it; a ring ripple of wavenumber
    /// `k` (the sounding pitch's, rate-limited: `FieldLookMotion.Shown.rippleK`) is as deep as the
    /// level. `phase` is the film's own (radians); every term turns a whole number of times per
    /// 2π, so the wrap of `filmPhase` never shows. Never below zero.
    public static func filmThickness(x: Double, y: Double, k: Double, phase: Double, level: Double) -> Double {
        let t = phase
        let drained = smoothstep(1.2, -1.2, y)
        var d = filmThinnest + (filmThickest - filmThinnest) * drained * drained
        d += filmSwirlDepth * (0.6 * sin(1.7 * x + 0.9 * y + t) + 0.4 * sin(2.3 * y - 1.3 * x - t))
        d += filmRippleDepth * clamp(level, 0, 1) * sin(k * (x * x + y * y).squareRoot() - t)
        return Swift.max(0, d)
    }

    /// The colour a film `nanometres` thick reflects at normal incidence: each wavelength by
    /// sin²(2π·n·d/λ) — the reflection off the back face is half a wave behind the front's, so a
    /// film far thinner than light is black — summed over `filmWavelengths` and balanced per
    /// channel, so a thick film averages a pale grey (each channel near `filmGain` / 2).
    public static func filmColour(nanometres: Double) -> SIMD3<Double> {
        var sum = SIMD3<Double>(repeating: 0), white = SIMD3<Double>(repeating: 0)
        for wavelength in filmWavelengths {
            let s = spectrum(wavelength)
            let r = sin(2 * Double.pi * filmIndex * Swift.max(0, nanometres) / wavelength)
            sum += s * (r * r)
            white += s
        }
        let c = sum / SIMD3(Swift.max(white.x, 1e-6), Swift.max(white.y, 1e-6), Swift.max(white.z, 1e-6)) * filmGain
        return SIMD3(clamp(c.x, 0, 1), clamp(c.y, 0, 1), clamp(c.z, 0, 1))
    }

    /// The film's colour at (`u`, `v`) before the level's light and the ambient (the shader's
    /// `filmColour`).
    static func film(u: Double, v: Double, aspect: Double, k: Double, filmPhase: Double, level: Double) -> SIMD3<Double> {
        let x = (u - 0.5) * 2 * aspect, y = (v - 0.5) * 2
        let d = filmThickness(x: x, y: y, k: k, phase: filmPhase * 2 * Double.pi, level: level)
        return filmColour(nanometres: d)
    }

    /// Two thin line gratings, spatial frequencies `k1` and `k2` (radians per unit), the second
    /// tilted and moved by `phase` turns of its own period: where the lines fall together the
    /// moiré shows, and only the second grating moves, so no point changes faster than its drift.
    public static func moire(x: Double, y: Double, k1: Double, k2: Double, phase: Double) -> Double {
        func line(_ coordinate: Double, _ k: Double, _ shift: Double) -> Double {
            let t = coordinate * k / (2 * Double.pi) - shift
            let f = t - t.rounded(.down)
            let distance = Swift.min(f, 1 - f)
            return 1 - smoothstep(0, moireLineWidth, distance)
        }
        let tilted = x * Foundation.cos(moireTilt) + y * Foundation.sin(moireTilt)
        // The lit share of the two (max): where the lines fall together they cover less, so the
        // fringes carry light — a plain sum would hold none, only crossings.
        return clamp(2 * moireGain * Swift.max(line(x, k1, 0), line(tilted, k2, phase)), 0, 1)
    }

    /// A dish of water lit from above: a square or hexagonal standing lattice of wavenumber `k`
    /// focusing the lamp into a caustic net; at `strength` 0 a still mirror with the lamp in it.
    public static func dish(x: Double, y: Double, k: Double, strength: Double, hex: Double,
                            phase: Double, coherence: Double) -> Double {
        let square = 0.5 * (cos(x * k) + cos(y * k))
        let d2 = -0.5 * x + 0.8660254 * y, d3 = -0.5 * x - 0.8660254 * y
        let hexagonal = (cos(x * k) + cos(d2 * k) + cos(d3 * k)) * 0.3333
        let height = mix(square, hexagonal, hex)
        let breathe = 0.85 + 0.15 * sin(phase * dishPhaseRate)
        let lens = clamp(0.88 * strength * breathe, 0, 0.88)
        let caustic = (1 - lens) / (1 - lens * height)
        let net = pow(clamp(caustic, 0, 1), mix(1.5, 3.0, coherence))
        let mirror = 0.55 + 0.30 * exp(-(x * x + y * y) * 2.5)
        return clamp(mix(mirror, net, clamp(strength, 0, 1)), 0, 1)
    }

    /// Crossing wave trains on a pool floor; spacing ∝ f^⅔ (the capillary branch), anchored at
    /// middle C; the breath is the drive's amplitude, the coherence sharpens the filaments.
    /// `k` is the net's spacing: the heard pitch's, rate-limited (`FieldLookMotion.Shown.rippleK`).
    public static func water(x: Double, y: Double, k: Double, phase: Double,
                             coherence: Double, breath: Double) -> Double {
        let t = phase * waterPhaseRate
        let scale = clamp(k, rippleKRange.lowerBound, rippleKRange.upperBound)
        var wave = sin(x * scale + t) * cos(y * (scale * 0.818) - t * 0.7)
        wave += sin((x * x + y * y).squareRoot() * (scale * 1.545) - t * 1.1)
        wave += sin((x + y) * (scale * 0.727) + t * 0.5)
        let net = clamp(0.5 + mix(0.12, 0.24, breath) * wave, 0, 1)
        return pow(net, mix(3.0, 6.0, coherence))
    }

    /// A unit-peak Chapman production profile: the height a curtain of light is brightest at.
    static func chapman(_ u: Double) -> Double {
        let e = exp(-clamp(u, -6, 40))
        return exp(clamp(1 - u - e, -30, 0))
    }

    /// Two curtains with a sharp lower edge; rays spaced by the pitch; the breath swells them.
    /// `rays` is the ray count: the heard pitch's, rate-limited (`FieldLookMotion.Shown.auroraRays`).
    public static func aurora(x: Double, y: Double, rays: Double, phase: Double,
                              coherence: Double, breath: Double) -> Double {
        let t = phase * auroraPhaseRate
        let wave = sin(x * 2.2 + t) * 0.35 + sin(x * 4.7 - t * 0.6) * 0.15
        let height = mix(0.30, 0.14, clamp(coherence, 0, 1))
        let curtain = chapman((y - wave) / height)
        let wave2 = sin(x * 3.1 - t * 0.8) * 0.30
        let curtain2 = chapman((y + 0.4 - wave2) / (height * 1.35))
        let ray = 0.72 + 0.28 * cos(x * clamp(rays, auroraRayRange.lowerBound, auroraRayRange.upperBound) * 6.2831853)
        let swell = 0.80 + 0.20 * clamp(breath, 0, 1)
        return clamp((curtain + curtain2 * 0.6) * ray * swell, 0, 1)
    }

    /// The dish's surface from below: the light it focuses on the floor at three depths.
    public static func depth(x: Double, y: Double, phase: Double, coherence: Double, breath: Double,
                             k: Double, strength: Double) -> Double {
        let cxx = -0.5 * cos(x * k), cyy = -0.5 * cos(y * k)
        let breathe = 0.85 + 0.15 * sin(phase * depthPhaseRate)
        let sink = mix(0.8, 1.2, clamp(breath, 0, 1))
        let phi = depthFocusNumber * clamp(strength, 0, 1) * breathe * sink
        var lit = 0.0
        for index in 0..<3 {
            let focus = phi * depthFocusRatios[index]
            let determinant = (1 + focus * cxx) * (1 + focus * cyy)
            lit += depthWeights[index] * Swift.min(1 / Swift.max(Swift.abs(determinant), 1 / depthIntensityCeiling),
                                                   depthIntensityCeiling)
        }
        let net = clamp(lit / depthWeights.sum() / depthFullBright, 0, 1)
        return pow(net, mix(1.0, 1.6, coherence))
    }

    // MARK: - The picture's light, as the shader composes it

    /// The light at (`u`, `v`) — the picture's own coordinates, 0 … 1 from the bottom left — of
    /// `pattern` in a frame of `aspect`, before the tone's colour: what the flash law measures.
    /// `turns` is the look's phase (`FieldLookMotion.Shown.turns`). The plate's
    /// mirror is its continuous sand (the shader's grains sample it).
    public static func light(_ pattern: FieldPattern, u: Double, v: Double, aspect: Double,
                             field: FieldMotion.Shown, look: FieldLookMotion.Shown,
                             plate: ChladniMotion.Shown, turns: Double) -> Double {
        // The kaleidoscope folds where every look but the plate and the weave reads; a change fades.
        let read = FieldFold.folds(pattern) ? FieldFold.fold(u: u, v: v, aspect: aspect, segments: look.fold) : (u: u, v: v)
        let unfolded = drawnLight(pattern, u: read.u, v: read.v, aspect: aspect, field: field, look: look,
                                  plate: plate, turns: turns)
        return unfolded * clamp(look.foldLight, 0, 1)
    }

    /// `light` at a point read as it is, before the fold and its fade.
    static func drawnLight(_ pattern: FieldPattern, u: Double, v: Double, aspect: Double,
                           field: FieldMotion.Shown, look: FieldLookMotion.Shown,
                           plate: ChladniMotion.Shown, turns: Double) -> Double {
        let ambient = FieldPulse.ambient
        switch pattern {
        case .colourClouds:
            return FieldColourClouds.colour(u: u, v: v, aspect: aspect, shown: look.clouds).luminance
        case .chladni:
            let side = Swift.min(aspect, 1) * 0.92
            let px = (u * aspect - 0.5 * aspect) / side + 0.5, py = (v - 0.5) / side + 0.5
            guard (0...1).contains(px), (0...1).contains(py) else { return 0 }
            return plate.luminance(x: px, y: py)
        case .rings:
            return ambient + (1 - ambient) * ringsEnergy(u: u, v: v, aspect: aspect, field: field, turns: turns)
        case .weave:
            let energy = BarWeave.light(u: u, v: v, aspect: aspect, position: look.weavePosition, seed: look.weaveSeed,
                                        level: field.levelLight, strength: look.weaveLight)
            return ambient + (1 - ambient) * energy
        case .film:
            // Its light is its colour's luminance (Rec. 709), lit as the shader lights it.
            let c = film(u: u, v: v, aspect: aspect, k: look.rippleK, filmPhase: look.filmPhase, level: field.levelLight)
            let luminance = 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
            let d = ((u * aspect - 0.5 * aspect) * (u * aspect - 0.5 * aspect) + (v - 0.5) * (v - 0.5)).squareRoot()
            let energy = clamp(smoothstep(1.6, 0, d) * (0.35 + 0.65 * clamp(field.levelLight, 0, 1)), 0, 1)
            return luminance * (ambient + (1 - ambient) * energy)
        case .moire:
            let d = ((u * aspect - 0.5 * aspect) * (u * aspect - 0.5 * aspect) + (v - 0.5) * (v - 0.5)).squareRoot()
            let x = (u - 0.5) * 2 * aspect, y = (v - 0.5) * 2
            let vignette = smoothstep(1.6, 0, d)
            let energy = clamp(moire(x: x, y: y, k1: look.moireK1, k2: look.moireK2, phase: look.moirePhase) * vignette, 0, 1)
            return ambient + (1 - ambient) * energy
        case .dish, .water, .aurora, .depth:
            let d = ((u * aspect - 0.5 * aspect) * (u * aspect - 0.5 * aspect) + (v - 0.5) * (v - 0.5)).squareRoot()
            let x = (u - 0.5) * 2 * aspect, y = (v - 0.5) * 2
            let phase = turns * 2 * Double.pi
            let coherence = clamp(field.coherence, 0, 1), breath = clamp(field.breath, 0, 1)
            let value: Double = switch pattern {
            case .dish: dish(x: x, y: y, k: look.dishK, strength: look.dishStrength, hex: look.dishHex,
                             phase: phase, coherence: coherence)
            case .water: water(x: x, y: y, k: look.rippleK, phase: phase, coherence: coherence, breath: breath)
            case .aurora: aurora(x: x, y: y, rays: look.auroraRays, phase: phase, coherence: coherence, breath: breath)
            default: depth(x: x, y: y, phase: phase, coherence: coherence, breath: breath,
                           k: look.dishK, strength: look.dishStrength)
            }
            let spread = 0.85 + 0.35 * breath
            let vignette = smoothstep(0.9 + 0.5 * spread, 0, d)
            let energy = clamp(value * vignette * (0.35 + 0.65 * clamp(field.levelLight, 0, 1)), 0, 1)
            return ambient + (1 - ambient) * energy
        }
    }

    /// The rings' energy (`field_fragment`'s rings branch), for the blend's flash measure.
    static func ringsEnergy(u: Double, v: Double, aspect: Double, field: FieldMotion.Shown, turns: Double) -> Double {
        let d = ((u * aspect - 0.5 * aspect) * (u * aspect - 0.5 * aspect) + (v - 0.5) * (v - 0.5)).squareRoot()
        let coherence = clamp(field.ringsCoherence, 0, 1)
        let spread = 0.85 + 0.35 * clamp(field.breath, 0, 1)
        let phase = turns * 2 * Double.pi
        let vignette = smoothstep(0.9 + 0.5 * spread, 0, d)
        let k = clamp(field.ringsK, 4, 120)
        let p = phase * FieldPulse.foldDamping
        let w1 = sin(d * k - p), w2 = sin(d * k * mix(1.6, 1.02, coherence) - p * 0.5)
        let interference = (w1 + w2) * 0.5
        let rings = pow(interference * interference, mix(1.0, 2.6, coherence))
        let ringRadius = (0.12 + 0.40 * clamp(field.beatPhase, 0, 1)) * spread
        let ringT = (d - ringRadius) / 0.012
        let ring = exp(-ringT * ringT) * FieldPulse.beatRingGain * clamp(field.beatLight, 0, 1)
        let beat = (0.5 - 0.5 * cos(field.pulsePhase * 2 * Double.pi)) * (field.hasPulse ? 1 : 0)
        let restGlow = 0.05 + 0.18 * clamp(field.centreLight, 0, 1)
        let bloomEdge = (0.34 + 0.18 * beat) * spread
        let bloom = restGlow * (0.80 + FieldPulse.bloomSwing * beat) * smoothstep(bloomEdge, 0, d)
        let haloT = (d - (0.30 + 0.15 * coherence) * spread) / 0.010
        let halo = exp(-haloT * haloT) * FieldPulse.haloGain * (field.hasCoherence ? 1 : 0)
        return clamp(rings * vignette * (0.35 + 0.65 * clamp(field.levelLight, 0, 1)) + bloom + ring + halo, 0, 1)
    }

    static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    static func clamp(_ x: Double, _ low: Double, _ high: Double) -> Double {
        x.isFinite ? Swift.min(Swift.max(x, low), high) : low
    }
    static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = clamp((x - edge0) / (edge1 - edge0), 0, 1)
        return t * t * (3 - 2 * t)
    }
}

/// The Field folded as a kaleidoscope: the picture's wedge from the centre, mirrored round it
/// `segments` times. It folds the Field only — never a video under it, which is the musician's
/// picture (decision 2026-11-06) — and not the Chladni plate, whose sand already has the plate's
/// symmetry, nor the weave, whose newest row enters at the bottom edge the fold never reads. It only moves where each point is read from, so it adds no flashing of its own; a
/// change of the count fades through dark (`FieldLookMotion`). A device setting, never in the song.
public enum FieldFold {
    /// The counts offered: 1 is no fold.
    public static let choices = [1, 4, 6, 8, 12]
    public static let storageKey = "field.fold"

    /// A stored count read back: anything not offered is no fold.
    public static func segments(stored: Int?) -> Int {
        guard let stored, choices.contains(stored) else { return 1 }
        return stored
    }

    public static func title(_ segments: Int) -> String { segments <= 1 ? "Off" : "\(segments) Segments" }

    /// Whether `pattern` is read through the fold.
    public static func folds(_ pattern: FieldPattern) -> Bool { pattern != .chladni && pattern != .weave && pattern != .colourClouds }

    /// Whether folding changes what `pattern` shows: the rings are round already.
    public static func changes(_ pattern: FieldPattern) -> Bool { folds(pattern) && pattern != .rings }

    /// Where (`u`, `v`) — the picture's coordinates, 0 … 1 from the bottom left — reads the
    /// unfolded picture from, in a frame of `aspect`: its angle round the centre folded into the
    /// first half-wedge (from straight up, clockwise), its distance kept, and held inside the
    /// frame — a corner's distance would read past its edge, where nothing is drawn or measured.
    /// One segment is itself.
    public static func fold(u: Double, v: Double, aspect: Double, segments: Int) -> (u: Double, v: Double) {
        guard segments > 1, aspect.isFinite, aspect > 0, u.isFinite, v.isFinite else { return (u, v) }
        let x = (u - 0.5) * aspect, y = v - 0.5
        let r = (x * x + y * y).squareRoot()
        let wedge = 2 * Double.pi / Double(segments)
        var angle = atan2(x, y)
        angle -= wedge * (angle / wedge).rounded(.down)
        if angle > wedge / 2 { angle = wedge - angle }
        return (Swift.min(Swift.max(0.5 + r * sin(angle) / aspect, 0), 1), Swift.min(Swift.max(0.5 + r * cos(angle), 0), 1))
    }
}

/// The looks a Field shows, as the musician chose them on this device: the pattern, the one
/// blended over it (none: nil) and its share 0 … 1, and the kaleidoscope's fold. A device setting,
/// never in the song.
public struct FieldLookChoice: Hashable, Sendable {
    public let primary: FieldPattern
    public let partner: FieldPattern?
    public let mix: Double
    public let fold: Int

    public init(primary: FieldPattern = .rings, partner: FieldPattern? = nil, mix: Double = 0, fold: Int = 1) {
        self.primary = primary
        // Standalone until final-pixel acceptance covers combinations with other looks.
        self.partner = primary == .colourClouds || partner == .colourClouds ? nil : partner
        self.mix = primary == .colourClouds ? 0 : (mix.isFinite ? Swift.min(1, Swift.max(0, mix)) : 0)
        self.fold = primary == .colourClouds ? 1 : FieldFold.segments(stored: fold)
    }

    /// The choice as the device stores it (`FieldPattern.storageKey`, `blendStorageKey`,
    /// `blendMixStorageKey`, `FieldFold.storageKey`), read as the Field window reads it: an unknown
    /// pattern is the rings, an unknown or empty partner is none, the share in percent, an
    /// unknown fold none.
    public init(storedPattern: String?, storedPartner: String?, mixPercent: Int, storedFold: Int? = nil) {
        self.init(primary: FieldPattern(stored: storedPattern), partner: FieldPattern.blend(stored: storedPartner),
                  mix: Double(Swift.min(Swift.max(mixPercent, 0), 100)) / 100, fold: FieldFold.segments(stored: storedFold))
    }

    /// Composite with arbitrary footage is a separate acceptance boundary.
    public var allowsVideoOverlay: Bool { primary != .colourClouds }

    /// The shown looks that listen to the sound, the pattern first — the partner only while its
    /// share shows it: what an export analyses its mix for (none: it reads the level alone).
    public var listening: [FieldPattern] {
        var shown = [primary]
        if let partner, partner != primary, mix > FieldLookMotion.blendThreshold { shown.append(partner) }
        return shown.filter(\.listensToSound)
    }
}

/// Starting looks built from the existing Field renderers, available without sensors.
/// A musician can edit every parameter afterwards and retain a custom look in the deck's A/B slot.
public enum FieldLookPreset: String, CaseIterable, Sendable {
    case pulse, colourClouds, liquid, aurora, resonance, prism, weave, deep
    case weltatem, elbe, genesis, infinity
    case tuning

    public var title: String {
        switch self {
        case .pulse: "Pulse Rings"
        case .colourClouds: "Colour Clouds"
        case .liquid: "Liquid"
        case .aurora: "Aurora"
        case .resonance: "Resonance"
        case .prism: "Prism"
        case .weave: "Key Weave"
        case .deep: "Deep Water"
        case .weltatem: "Weltatem"
        case .elbe: "Elbe"
        case .genesis: "Genesis"
        case .infinity: "Infinity"
        case .tuning: "Tuning Lines"
        }
    }

    public var detail: String {
        switch self {
        case .pulse: "Beat and key"
        case .colourClouds: "Separate colours follow the measured partials of the master output"
        case .liquid: "Water and depth"
        case .aurora: "Light curtains and thin film"
        case .resonance: "Sound-driven plate and rings"
        case .prism: "Sixfold thin film and water"
        case .weave: "Key and bar patterns with tuning lines"
        case .deep: "Depth and water lattice"
        case .weltatem: "Eight petals of aurora and rings, with optional breath control"
        case .elbe: "Open water with thin-film reflections"
        case .genesis: "Sixfold standing waves with iridescent edges"
        case .infinity: "Concentric rings over twelve mirrored shafts of light"
        case .tuning: "Musical interval interference"
        }
    }

    public var choice: FieldLookChoice {
        switch self {
        case .pulse: FieldLookChoice(primary: .rings)
        case .colourClouds: FieldLookChoice(primary: .colourClouds)
        case .liquid: FieldLookChoice(primary: .water, partner: .depth, mix: 0.30)
        case .aurora: FieldLookChoice(primary: .aurora, partner: .film, mix: 0.30)
        case .resonance: FieldLookChoice(primary: .chladni, partner: .rings, mix: 0.20)
        case .prism: FieldLookChoice(primary: .film, partner: .water, mix: 0.35, fold: 6)
        case .weave: FieldLookChoice(primary: .weave, partner: .moire, mix: 0.25)
        case .deep: FieldLookChoice(primary: .depth, partner: .dish, mix: 0.40)
        case .weltatem: FieldLookChoice(primary: .aurora, partner: .rings, mix: 0.35, fold: 8)
        case .elbe: FieldLookChoice(primary: .water, partner: .film, mix: 0.24)
        case .genesis: FieldLookChoice(primary: .dish, partner: .film, mix: 0.42, fold: 6)
        case .infinity: FieldLookChoice(primary: .rings, partner: .depth, mix: 0.38, fold: 12)
        case .tuning: FieldLookChoice(primary: .moire)
        }
    }

    /// Only the ID of an exact world selection can be offered to the film editor.
    /// Check the stored values before the Field's normal fallback to rings or no fold.
    public static func directorWorld(storedPattern: String, storedPartner: String, mixPercent: Int,
                                     storedFold: Int, storedMeter: String) -> String? {
        guard storedMeter == FieldMeter.off.rawValue,
              let primary = FieldPattern(rawValue: storedPattern),
              let partner = FieldPattern(rawValue: storedPartner),
              (0...100).contains(mixPercent), FieldFold.choices.contains(storedFold) else { return nil }
        let choice = FieldLookChoice(primary: primary, partner: partner,
                                     mix: Double(mixPercent) / 100, fold: storedFold)
        guard let preset = matching(choice) else { return nil }
        switch preset {
        case .weltatem, .elbe, .genesis, .infinity: return preset.rawValue
        default: return nil
        }
    }

    /// The deck's stored mix is a whole percent. A hidden blend does not distinguish looks.
    public static func matching(_ current: FieldLookChoice) -> Self? {
        allCases.first { preset in
            let candidate = preset.choice
            guard candidate.primary == current.primary, candidate.fold == current.fold else { return false }
            let partner = current.partner == current.primary || current.mix <= FieldLookMotion.blendThreshold
                ? nil : current.partner
            guard candidate.partner == partner else { return false }
            return partner == nil || abs(candidate.mix - current.mix) < 0.000_001
        }
    }

    /// Predictable cycling, including wrap-around. From a custom look, start at either end.
    public static func adjacent(to current: FieldLookChoice, forward: Bool = true) -> Self {
        let cases = allCases
        guard let match = matching(current), let index = cases.firstIndex(of: match) else {
            return forward ? .pulse : .tuning
        }
        let offset = forward ? 1 : cases.count - 1
        return cases[(index + offset) % cases.count]
    }
}

/// How the looks move from frame to frame and how two of them blend (the earlier app's style A /
/// style B / blend, ported as its core). The sound the looks hear is the master's partials — the
/// same analysis the Chladni plate reads: the strongest partial is the pitch that drives the dish
/// and spaces the water and the aurora, the partials' combined level is the drive. Silence glides
/// the pitch back to the key's tonic.
///
/// The flash law, held here and measured in `FieldLookTests`:
/// - the drive's lattice strength and the blend's mix pass a `FlashLimit` each, so neither swings
///   the light faster than three flashes a second, whatever the sound or a finger asks;
/// - a new partner is never cut in: the mix fades to 0, the partner changes, the mix fades back;
/// - while two looks are mixed, their shared phase runs at `blendPhaseShare` of the song's rate,
///   so the UNION of two drifting looks stays under the ceiling (the earlier app's rule).
/// Under Reduce Motion or the lowest detail (`still`) the pitch and the lattice hold; the lights
/// still follow, guarded.
public struct FieldLookMotion: Equatable, Sendable {
    /// What one frame of the looks shows, beyond `FieldMotion.Shown`.
    public struct Shown: Equatable, Sendable {
        public var primary = FieldPattern.rings
        public var partner = FieldPattern.rings
        /// How much of `partner` shows, 0 … 1, flash-guarded.
        public var mix = 0.0
        /// The pitch the looks hear, hertz.
        public var soundHz = FieldFrame.middleC
        /// The dish lattice in shader units, its strength (guarded) and its hexagonality.
        public var dishK = 25.0
        public var dishStrength = 0.0
        public var dishHex = 0.5
        /// The moiré's two gratings (radians per unit) and the second's drift (turns).
        public var moireK1 = 24.0
        public var moireK2 = 24.0
        public var moirePhase = 0.0
        /// The weave's shown place in bars, counted so the key's row stands complete at 1
        /// (`BarWeave.words`), and its first row.
        public var weavePosition = 1.0
        public var weaveSeed = BarWeave.seed(keyMask: 0)
        /// The weave's light, 0 … 1, flash-guarded: it fades through dark to a place it cannot glide to.
        public var weaveLight = 1.0
        /// The water's net and the thin film's ripple, their wavenumber: the heard pitch's
        /// (`FieldLook.rippleK`), moving at
        /// most `FieldLook.rippleKRate` a second, held while still.
        public var rippleK = FieldLook.rippleK(toneHz: FieldFrame.middleC)
        /// The aurora's ray count: the heard pitch's (`FieldLook.auroraRays`), moving at most
        /// `FieldLook.auroraRayRate` a second, held while still.
        public var auroraRays = FieldLook.auroraRays(toneHz: FieldFrame.middleC)
        /// The kaleidoscope's segments drawn (`FieldFold`; 1: none) and the picture's light while
        /// the count changes, 0 … 1, flash-guarded: it fades to dark, changes, and fades back.
        public var fold = 1
        public var foldLight = 1.0
        /// The thin film's own phase, turns 0 … 1: the song's drift at `FieldLook.filmPhaseRate`,
        /// counted on across the song phase's wraps (the shared `turns` jumps back at each, which
        /// a share of it would show as a jump of the whole film), held while still.
        public var filmPhase = 0.0
        /// The looks' phase in turns, 0 … `driftPeriod`: the song's drift (at the blend's share
        /// while two looks show), counted on across the song phase's wraps. The rings and the
        /// dish, water, aurora and depth turn their terms at fractions of it (0.5, 0.4, 0.25 …);
        /// on a phase that wrapped every turn each wrap jumped the whole picture — up to 2.5 times
        /// a second at the song's fastest drift (found in review, 2026-11-06). Every such
        /// fraction lands on a whole turn at `driftPeriod`, so its own wrap never shows.
        public var turns = 0.0
        /// The standalone octave-colour scene, fed by the same measured partials as the plate.
        public var clouds = FieldColourClouds.Shown()

        public init() {}

        /// Whether two looks are on screen at once.
        public var isBlending: Bool { mix > FieldLookMotion.blendThreshold && primary != partner }

        /// This frame with what no look on screen draws set to rest, so two frames that draw the
        /// same picture compare equal (a renderer rests on it): the moiré's gratings without the
        /// moiré, the weave without the weave, the dish's lattice without the dish or the depth,
        /// the heard pitch always (no look draws it), the ripple without the water or the film, the rays
        /// without the aurora, the partner and its share without a blend.
        public var onScreen: Shown {
            var out = self
            let looks = isBlending ? [primary, partner] : [primary]
            if !looks.contains(.moire) { out.moireK1 = 0; out.moireK2 = 0; out.moirePhase = 0 }
            if !looks.contains(.weave) { out.weavePosition = 0; out.weaveSeed = 0; out.weaveLight = 0 }
            if !looks.contains(where: { $0 == .dish || $0 == .depth }) { out.dishK = 0; out.dishStrength = 0; out.dishHex = 0 }
            // No look draws the heard pitch itself any more: each draws its own rate-limited spacing.
            out.soundHz = 0
            if !looks.contains(.film) { out.filmPhase = 0 }
            if !looks.contains(where: { $0 == .water || $0 == .film }) { out.rippleK = 0 }
            if !looks.contains(.aurora) { out.auroraRays = 0 }
            if !looks.contains(where: { [.rings, .dish, .water, .aurora, .depth].contains($0) }) { out.turns = 0 }
            if primary != .colourClouds { out.clouds = FieldColourClouds.Shown() }
            if !isBlending { out.partner = primary; out.mix = 0 }
            return out
        }
    }

    /// The share of the song's drift two mixed looks move at.
    public static let blendPhaseShare = 0.5
    /// The turns `Shown.turns` wraps at: a whole number of turns of every rate a look turns at
    /// (`FieldLook.dishPhaseRate` 0.4, `auroraPhaseRate` 0.25, `depthPhaseRate` 0.3, and the
    /// multiples inside them, down to 0.15 = 15/100), measured in `FieldLookTests`.
    public static let driftPeriod = 100.0
    /// Under this the shader draws the primary alone.
    public static let blendThreshold = 0.001
    /// How fast the heard pitch and the lattice glide (seconds): a note change sweeps the picture.
    public static let pitchGlideSeconds = 0.3
    public static let latticeGlideSeconds = 0.4
    public static let hexGlideSeconds = 0.5

    private var shown = Shown()
    private var moirePulse = FieldPulse()
    private var mixLight = FlashLimit()
    private var strengthLight = FlashLimit()
    private var weaveLight = FlashLimit(value: 1)
    private var foldLight = FlashLimit(value: 1)
    private var cloudMotion = FieldColourClouds()
    private var previousFieldPhase: Double?
    private var hasSeeded = false

    public init() {}

    /// The pitch and the drive the master's strongest partials give: the strongest partial, and
    /// the combined level mapped as the plate maps it (−54 dBFS dark … −6 dBFS full). Non-finite
    /// or non-positive partials are ignored; no partial is no pitch and no drive.
    public static func hearing(frequencies: SIMD8<Double>, amplitudes: SIMD8<Double>,
                               count: Int) -> (hertz: Double?, drive: Double) {
        let used = Swift.min(Swift.max(count, 0), 8)
        var power = 0.0, strongest = 0.0
        var hertz: Double?
        for index in 0..<used {
            let amplitude = amplitudes[index], frequency = frequencies[index]
            guard amplitude.isFinite, amplitude > 0, frequency.isFinite, frequency > 0 else { continue }
            power += amplitude * amplitude
            if amplitude > strongest {
                strongest = amplitude
                hertz = frequency
            }
        }
        guard power > 0, let hertz else { return (nil, 0) }
        let decibels = 10 * Foundation.log10(power)
        let drive = (decibels - ChladniPlate.quietDecibels) / (ChladniPlate.fullDecibels - ChladniPlate.quietDecibels)
        guard drive > 0 else { return (nil, 0) }
        return (hertz, Swift.min(drive, 1))
    }

    /// One frame `seconds` after the last. `primary` and `partner` are the chosen looks (`partner`
    /// nil for none), `mix` the chosen share 0 … 1; `hertz`/`drive` what the master sounds
    /// (`hearing`), `tonicHz` the key's tonic, `fieldPhase` this frame's song phase (turns).
    public mutating func step(primary: FieldPattern, partner requestedPartner: FieldPattern?, mix target: Double,
                              hertz: Double?, drive: Double, tonicHz: Double, fieldPhase: Double,
                              after seconds: Double, still: Bool, patternScale: Double,
                              beat: TuningBeat = .unison, bars: Double = 0, keyMask: UInt16 = 0,
                              fold requestedFold: Int = 1,
                              cloudInput: FieldColourClouds.Input = .silence) -> Shown {
        let choice = FieldLookChoice(primary: primary, partner: requestedPartner, mix: target, fold: requestedFold)
        let partner = choice.partner
        let foldRequest = choice.fold
        let elapsed = seconds.isFinite && seconds > 0 ? seconds : 0
        let level = drive.isFinite ? Swift.min(Swift.max(drive, 0), 1) : 0
        let wanted = hertz.flatMap { $0.isFinite && $0 > 0 && level > 0 ? $0 : nil }
            ?? (tonicHz.isFinite && tonicHz > 0 ? tonicHz : FieldFrame.middleC)
        let scale = patternScale.isFinite ? Swift.min(Swift.max(patternScale, 0.1), 1) : 1
        let ceiling = Swift.max(FieldLook.dishKRange.lowerBound, FieldLook.dishKRange.upperBound * scale)
        let dish = FaradayDish.response(driveHz: wanted, drive: level)
        if !hasSeeded {
            hasSeeded = true
            shown.primary = primary
            shown.partner = partner ?? primary
            shown.soundHz = wanted
            shown.rippleK = FieldLook.rippleK(toneHz: wanted)
            shown.auroraRays = FieldLook.auroraRays(toneHz: wanted)
            shown.dishK = Self.lattice(dish, ceiling: ceiling)
            shown.dishHex = FaradayDish.latticeHexagonality(capillaryFraction: dish?.capillaryFraction ?? 1)
            strengthLight = FlashLimit(value: dish?.patternStrength ?? 0)
            mixLight = FlashLimit(value: partner == nil ? 0 : target)
            previousFieldPhase = fieldPhase
            shown.weavePosition = Self.weaveTarget(bars)
            shown.weaveSeed = BarWeave.seed(keyMask: keyMask)
            shown.turns = fieldPhase.isFinite ? fieldPhase - fieldPhase.rounded(.down) : 0
            shown.fold = FieldFold.segments(stored: foldRequest)
        }
        // A new main generator changes the entire frame. Use the existing whole-picture
        // fold fade for it too, so selecting presets rapidly cannot cut between lit pictures.
        var foldLightGoal = 1.0
        if primary != shown.primary {
            if foldLight.value <= Self.blendThreshold {
                shown.primary = primary
                if primary == .colourClouds {
                    shown.partner = primary
                    mixLight = FlashLimit()
                }
            } else {
                foldLightGoal = 0
            }
        }

        // The partner: never cut in under a visible mix — fade out, change, fade back in.
        let activePartner = shown.primary == .colourClouds ? nil : partner
        let requested = activePartner ?? shown.partner
        var mixGoal = activePartner == nil || !target.isFinite ? 0 : Swift.min(Swift.max(target, 0), 1)
        if requested != shown.partner {
            if mixLight.value <= Self.blendThreshold { shown.partner = requested } else { mixGoal = 0 }
        }
        shown.mix = mixLight.next(towards: mixGoal, after: elapsed)

        // The kaleidoscope: a new count is never cut in — the picture fades to dark, the count
        // changes, the picture fades back. Where no look on screen changes under the fold, it
        // changes at once.
        let foldGoal = FieldFold.segments(stored: foldRequest)
        if foldGoal != shown.fold {
            let shownLooks = shown.isBlending ? [shown.primary, shown.partner] : [shown.primary]
            if foldLight.value <= Self.blendThreshold || !shownLooks.contains(where: FieldFold.changes) {
                shown.fold = foldGoal
            } else {
                foldLightGoal = 0
            }
        }
        shown.foldLight = foldLight.next(towards: foldLightGoal, after: elapsed)

        // The shared phase: while blending, the looks drift at a share of the song's rate.
        if let previous = previousFieldPhase, fieldPhase.isFinite, previous.isFinite {
            var step = fieldPhase - previous
            if step < 0 { step += 1 }
            shown.turns += step * (shown.isBlending ? Self.blendPhaseShare : 1)
            shown.turns -= Self.driftPeriod * (shown.turns / Self.driftPeriod).rounded(.down)
            if !still {
                shown.filmPhase += step * FieldLook.filmPhaseRate * (shown.isBlending ? Self.blendPhaseShare : 1)
                shown.filmPhase -= shown.filmPhase.rounded(.down)
            }
        }
        previousFieldPhase = fieldPhase

        // The sound: pitch and lattice glide (held while still), the lattice's light is guarded.
        if !still {
            shown.soundHz = Self.glideLog(shown.soundHz, wanted, tau: Self.pitchGlideSeconds, seconds: elapsed)
            let reach = FieldLook.rippleKRate * elapsed
            shown.rippleK += Swift.min(Swift.max(FieldLook.rippleK(toneHz: wanted) - shown.rippleK, -reach), reach)
            let rayReach = FieldLook.auroraRayRate * elapsed
            shown.auroraRays += Swift.min(Swift.max(FieldLook.auroraRays(toneHz: wanted) - shown.auroraRays, -rayReach), rayReach)
            // The log glide's shape, capped at the ripple's speed (`FieldLook.rippleKRate`).
            let glided = Self.glideLog(shown.dishK, Self.lattice(dish, ceiling: ceiling),
                                       tau: Self.latticeGlideSeconds, seconds: elapsed)
            shown.dishK += Swift.min(Swift.max(glided - shown.dishK, -reach), reach)
            // A lower detail is not a pitch: the lattice never stays finer than it allows.
            shown.dishK = Swift.min(shown.dishK, ceiling)
            shown.dishHex = FieldMotion.ease(shown.dishHex,
                                             FaradayDish.latticeHexagonality(capillaryFraction: dish?.capillaryFraction ?? 1),
                                             tau: Self.hexGlideSeconds, seconds: elapsed)
        }
        shown.dishStrength = strengthLight.next(towards: dish?.patternStrength ?? 0, after: elapsed)

        // The moiré: the first grating spaced by the lower note's partial, the second by the
        // upper's, so their ratio is the interval's; the second drifts at the beat's drift —
        // held while still, at the blend's share while two looks show (`FieldPulse` caps it).
        let lower = Double(beat.p) * beat.lowerHz, upper = Double(beat.q) * beat.upperHz
        if lower.isFinite, upper.isFinite, lower > 0, upper > 0 {
            let k1 = Swift.min(Swift.max(6 * lower / FieldLook.anchorHz, FieldLook.dishKRange.lowerBound), ceiling / 1.04)
            shown.moireK1 = k1
            shown.moireK2 = k1 * upper / lower
        }
        // The pulse slews and caps the beat's rate; the blend's share applies at once, as the
        // shared phase's does, so two looks never drift together at full speed.
        moirePulse.advance(towards: still ? 0 : beat.driftHz, after: elapsed)
        let advanced = shown.moirePhase + moirePulse.rateHz * (shown.isBlending ? Self.blendPhaseShare : 1) * elapsed
        shown.moirePhase = advanced.isFinite ? advanced - advanced.rounded(.down) : 0

        // The weave: its rows follow the song's bars no faster than `BarWeave.maximumRowsPerSecond`
        // (at the blend's share while two looks show). What they cannot glide to — a place behind
        // (a seek, the loop's wrap), one more than `BarWeave.maximumLead` rows ahead, a new key — is
        // never cut in: the weave's light fades, the rows change unseen in the dark, the light comes
        // back, as a new blend partner does. Held still, the rows stand where they are; a new key
        // still fades through, guarded.
        let target = Self.weaveTarget(bars)
        let seed = BarWeave.seed(keyMask: keyMask)
        let lead = target - shown.weavePosition
        var weaveGoal = 1.0
        if seed != shown.weaveSeed || (!still && (lead < -BarWeave.backwardTolerance || lead > BarWeave.maximumLead)) {
            if weaveLight.value <= Self.blendThreshold {
                if !still { shown.weavePosition = target }
                shown.weaveSeed = seed
            } else {
                weaveGoal = 0
            }
        } else if !still, lead > 0 {
            let rate = BarWeave.maximumRowsPerSecond * (shown.isBlending ? Self.blendPhaseShare : 1)
            shown.weavePosition += Swift.min(lead, rate * elapsed)
        }
        shown.weaveLight = weaveLight.next(towards: weaveGoal, after: elapsed)
        if shown.primary == .colourClouds {
            shown.clouds = cloudMotion.step(cloudInput, after: elapsed, still: still)
        } else {
            cloudMotion = FieldColourClouds()
            shown.clouds = FieldColourClouds.Shown()
        }
        return shown
    }

    /// One frame of `choice` hearing `hertz` and `drive` (`hearing`; none: silence), with the
    /// tuning, the bars and the key from `frame` — the one call the export and its preview share,
    /// so neither forgets an argument the window passes.
    public mutating func step(drawing choice: FieldLookChoice, from frame: FieldFrame, hertz: Double? = nil,
                              drive: Double = 0, fieldPhase: Double, after seconds: Double, still: Bool,
                              patternScale: Double, cloudInput: FieldColourClouds.Input = .silence) -> Shown {
        step(primary: choice.primary, partner: choice.partner, mix: choice.mix, hertz: hertz, drive: drive,
             tonicHz: frame.tonicHz, fieldPhase: fieldPhase, after: seconds, still: still,
             patternScale: patternScale, beat: frame.tuningBeat, bars: frame.bars, keyMask: frame.keyMask,
             fold: choice.fold, cloudInput: cloudInput)
    }

    /// The weave's place for a song at `bars`: one row on, so the key's row is whole from the start.
    static func weaveTarget(_ bars: Double) -> Double {
        (bars.isFinite ? Swift.min(Swift.max(bars, 0), 1e12) : 0) + 1
    }

    /// The dish's wavenumber in the shader's coordinate (half the window spans one unit).
    static func lattice(_ dish: FaradayDish.Response?, ceiling: Double) -> Double {
        let k = (dish?.wavenumber ?? 0) * FieldLook.dishWindowMetres / 2
        return Swift.min(Swift.max(k.isFinite ? k : 0, FieldLook.dishKRange.lowerBound), ceiling)
    }

    /// Exponential glide in the logarithm: an octave takes as long at any height.
    static func glideLog(_ value: Double, _ target: Double, tau: Double, seconds: Double) -> Double {
        guard value > 0, target > 0, value.isFinite, target.isFinite else { return target > 0 ? target : value }
        return Foundation.exp(FieldMotion.ease(Foundation.log(value), Foundation.log(target), tau: tau, seconds: seconds))
    }
}

/// What the Field shows instead of a picture when the musician reads the sound: the spectrum of
/// the master, or its triggered waveform. Kept on this device (`storageKey`), never in the song; the
/// raw values are stored, never renamed, a new one goes at the end.
public enum FieldMeter: String, CaseIterable, Sendable {
    /// The picture: no meter.
    case off
    /// The master's spectrum, 20 Hz … 20 kHz on a log axis.
    case spectrum
    /// The master's waveform, triggered on a rising zero crossing so a steady tone stands still.
    case scope
    /// The master's stereo phase: a goniometer (mid up, side across) and the correlation, +1 mono,
    /// 0 unrelated, −1 cancelling in mono (`StereoPhase`).
    case phase
    /// The master's strongest partials as ratios to the lowest, each labelled with the nearest
    /// whole number and its distance in cents (`PartialRatios`): harmonic or inharmonic, measured.
    case partials

    public static let storageKey = "field.meter"

    public var title: String {
        switch self {
        case .off: "Picture"
        case .spectrum: "Spectrum"
        case .scope: "Scope"
        case .phase: "Phase"
        case .partials: "Partials"
        }
    }

    /// The stored name read back; anything unknown is the picture.
    public init(stored: String?) {
        self = stored.flatMap(FieldMeter.init(rawValue:)) ?? .off
    }
}

/// How a meter's reading follows the sound: up quickly, down slowly (a peak meter's ballistics),
/// so a level is legible and a drum hit does not strobe the line. Time-based, the same at any
/// frame rate. The meters draw thin lines, never filled areas: a line's lit area stays far below
/// the quarter of the picture a flash is measured over (WCAG 2.3.1).
public enum MeterBallistics {
    public static let attackSeconds = 0.03
    public static let releaseSeconds = 0.35

    /// `shown` one step `seconds` later towards `target`; non-finite readings are 0.
    public static func follow(_ shown: Double, _ target: Double, after seconds: Double) -> Double {
        let goal = target.isFinite ? target : 0
        let from = shown.isFinite ? shown : 0
        return FieldMotion.ease(from, goal, tau: goal > from ? attackSeconds : releaseSeconds, seconds: seconds)
    }
}
