import Foundation

/// Original, bounded 3D geometry for Field. This is a visual/offline processor,
/// never part of an audio callback. The bulb is a distance estimate, not an exact SDF.
public enum FractalForm: String, Codable, CaseIterable, Sendable {
    case bulb, sponge, orbit
}

public struct FractalScene: Codable, Equatable, Sendable {
    public var form: FractalForm = .bulb
    public var yaw: Double = 0.35
    public var pitch: Double = 0.20
    /// Log2 field-of-view magnification; 0...6 = 1x...64x. Not arbitrary precision deep zoom.
    public var zoom: Double = 0
    public var power: Double = 8
    public var hue: Double = 0.55
    public var detail: Int = 6
    public init() {}

    public var clamped: Self {
        var s = self
        s.yaw = yaw.isFinite ? yaw.truncatingRemainder(dividingBy: 2 * .pi) : 0.35
        s.pitch = Self.bound(pitch, -1.35, 1.35, 0.2)
        s.zoom = Self.bound(zoom, 0, 6, 0)
        s.power = Self.bound(power, 4, 12, 8)
        s.hue = Self.bound(hue, 0, 1, 0.55)
        s.detail = min(max(detail, 2), 10)
        return s
    }

    static func bound(_ x: Double, _ lo: Double, _ hi: Double, _ fallback: Double = 0) -> Double {
        x.isFinite ? min(max(x, lo), hi) : fallback
    }
}

/// Host/analysis adapter supplies normalized, timestamped bands, never PCM from this visual code.
public struct FractalAudioFrame: Sendable {
    public let sample: Int64
    public let rate: Double
    public let bass: Double
    public let mid: Double
    public let high: Double
    public init(sample: Int64, rate: Double, bass: Double, mid: Double, high: Double) {
        self.sample = sample; self.rate = rate; self.bass = bass; self.mid = mid; self.high = high
    }
}

/// Sample-clock control. No wall-clock drift; stale/invalid input returns to neutral.
/// Reduce Motion holds the entire automated modulation at neutral. UI edits remain possible.
public struct FractalDrive: Sendable {
    public private(set) var bands = SIMD3<Double>.zero
    private var lastSample: Int64?
    private var lastRate = 0.0
    public init() {}

    public mutating func step(_ frame: FractalAudioFrame?, at sample: Int64, rate: Double, still: Bool) {
        guard rate.isFinite, (8_000...384_000).contains(rate), sample >= 0 else {
            self = Self(); return
        }
        if still { bands = .zero; lastSample = sample; lastRate = rate; return }
        guard let last = lastSample, lastRate == rate, sample >= last else {
            bands = .zero; lastSample = sample; lastRate = rate; return
        }
        let seconds = Double(sample - last) / rate
        lastSample = sample
        guard seconds > 0 else { return }
        // A discontinuity must not be interpreted as a giant modulation jump.
        guard seconds <= 0.5 else { bands = .zero; return }
        var wanted = SIMD3<Double>.zero
        if let frame, frame.rate == rate, frame.sample >= 0, frame.sample <= sample,
           Double(sample - frame.sample) / rate <= 0.25 {
            wanted = SIMD3(FractalScene.bound(frame.bass, 0, 1), FractalScene.bound(frame.mid, 0, 1),
                           FractalScene.bound(frame.high, 0, 1))
        }
        let coefficient = -expm1(-seconds / 0.40)
        bands += (wanted - bands) * coefficient
    }

    /// No audio is changed. The chosen EQ bands control different visual dimensions.
    public func modulate(_ scene: FractalScene) -> FractalScene {
        var s = scene.clamped
        s.zoom += 0.35 * bands.x
        s.yaw += 0.30 * bands.y
        s.hue += 0.15 * bands.z
        return s.clamped
    }
}

public enum FractalRenderer {
    public static let maxSteps = 96
    public static let maxDimension = 384
    public struct Pixel: Equatable, Sendable {
        public let rgb: SIMD3<Double>
        public let hit: Bool
        public let steps: Int
    }

