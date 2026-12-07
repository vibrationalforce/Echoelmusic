import Foundation

/// A percussion onset from gravity-free acceleration. Require a quiet interval before the first
/// strike and between shakes, so ringing, a fresh sensor stream and a single held peak stay silent.
public struct ShakeTrigger: Sendable {
    public static let quietSeconds = 0.18
    private var previous: Double?
    private var quietSince: Double?
    private var armed = false

    public init() {}

    public mutating func take(_ reading: PhoneMotion.Reading) -> Bool {
        let time = reading.seconds
        let x = reading.accelerationX, y = reading.accelerationY, z = reading.accelerationZ
        guard time.isFinite, x.isFinite, y.isFinite, z.isFinite else {
            self = ShakeTrigger()
            return false
        }
        if let previous, time <= previous || time - previous > PhoneMotion.maximumGapSeconds {
            self = ShakeTrigger()
        }
        previous = time
        let strength = hypot(hypot(x, y), z)
        if strength < 0.2 {
            let start = quietSince ?? time
            quietSince = start
            if time - start >= Self.quietSeconds { armed = true }
        } else {
            quietSince = nil
            if armed, strength >= 1.2 {
                armed = false
                return true
            }
        }
        return false
    }
}
