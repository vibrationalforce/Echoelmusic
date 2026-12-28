import Foundation

/// A stored measurement is a calibration, not proof of the next render's LUFS.
public struct MasteringCalibration: Codable, Equatable, Sendable {
    public var target: Double
    public var reference: Double
    public var referenceGain: Double
    public var response: Double
    /// Nil decodes the first draft's implicit enabled state. False holds calibration without applying it.
    public var enabled: Bool?
    public var isEnabled: Bool { enabled ?? true }

    public init(target: Double, reference: Double, referenceGain: Double, response: Double = 1, enabled: Bool = true) {
        self.target = target
        self.reference = reference
        self.referenceGain = referenceGain
        self.response = response
        self.enabled = enabled ? nil : false
    }

    public var isValid: Bool {
        target.isFinite && reference.isFinite && reference > -70 && referenceGain.isFinite
            && (-24...18).contains(referenceGain) && response.isFinite && response > 0
    }
}

// Persistent calibration comes from parameter state. Recall settles at once;
// running target edits glide. The settled manual path retains the old gain.
public struct MasteringDrive: Sendable {
    public private(set) var currentDB = 0.0
    public private(set) var requestedDB = 0.0
    public private(set) var active = false
    public private(set) var moving = false
    public private(set) var limited = false
    private var primed = false
    private var glide = 1.0

    public init() {}
    public mutating func prepare(rate: Double) {
        let fs = rate.isFinite ? min(max(rate, 1000), 1536000) : 48000
        glide = -Foundation.expm1(-1 / (0.020 * fs))
        currentDB = 0
        requestedDB = 0
        active = false
        moving = false
        limited = false
        primed = false
    }
    public mutating func configure(manual: Double, calibration: MasteringCalibration?) {
        let manual = manual.isFinite ? min(max(manual, 0), 18) : 0
        let wasActive = active
        if let calibration, calibration.isEnabled, calibration.isValid {
            let target = min(max(calibration.target, -30), -5)
            let slope = min(max(calibration.response, 0.5), 1)
            let desired = calibration.referenceGain + (target - calibration.reference) / slope
            requestedDB = min(max(desired, -24), 18)
            limited = requestedDB != desired
            active = true
        } else {
            active = false
            limited = false
            requestedDB = manual
        }
        if !primed || (!active && !wasActive && !moving) { currentDB = requestedDB }
        primed = true
        moving = currentDB != requestedDB
    }
    public mutating func tickDB() -> Double {
        if moving {
            let delta = requestedDB - currentDB
            currentDB = abs(delta) < 1e-8 ? requestedDB : currentDB + glide * delta
            moving = currentDB != requestedDB
        }
        return currentDB
    }
}
