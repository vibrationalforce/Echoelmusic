import Foundation

/// A ceramic base with a second procedural surface. The two coefficients for each
/// pigment and for the veins are mixed once per frame, outside the pixel loop.
public struct FieldVoxelMaterial: Codable, Hashable, Sendable {
    public enum Surface: String, Codable, CaseIterable, Sendable {
        case glass, copper, jade
        public var title: String { rawValue.capitalized }
        fileprivate var finish: SIMD4<Double> {
            switch self {
            case .glass: SIMD4(0.13, 0.67, 0.98, 0.24)
            case .copper: SIMD4(0.98, 0.38, 0.16, 0.72)
            case .jade: SIMD4(0.09, 0.81, 0.53, 1)
            }
        }
    }

    public static let surfaceKey = "field.voxel.surface"
    public static let mixKey = "field.voxel.mix"
    public static let standardMix = 75
    public let surface: Surface
    public let mixPercent: Int

    public init(surface: Surface = .glass, mixPercent: Int = Self.standardMix) {
        self.surface = surface
        self.mixPercent = min(100, max(0, mixPercent))
    }

    public init(stored: String?, percent: Int?) {
        self.init(surface: stored.flatMap(Surface.init(rawValue:)) ?? .glass, mixPercent: percent ?? Self.standardMix)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let percent = try values.decode(Int.self, forKey: .mixPercent)
        guard (0...100).contains(percent) else {
            throw DecodingError.dataCorruptedError(forKey: .mixPercent, in: values, debugDescription: "Expected 0 to 100.")
        }
        self.init(surface: try values.decode(Surface.self, forKey: .surface), mixPercent: percent)
    }

    var coefficients: SIMD4<Double> {
        let base = SIMD4(0.44, 0.39, 0.75, 0.0)
        let t = Double(mixPercent) / 100
        return base * (1 - t) + surface.finish * t
    }
}

/// Twelve isometric stacks in a 4 by 3 grid. Pitch spans the full hearing range, low
/// at the rear. A partial's power raises its stack. No work on the audio thread.
public struct FieldVoxel: Equatable, Sendable {
    public struct Shown: Equatable, Sendable {
        public fileprivate(set) var levels = SIMD16<Float>.zero
        public fileprivate(set) var finish = FieldVoxelMaterial().coefficients
        public fileprivate(set) var phase = 0.0
        public fileprivate(set) var accent = 0.0
        public init() {}
    }

    private var shown = Shown()
    private var seeded = false
    public init() {}

    mutating func step(_ input: FieldColourClouds.Input, material: FieldVoxelMaterial,
                       body: FieldVoxelBody, turns: Double, after seconds: Double, still: Bool) -> Shown {
        let dt = seconds.isFinite ? min(0.1, max(0, seconds)) : 0
        let target = material.coefficients
        if !seeded {
            shown.finish = target
            seeded = true
        }
        for i in 0..<4 {
            shown.finish[i] = FieldMotion.approach(shown.finish[i], target[i], by: 0.65 * dt)
        }
        // Stop both accents immediately on revocation. A frozen display never follows
        // new notes. Returning to motion resumes at the same bounded slew rate.
        shown.accent = still ? 0 : body.pulse
        if !still {
            let goal = FieldColourClouds.targets(input, spanningSpectrum: true)
            for i in 0..<FieldColourClouds.count {
                shown.levels[i] = Float(FieldMotion.approach(Double(shown.levels[i]), goal[i], by: 0.65 * dt))
            }
            // One material turn per ten look turns. The Field wraps at a multiple of ten.
            shown.phase = (turns * 0.1).truncatingRemainder(dividingBy: 1) * 2 * Double.pi
        }
        var result = shown
        if !still { result.phase += 0.7 * body.breath }
        return result
    }

    /// The silent storyboard has no mix yet. Its motion depends only on the shot and
    /// local presentation time. Seeking never requires replaying earlier frames.
    public static func studioFrame(seed: UInt64, frame: Int, fps: Int, material: FieldVoxelMaterial) -> FieldLookMotion.Shown {
        let seconds = Double(max(0, frame)) / Double(max(1, fps))
        let phase = Double(seed % 65_521) / 65_521 * 2 * Double.pi + seconds * 0.65
        var scene = Shown()
        scene.phase = phase.truncatingRemainder(dividingBy: 2 * Double.pi)
        scene.finish = material.coefficients
        for i in 0..<FieldColourClouds.count {
            let offset = Double((seed >> (i * 5)) & 31) / 31
            scene.levels[i] = Float(0.48 + 0.29 * sin(phase + Double(i) * 0.94) + 0.17 * offset)
        }
        var look = FieldLookMotion.Shown()
        look.primary = .voxel
        look.partner = .voxel
        look.voxel = scene
        return look
    }

    /// CPU mirror of voxelColour. Project each column along the same two floor axes,
    /// testing the closest visible face first. The seams stay anchored to the floor.
    public static func colour(u: Double, v: Double, aspect: Double, shown: Shown) -> ToneLight.RGB {
        guard u.isFinite, v.isFinite, aspect.isFinite, aspect > 0 else { return .init(grey: 0) }
        let side = min(1, aspect)
        let x = (u - 0.5) * aspect / side, y = (v - 0.5) / side
        let tint = SIMD3(shown.finish.x, shown.finish.y, shown.finish.z)
        for i in (0..<FieldColourClouds.count).reversed() {
            let col = Double(i % 4), row = Double(i / 4)
            let dx = x - (col - row - 0.5) * 0.13
            if abs(dx) > 0.12 { continue }
            let dy = y + 0.17 - (2.5 - col - row) * 0.065
            let lip = (0.12 - abs(dx)) * 0.5
            let level = Double(shown.levels[i])
            let height = 0.055 + level * 0.31
            if dy < -lip || dy > height + lip { continue }
            let top = dy >= height - lip
            let z = top ? height : dy + lip
            // The camera-facing cap catches a rim. The sides darken towards the floor.
            let grain = sin(27 * dx + 44 * z + sin(15 * dy + shown.phase) + shown.phase)
            let stripe = z * 12
            let seam = !top && stripe - floor(stripe) < 0.055
            let edge = top ? lip - abs(dy - height) : min(abs(dx), 0.12 - abs(dx))
            let rim = max(0, 1 - edge * 200)
            let face = top ? 0.87 : (dx < 0 ? 0.61 : 0.38) * (0.36 + 0.64 * z / height)
            let brushed = 0.87 + 0.13 * shown.finish.w * grain
            let light = (0.31 + 0.48 * level + 0.05 * shown.accent) * brushed
            let glint = (top ? 0.034 : 0.003) + 0.068 * rim * rim
            let pigment = tint * (face * light * (seam ? 0.47 : 1))
            let colour = pigment + SIMD3<Double>(repeating: glint)
            return .init(red: colour.x, green: colour.y, blue: colour.z)
        }
        let sky = 0.012 / (1 + 6 * (x * x + y * y))
        return .init(red: sky * 0.45, green: sky, blue: sky * 1.8)
    }
}
