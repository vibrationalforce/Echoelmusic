import Foundation

// Portable reference controller. The adapter supplies a verified full-program
// capture and places the true-peak limiter after this gain. No implied LUFS verification.
public struct LoudnessLink: Sendable {
    public private(set) var target = -8.0
    public private(set) var current = 0.0
    public private(set) var requested = 0.0
    private var anchorLUFS = -8.0, anchorGain = 0.0, slope = 1.0, glide = 1.0
    public private(set) var calibrated = false
    public private(set) var rangeLimited = false
    public init() {}
    private static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        min(max(value, low), high)
    }
    public mutating func prepare(rate: Double, gainDB: Double = 0) {
        let fs = rate.isFinite ? Self.clamp(rate, 1000, 1536000) : 48000
        glide = -Foundation.expm1(-1 / (0.020 * fs))
        current = gainDB.isFinite ? Self.clamp(gainDB, -24, 18) : 0
        requested = current
        calibrated = false
        rangeLimited = false
    }
    public mutating func invalidate() {
        calibrated = false
        rangeLimited = false
        requested = current
    }
    private mutating func update() {
        guard calibrated else { return }
        let desired = anchorGain + (target - anchorLUFS) / slope
        requested = Self.clamp(desired, -24, 18)
        rangeLimited = requested != desired
    }
    @discardableResult public mutating func setTarget(_ lufs: Double) -> Bool {
        guard lufs.isFinite else { return false }
        target = Self.clamp(lufs, -30, -5)
        update()
        return true
    }
    @discardableResult public mutating func calibrate(outputLUFS: Double, measuredGainDB: Double, response: Double) -> Bool {
        guard outputLUFS.isFinite, outputLUFS > -70, measuredGainDB.isFinite,
              (-24...18).contains(measuredGainDB), response.isFinite, response > 0 else {
            invalidate()
            return false
        }
        anchorLUFS = outputLUFS
        anchorGain = measuredGainDB
        slope = Self.clamp(response, 0.5, 1)
        calibrated = true
        update()
        return true
    }
    public mutating func tickDB() -> Double {
        let delta = requested - current
        current = abs(delta) < 1e-8 ? requested : current + glide * delta
        return current
    }
}
