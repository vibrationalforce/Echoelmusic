import Foundation

/// The direction the device's back points in a gravity-aligned frame. Rotation about this ray
/// (portrait to landscape) leaves it unchanged. This measurement contains no distance or location.
public struct PointingDirection: Equatable, Sendable {
    fileprivate let ray: SIMD3<Double>

    public init?(x: Double, y: Double, z: Double) {
        let vector = SIMD3(x, y, z)
        let norm = (x * x + y * y + z * z).squareRoot()
        guard norm.isFinite, norm > 1e-6 else { return nil }
        ray = vector / norm
    }

    /// The third row and column of the attitude matrix, checked against the reported
    /// device gravity. The basis that maps reference up into the device must agree with -gravity;
    /// its inverse maps the rear-facing device axis into the reference frame.
    public init?(zRow: SIMD3<Double>, zColumn: SIMD3<Double>, gravity: SIMD3<Double>) {
        let rowError = zRow + gravity, columnError = zColumn + gravity
        func squaredLength(_ v: SIMD3<Double>) -> Double { v.x * v.x + v.y * v.y + v.z * v.z }
        let a = squaredLength(rowError), b = squaredLength(columnError)
        guard (0.99...1.01).contains(squaredLength(gravity)),
              (0.99...1.01).contains(squaredLength(zRow)), (0.99...1.01).contains(squaredLength(zColumn)),
              min(a, b) <= 0.01 else { return nil }
        let rear = -(a <= b ? zColumn : zRow)
        self.init(x: rear.x, y: rear.y, z: rear.z)
    }

    fileprivate var horizontal: Double { hypot(ray.x, ray.y) }
}

/// A neutral pose lasts only for the current continuous motion measurement. The display polls this
/// state; capture and Apply can independently recheck the sensor clock between display updates.
public struct PointingCalibration: Sendable {
    public struct Status: Equatable, Sendable {
        public var canSetNeutral = false
        public var reference: UUID?
        public var canPreview = false
        public init() {}
    }

    public struct Position: Equatable, Sendable {
        public let reference: UUID
        /// Right and up of the chosen neutral direction, each -1 ... 1.
        public let right: Double
        public let up: Double

        /// Pan follows horizontal direction; on the native synth, vertical direction spans its
        /// cutoff control on the same exponential scale as the instrument. Both are one song edit.
        @MainActor public func preview(in store: ProjectStore, track id: TrackID) throws -> CreativeSongTool.Preview {
            guard let track = store.project.track(id), track.kind != .video else {
                throw MappingPreset.Failure.unsupportedTarget
            }
            let pan = (right * 100).rounded() / 100
            var plan = [Command.setPan(.track(id), pan: pan)]
            let percent = Int((abs(pan) * 100).rounded())
            var detail = pan == 0 ? "Pan center" : "Pan \(percent)% " + (pan < 0 ? "left" : "right")
            let cutoff = ParameterAddress(.track(id), SynthParameter.cutoff.key)
            if track.kind == .instrument, track.instrument.device == .synth,
               let descriptor = store.project.descriptor(for: cutoff) {
                let hz = descriptor.value(forNormalized: (up + 1) / 2).rounded()
                plan.append(.setInstrumentParameter(id, key: SynthParameter.cutoff.key.rawValue, value: hz))
                detail += " · Cutoff " + String(Int(hz)) + " Hz"
            }
            return try CreativeSongTool.Preview(plan, title: "Pointing", detail: detail, store: store)
        }
    }

    private var latest: PointingDirection?
    private var timestamp: Double?
    private var neutral: PointingDirection?
    private var reference: UUID?

    public init() {}

    public mutating func observe(_ direction: PointingDirection?, seconds: Double) {
        guard seconds.isFinite else { self = Self(); return }
        if let previous = timestamp {
            guard seconds > previous else { return }
            if seconds - previous > PhoneMotion.maximumGapSeconds { forgetNeutral() }
        }
        timestamp = seconds
        latest = direction
        if direction == nil { forgetNeutral() }
    }

    public mutating func forgetNeutral() { neutral = nil; reference = nil }

    @discardableResult public mutating func setNeutral(at now: Double) -> Bool {
        guard let current = measured(at: now), current.horizontal >= 0.1 else { return false }
        neutral = current
        reference = UUID()
        return true
    }

    public mutating func status(at now: Double) -> Status {
        let current = measured(at: now)
        var state = Status()
        state.canSetNeutral = (current?.horizontal ?? 0) >= 0.1
        state.reference = reference
        state.canPreview = position(at: now) != nil
        return state
    }

    public mutating func position(at now: Double) -> Position? {
        guard let bearing = roomBearing(at: now), bearing.vector.y >= 0 else { return nil }
        return Position(reference: bearing.reference, right: max(-1, min(1, bearing.vector.x)),
                        up: max(-1, min(1, bearing.vector.z)))
    }

    /// The complete measured direction around the neutral basis. At a pole the azimuth
    /// is undefined, so keep the user's preceding azimuth. One bearing never sets distance.
    public mutating func objectPosition(at now: Double, keeping authored: SpatialPosition) -> (UUID, SpatialPosition)? {
        guard let bearing = roomBearing(at: now) else { return nil }
        let v = bearing.vector
        let azimuth = hypot(v.x, v.y) > 1e-8 ? -atan2(v.x, v.y) * 180 / .pi : authored.azimuth
        return (bearing.reference, SpatialPosition(azimuth: azimuth, elevation: asin(max(-1, min(1, v.z))) * 180 / .pi,
                                                   distance: authored.distance))
    }

    /// A unit sightline in the shared right/forward/up basis of this calibration.
    public mutating func roomBearing(at now: Double) -> RoomBearing? {
        guard let current = measured(at: now), let neutral, let reference else { return nil }
        let n = neutral.ray, p = current.ray, h = neutral.horizontal
        let forward = p.x * n.x + p.y * n.y + p.z * n.z
        let right = (p.x * n.y - p.y * n.x) / h
        let up = p.z * h - n.z * (p.x * n.x + p.y * n.y) / h
        return RoomBearing(reference: reference, vector: SIMD3(right, forward, up))
    }

    private mutating func measured(at now: Double) -> PointingDirection? {
        guard let timestamp, now.isFinite, (0...PhoneMotion.maximumGapSeconds).contains(now - timestamp) else {
            forgetNeutral()
            latest = nil
            return nil
        }
        return latest
    }
}
