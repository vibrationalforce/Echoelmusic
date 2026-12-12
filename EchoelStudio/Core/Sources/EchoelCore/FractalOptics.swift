import Foundation

/// CPU still renderer. Scene-space operations run in the displayed order before the distance estimate.
struct FractalOptics: Sendable {
    typealias V = SIMD3<Double>
    typealias R = FractalRenderer
    let shot: FractalShot
    private let width, height, lensAngle, epsilon, sine, cosine: Double
    private let forward, right, up, eye: V
    private let operations: [FractalShot.Operation]
    private let key = R.unit(V(-0.45, 0.72, 0.51))
    private let tint, edge: V

    init(_ shot: FractalShot, width: Int, height: Int) {
        self.shot = shot
        self.width = Double(width)
        self.height = Double(height)
        let s = shot.scene
        eye = 3.8 * V(sin(s.yaw) * cos(s.pitch), sin(s.pitch), cos(s.yaw) * cos(s.pitch))
        forward = R.unit(-eye)
        right = R.unit(R.cross(forward, V(0, 1, 0)))
        up = R.cross(right, forward)
        lensAngle = atan(tan(shot.fieldOfView * .pi / 360) / exp2(s.zoom))
        epsilon = max(0.00012, 0.0016 / exp2(s.zoom))
        sine = sin(shot.roll * .pi / 180)
        cosine = cos(shot.roll * .pi / 180)
        operations = shot.order.filter { shot.enabled.contains($0) }
        tint = Self.palette(s.hue)
        edge = Self.palette(s.hue + 0.34)
    }

    private static func palette(_ hue: Double) -> V {
        let h = hue * 2 * .pi
        let v = V(cos(h), cos(h - 2.0943951), cos(h - 4.1887902)) * 0.5 + V(repeating: 0.5)
        return v * v + V(repeating: 0.018)
    }

    private func distance(_ point: V) -> Double {
        var p = point
        var divisor = 1.0
        for op in operations {
            switch op {
            case .mirror:
                p.x = abs(p.x) - shot.mirror
            case .roll:
                p = V(cosine * p.x - sine * p.y, sine * p.x + cosine * p.y, p.z)
            case .twist:
                let angle = shot.twist * p.y
                let a = sin(angle), b = cos(angle)
                divisor += abs(shot.twist) * hypot(p.x, p.z)
                p = V(b * p.x + a * p.z, p.y, b * p.z - a * p.x)
            case .fold:
                let extent = shot.fold
                p.y = 2 * min(max(p.y, -extent), extent) - p.y
            }
        }
        return R.distance(p, shot.scene) / divisor
    }

    private func march(_ origin: V, _ ray: V, steps: Int, start: Double) -> Double? {
        var t = start
        for _ in 0..<steps {
            let d = distance(origin + t * ray)
            guard d.isFinite else { return nil }
            if d <= epsilon { return t }
            t += min(0.5, 0.77 * d)
            if t > 9 { return nil }
        }
        return nil
    }

    var centreDepth: Double? {
        march(eye, forward, steps: shot.steps, start: 0)
    }

    private func normal(_ p: V) -> V {
        let e = epsilon * 1.7
        let a = V(1, -1, -1), b = V(-1, -1, 1), c = V(-1, 1, -1), d = V(1, 1, 1)
        let ab = a * distance(p + a * e) + b * distance(p + b * e)
        let cd = c * distance(p + c * e) + d * distance(p + d * e)
        return R.unit(ab + cd)
    }

    private func environment(_ ray: V) -> V {
        let sky = 0.5 + 0.5 * ray.y
        let glow = pow(max(0, R.dot(ray, key)), 16)
        let base = V(0.002, 0.004, 0.009) + tint * (0.014 + 0.07 * sky * sky)
        return base + (V(repeating: 0.08) + edge * 0.24) * (glow + 0.1 * shot.haze)
    }

