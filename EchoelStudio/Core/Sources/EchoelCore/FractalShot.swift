import Foundation

/// Device-local still settings. The existing song format and Metal uniform layout are independent.
public struct FractalShot: Equatable, Codable, Sendable {
    public enum Operation: String, CaseIterable, Codable, Sendable {
        case mirror, roll, twist, fold
    }

    public enum Lens: String, CaseIterable, Codable, Sendable {
        case perspective, fisheye
    }

    public enum Look: String, CaseIterable, Codable, Sendable {
        case tide, prism, ember
    }

    public var scene = FractalScene()
    public var order = Operation.allCases
    public var enabled: Set<Operation> = []
    public var mirror = 0.32
    public var roll = 25.0
    public var twist = 0.55
    public var fold = 0.54
    public var lens = Lens.perspective
    public var fieldOfView = 48.0
    public var focus = 3.15
    public var aperture = 0.0
    public var exposure = 0.0
    public var rim = 0.8
    public var haze = 0.16
    public var occlusion = 0.65
    public var bounce = false
    public var denoise = true
    public var samples = 1
    public var steps = 96

    public init() {}

    public static func restored(current: Data, previous: Data) -> Self {
        let decoder = JSONDecoder()
        if current.count <= 8192, let shot = try? decoder.decode(Self.self, from: current) {
            return shot.checked
        }
        var result = Self()
        if previous.count <= 2048, let scene = try? decoder.decode(FractalScene.self, from: previous) {
            result.scene = scene.clamped
            result.fieldOfView = 2 * atan(0.48) * 180 / .pi
        }
        return result.checked
    }

    public static func preset(_ look: Look) -> Self {
        var s = Self()
        switch look {
        case .tide:
            s.scene.hue = 0.435
            s.exposure = -0.5
            s.scene.yaw = 0.74
            s.scene.pitch = 0.09
            s.scene.zoom = 1.03
            s.scene.power = 7
            s.enabled = [.roll, .twist]
            s.roll = -26
            s.twist = 0.82
            s.rim = 1.15
        case .prism:
            s.scene.form = .sponge
            s.scene.yaw = 0.61
            s.scene.pitch = -0.5
            s.scene.hue = 0.21
            s.exposure = -0.42
            s.scene.zoom = 0.7
            s.fieldOfView = 54
            s.lens = .fisheye
            s.enabled = [.mirror, .roll, .twist]
            s.twist = -0.51
            s.haze = 0.28
        case .ember:
            s.scene.form = .orbit
            s.scene.zoom = 1.25
            s.scene.hue = 0.70
            s.exposure = -0.6
            s.scene.pitch = 0.58
            s.enabled = [.roll, .fold, .twist]
            s.roll = 42
            s.twist = -0.92
            s.haze = 0.21
            s.rim = 1.45
        }
        return s
    }

    /// A single centre ray. Keep the current distance if it misses the subject.
    @discardableResult
    public mutating func focusOnCentre() -> Bool {
        guard let depth = FractalOptics(checked, width: 1, height: 1).centreDepth,
              (1...7).contains(depth) else { return false }
        focus = depth
        return true
    }

    public var checked: Self {
        var s = self
        s.scene = scene.clamped
        if s.scene.yaw > .pi { s.scene.yaw -= 2 * .pi }
        if s.scene.yaw < -.pi { s.scene.yaw += 2 * .pi }
        if order.count != Operation.allCases.count || Set(order) != Set(Operation.allCases) {
            s.order = Operation.allCases
        }
        s.mirror = FractalScene.bound(mirror, 0, 0.85, 0.32)
        s.roll = FractalScene.bound(roll, -180, 180)
        s.twist = FractalScene.bound(twist, -1.5, 1.5)
        s.fold = FractalScene.bound(fold, 0.2, 1.1, 0.54)
        s.fieldOfView = FractalScene.bound(fieldOfView, 18, 98, 48)
        s.focus = FractalScene.bound(focus, 1, 7, 3.15)
        s.aperture = FractalScene.bound(aperture, 0, 0.25)
        s.exposure = FractalScene.bound(exposure, -3, 3)
        s.rim = FractalScene.bound(rim, 0, 2, 0.8)
        s.haze = FractalScene.bound(haze, 0, 1, 0.16)
        s.occlusion = FractalScene.bound(occlusion, 0, 1, 0.65)
        s.samples = [1, 4, 12].contains(samples) ? samples : 1
        s.steps = min(max(steps, 32), 160)
        return s
    }