    static func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { a.x*b.x + a.y*b.y + a.z*b.z }
    static func length(_ p: SIMD3<Double>) -> Double { sqrt(dot(p, p)) }
    static func unit(_ p: SIMD3<Double>) -> SIMD3<Double> { p / max(length(p), 1e-12) }
    static func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(a.y*b.z-a.z*b.y, a.z*b.x-a.x*b.z, a.x*b.y-a.y*b.x)
    }
    static func abs3(_ p: SIMD3<Double>) -> SIMD3<Double> { SIMD3(abs(p.x),abs(p.y),abs(p.z)) }
    static func box(_ p: SIMD3<Double>, _ radius: Double) -> Double {
        let q = abs3(p) - SIMD3(repeating: radius)
        return length(SIMD3(max(q.x,0),max(q.y,0),max(q.z,0))) + min(max(q.x,max(q.y,q.z)),0)
    }
    static func wrap(_ x: Double) -> Double { x - 2 * floor(x / 2) - 1 }

    /// Input already bounded by the camera marcher. No recursive calls or unbounded loops.
    static func distance(_ p: SIMD3<Double>, _ s: FractalScene) -> Double {
        switch s.form {
        case .bulb:
            var z = p, derivative = 1.0, r = length(p)
            for _ in 0..<s.detail {
                r = length(z)
                if r > 4 { break }
                if r < 1e-12 { return 0 }
                let theta = acos(min(max(z.z/r,-1),1)) * s.power
                let phi = atan2(z.y,z.x) * s.power
                derivative = pow(r,s.power-1) * s.power * derivative + 1
                let magnitude = pow(r,s.power)
                z = magnitude * SIMD3(sin(theta)*cos(phi),sin(theta)*sin(phi),cos(theta)) + p
            }
            r = length(z)
            guard r > 1, r.isFinite, derivative.isFinite, derivative > 0 else { return 0 }
            return max(0, 0.5 * log(r) * r / derivative)
        case .sponge:
            var d = box(p,1), scale = 1.0
            for _ in 0..<min(s.detail,6) {
                let a = SIMD3(wrap(p.x*scale),wrap(p.y*scale),wrap(p.z*scale))
                scale *= 3
                let r = abs3(SIMD3(repeating: 1) - 3*abs3(a))
                let hole = (min(max(r.x,r.y),min(max(r.y,r.z),max(r.z,r.x))) - 1) / scale
                d = max(d,hole)
            }
            return d
        case .orbit:
            var q = p, d = 10.0, scale = 1.0
            for _ in 0..<min(s.detail,8) {
                let ring = hypot(hypot(q.x,q.z)-0.65,q.y)-0.15
                d = min(d,ring/scale)
                q = SIMD3(q.y,q.z,q.x) * 1.75
                scale *= 1.75
            }
            return d
        }
    }

    /// A frame prepares camera and validated settings once; per-pixel work is bounded.
    public struct Prepared: Sendable {
        public let scene: FractalScene
        private let origin: SIMD3<Double>, forward: SIMD3<Double>, right: SIMD3<Double>, up: SIMD3<Double>
        private let aperture: Double, epsilon: Double
        public init(_ scene: FractalScene) {
            let s = scene.clamped
            self.scene = s
            let o = 3.8 * SIMD3(sin(s.yaw)*cos(s.pitch),sin(s.pitch),cos(s.yaw)*cos(s.pitch))
            origin = o
            let f = FractalRenderer.unit(-o)
            forward = f
            let r = FractalRenderer.unit(FractalRenderer.cross(f,SIMD3(0,1,0)))
            right = r; up = FractalRenderer.cross(r,f)
            aperture = 0.48 / exp2(s.zoom)
            epsilon = max(0.00015,0.002 / exp2(s.zoom))
        }

        /// Six float4 words, matching FractalMetalProgram. The host owns the GPU buffers.
        public func metalWords(width: Int, height: Int) -> [SIMD4<Float>]? {
            guard (1...FractalRenderer.maxDimension).contains(width),
                  (1...FractalRenderer.maxDimension).contains(height) else { return nil }
            func word(_ p: SIMD3<Double>, _ w: Double) -> SIMD4<Float> {
                SIMD4(Float(p.x),Float(p.y),Float(p.z),Float(w))
            }
            let form: Float = scene.form == .bulb ? 0 : scene.form == .sponge ? 1 : 2
            return [word(origin,0),word(forward,aperture),word(right,epsilon),
                    word(up,FractalScene.bound(Double(width)/Double(height),0.25,4,1)),
                    SIMD4(form,Float(scene.power),Float(scene.hue),Float(scene.detail)),
                    SIMD4(Float(width),Float(height),0,0)]
        }

        public func pixel(u: Double, v: Double, aspect: Double) -> Pixel {
            let x = (FractalScene.bound(u,0,1,0.5)*2-1) * FractalScene.bound(aspect,0.25,4,1)
            let y = FractalScene.bound(v,0,1,0.5)*2-1
            let dir = FractalRenderer.unit(forward + aperture * (x*right + y*up))
            var t = 0.0
            for step in 1...FractalRenderer.maxSteps {
                let p = origin + dir*t
                let d = FractalRenderer.distance(p,scene)
                guard d.isFinite else { break }
                if d < epsilon {
                    let e = epsilon*2
                    let dx = SIMD3(e,0,0), dy = SIMD3(0,e,0), dz = SIMD3(0,0,e)
                    let n = FractalRenderer.unit(SIMD3(
                        FractalRenderer.distance(p+dx,scene)-FractalRenderer.distance(p-dx,scene),
                        FractalRenderer.distance(p+dy,scene)-FractalRenderer.distance(p-dy,scene),
                        FractalRenderer.distance(p+dz,scene)-FractalRenderer.distance(p-dz,scene)))
                    let light = 0.18 + 0.72*max(0,FractalRenderer.dot(n,FractalRenderer.unit(SIMD3(-0.4,0.8,0.6))))
                    let phase = 2*Double.pi*(scene.hue + 0.16*FractalRenderer.length(p))
                    let colour = SIMD3(0.52+0.38*cos(phase),0.52+0.38*cos(phase+2.1),0.52+0.38*cos(phase+4.2))
                    return Pixel(rgb: colour*light,hit: true,steps: step)
                }
                t += max(epsilon*0.5,min(0.35,d*0.65))
                if t > 10 { return Pixel(rgb: SIMD3(0.012,0.018,0.03),hit: false,steps: step) }
            }
            return Pixel(rgb: SIMD3(0.012,0.018,0.03),hit: false,steps: FractalRenderer.maxSteps)
        }

        /// Manual still preview/export, deliberately bounded. RGB8 is sRGB encoded.
        public func rgb8(width: Int, height: Int) -> [UInt8]? {
            guard (1...FractalRenderer.maxDimension).contains(width),
                  (1...FractalRenderer.maxDimension).contains(height) else { return nil }
            var output = [UInt8](repeating: 0,count: width*height*3)
            let aspect = Double(width)/Double(height)
            for y in 0..<height {
                if Task.isCancelled { return nil }
                for x in 0..<width {
                    let colour = pixel(u:(Double(x)+0.5)/Double(width),v:1-(Double(y)+0.5)/Double(height),aspect:aspect).rgb
                    for c in 0..<3 {
                        let v = FractalScene.bound(colour[c],0,1)
                        let encoded = v <= 0.0031308 ? 12.92*v : 1.055*pow(v,1/2.4)-0.055
                        output[(y*width+x)*3+c] = UInt8((encoded*255).rounded())
                    }
                }
            }
            return output
        }
    }
}
