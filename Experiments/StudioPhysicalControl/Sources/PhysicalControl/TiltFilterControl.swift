import EchoelCore
import EchoelEngine
import Foundation

/// A session-scoped, calibrated control signal for a local bipolar filter route.
/// Give this value one owner on the sensor queue. All times use the same monotonic clock.
/// After a transition the owner publishes the value to its exclusively owned motion cell.
public struct TiltFilterControl: Sendable {
    public enum State: Equatable, Sendable {
        case off, waiting, active, paused
    }

    /// Retain the token with the sensor callback. Late callbacks from an ended run never re-arm it.
    public struct Run: Equatable, Sendable {
        fileprivate let id: UUID
    }

    public enum Range: Sendable {
        case smallMovement, standard, wideMovement

        fileprivate var radians: Double {
            switch self {
            case .smallMovement: .pi / 12
            case .standard: .pi / 4
            case .wideMovement: .pi / 2
            }
        }
    }

    public private(set) var state: State = .off
    public private(set) var value: Double?
    private var run: Run?
    private var range: Range = .standard
    private var anchor: Double?
    private var newest: Double?
    private var ignoreThrough: Double?
    private var decoder = PhoneMotion()

    public init() {}

    /// Call only after a deliberate start or resume. The first current reading becomes the neutral.
    @discardableResult
    public mutating func begin(range: Range) -> Run {
        stop()
        self.range = range
        let token = Run(id: UUID())
        run = token
        state = .waiting
        return token
    }

    public mutating func pause() {
        guard state != .off else { return }
        stop()
        state = .paused
    }

    public mutating func stop() {
        run = nil
        ignoreThrough = nil
        clearReading()
        state = .off
    }

    /// The watchdog must also run when CoreMotion stops calling back.
    public mutating func expire(at now: Double, run token: Run) {
        guard token == run, now.isFinite, let newest, now - newest >= PhoneMotion.maximumGapSeconds else { return }
        clearReading()
        ignoreThrough = newest + PhoneMotion.maximumGapSeconds
        state = .waiting
    }

    /// A finite, current roll in radians; time and arrival are boot-relative seconds.
    public mutating func take(roll: Double, stamp: Double, now: Double, run token: Run) {
        guard token == run, now.isFinite else { return }
        expire(at: now, run: token)
        guard stamp.isFinite, stamp <= now, (now - stamp < PhoneMotion.maximumGapSeconds),
              stamp > (ignoreThrough ?? -.infinity), stamp > (newest ?? -.infinity) else { return }
        guard roll.isFinite, abs(roll) <= .pi else {
            clearReading()
            ignoreThrough = stamp
            state = .waiting
            return
        }
        let zero = anchor ?? roll
        anchor = zero
        newest = stamp
        // Short signed angular travel also works across the -pi/pi seam.
        let distance = atan2(sin(roll - zero), cos(roll - zero))
        let share = min(1, max(-1, distance / range.radians))
        // Reuse Studio's time-based smoothing. Its tilt normalizer takes the sine of the input.
        let sample = PhoneMotion.Reading(seconds: stamp, roll: asin(share), pitch: 0, yawRate: 0,
                                         accelerationX: 0, accelerationY: 0, accelerationZ: 0)
        value = decoder.take(sample).tiltX
        state = .active
    }

    /// Called by the control owner (never the audio render callback), including after stop or expiry.
    /// This experiment can drive local synthesis; the same cell stays opaque to an external route.
    public func publish(to inputs: ModulationInputs) {
        inputs.set(.motionTiltX, value, mayLeaveDevice: false)
    }

    private mutating func clearReading() {
        anchor = nil
        newest = nil
        value = nil
        decoder.reset()
    }
}