    public mutating func move(_ operation: Operation, earlier: Bool) {
        guard let i = order.firstIndex(of: operation) else { return }
        let j = i + (earlier ? -1 : 1)
        if order.indices.contains(j) { order.swapAt(i, j) }
    }
}

/// A resumable exposure. Scanlines and samples always accumulate in the same order.
/// Only complete frames leave the worker. Pause and cancellation never publish a partial image.
public struct FractalFilm: Sendable {
    private let optics: FractalOptics
    public let width: Int
    public let height: Int
    private var radiance: [SIMD3<Double>]
    public private(set) var completedRows = 0
    public var totalRows: Int { height * optics.shot.samples }
    public var finished: Bool { completedRows == totalRows }

    public init?(_ shot: FractalShot, width: Int, height: Int) {
        guard (1...FractalRenderer.maxDimension).contains(width),
              (1...FractalRenderer.maxDimension).contains(height) else { return nil }
        self.width = width
        self.height = height
        optics = FractalOptics(shot.checked, width: width, height: height)
        radiance = .init(repeating: .zero, count: width * height)
    }

    @discardableResult
    public mutating func advance(rows: Int) -> Bool {
        guard rows > 0 else { return false }
        for _ in 0..<min(rows, totalRows - completedRows) {
            if Task.isCancelled { return false }
            let y = completedRows % height
            let sample = completedRows / height
            for x in 0..<width {
                radiance[y * width + x] += optics.sample(x: x, y: y, index: sample)
            }
            completedRows += 1
        }
        return true
    }

    public func rgb8() -> [UInt8]? {
        guard finished, !Task.isCancelled else { return nil }
        let gain = exp2(optics.shot.exposure) / Double(optics.shot.samples)
        var rgb = [UInt8]()
        rgb.reserveCapacity(width * height * 3)
        let filter = optics.shot.denoise && optics.shot.samples > 1
        for index in radiance.indices {
            if index % width == 0, Task.isCancelled { return nil }
            let pixel = filter ? smoothed(index) : radiance[index]
            for channel in 0..<3 {
                let x = FractalScene.bound(pixel[channel] * gain, 0, 100)
                // Filmic shoulder and sRGB encoding after linear accumulation.
                let v = min(1, x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14))
                let value = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
                rgb.append(UInt8((value * 255).rounded()))
            }
        }
        return rgb
    }

    /// Bilateral filtering over a 3×3 window. Range weights use mean linear colour
    /// so changing exposure does not change which neighbours influence an edge.
    private func smoothed(_ index: Int) -> SIMD3<Double> {
        let x = index % width, y = index / width
        let centre = radiance[index]
        let n = Double(optics.shot.samples)
        var sum = SIMD3<Double>.zero
        var divisor = 0.0
        for ny in max(0, y - 1)...min(height - 1, y + 1) {
            for nx in max(0, x - 1)...min(width - 1, x + 1) {
                let colour = radiance[ny * width + nx]
                let d = (colour - centre) / n
                let spatial = (nx == x ? 1.0 : 0.68) * (ny == y ? 1.0 : 0.68)
                let weight = spatial / (1 + 16 * FractalRenderer.dot(d, d))
                sum += colour * weight
                divisor += weight
            }
        }
        return sum / divisor
    }
}