    private func surface(_ p: V, _ n: V, _ ray: V) -> V {
        let ndl = max(0, R.dot(n, key))
        let facing = FractalScene.bound(-R.dot(n, ray), 0, 1)
        let fresnel = pow(1 - facing, 3)
        let polished = pow(max(0, R.dot(n, R.unit(key - ray))), 48)
        let phase = shot.scene.hue + 0.21 * R.length(p) + 0.11 * sin(7 * p.y + n.x)
        let pigment = Self.palette(phase)
        let metal = pigment * (0.09 + 0.58 * ndl) + V(repeating: 0.009 + 1.8 * polished)
        let reflection = Self.palette(phase + 0.31 + 0.12 * n.y)
        return metal + shot.rim * fresnel * (reflection * 1.3 + V(repeating: 0.08))
    }

    private func ambient(_ p: V, _ n: V) -> Double {
        if shot.occlusion == 0 { return 1 }
        var shade = 0.0
        for i in 1...4 {
            let h = Double(i * i) * 0.012
            shade += FractalScene.bound(1 - distance(p + h * n) / h, 0, 1)
        }
        return 1 - 0.22 * shot.occlusion * shade
    }

    // One cosine-weighted secondary ray. Include the environment when it escapes.
    private func indirect(_ p: V, _ n: V, _ u: Double, _ v: Double) -> V {
        let tangent = R.unit(R.cross(n, abs(n.y) < 0.95 ? V(0, 1, 0) : V(1, 0, 0)))
        let phi = 2 * Double.pi * u
        let disc = tangent * cos(phi) + R.cross(n, tangent) * sin(phi)
        let ray = R.unit(n * sqrt(1 - v) + disc * sqrt(v))
        let origin = p + n * (epsilon * 6)
        guard let t = march(origin, ray, steps: min(48, shot.steps), start: epsilon * 2) else {
            return environment(ray)
        }
        let q = origin + t * ray
        return surface(q, normal(q), ray)
    }

    // Scrambled Halton samples. The pixel scramble is local and reproducible across pauses.
    private static func sample01(_ index: Int, _ base: Int, _ salt: UInt32) -> Double {
        var hash = salt &* 0x7feb352d
        hash = (hash ^ (hash >> 15)) &* 0x846ca68b
        hash ^= hash >> 16
        var value = Double(hash) / 4294967296.0
        var n = index + 1, factor = 1.0
        while n > 0 {
            factor /= Double(base)
            value += Double(n % base) * factor
            n /= base
        }
        return value - floor(value)
    }

    func sample(x: Int, y: Int, index: Int) -> V {
        let seed = UInt32(x + 4096 * y)
        let multi = shot.samples > 1
        let jx = multi ? Self.sample01(index, 2, seed) : 0.5
        let jy = multi ? Self.sample01(index, 3, seed &+ 117) : 0.5
        let sx = (2 * (Double(x) + jx) - width) / height
        let sy = 1 - 2 * (Double(y) + jy) / height
        let plane = sx * right + sy * up
        var ray: V
        if shot.lens == .fisheye {
            let theta = min(Double.pi * 0.95, hypot(sx, sy) * lensAngle)
            ray = R.unit(forward * cos(theta) + R.unit(plane) * sin(theta))
        } else {
            ray = R.unit(forward + tan(lensAngle) * plane)
        }
        var origin = eye
        if multi, shot.aperture > 0 {
            let radius = shot.aperture * sqrt(Self.sample01(index, 5, seed &+ 257))
            let angle = 2 * Double.pi * Self.sample01(index, 7, seed &+ 383)
            let target = eye + ray * (shot.focus / max(0.1, R.dot(ray, forward)))
            origin += radius * (cos(angle) * right + sin(angle) * up)
            ray = R.unit(target - origin)
        }
        let sky = environment(ray)
        guard let t = march(origin, ray, steps: shot.steps, start: 0) else { return sky }
        let p = origin + ray * t
        let n = normal(p)
        var colour = surface(p, n, ray) * ambient(p, n)
        if shot.bounce {
            let spill = indirect(p, n, Self.sample01(index, 11, seed &+ 593), Self.sample01(index, 13, seed &+ 737))
            colour += spill * (tint * 0.35 + V(repeating: 0.18))
        }
        let transmission = exp(-shot.haze * max(t - 1.65, 0) * 0.54)
        return colour * transmission + (sky * 2 + V(repeating: 0.025)) * (1 - transmission)
    }
}
