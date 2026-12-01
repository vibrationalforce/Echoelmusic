import EchoelCore
import Foundation
import Synchronization

/// One explicitly started sensor run. Its gate only coordinates the sensor callback, watchdog and
/// stop. The renderer never enters the gate. Each run has its own instance, including after resume.
public final class PhoneMotionFeed: Sendable {
    private struct State: Sendable {
        var running = true
        var latest: Double?
        var motion = PhoneMotion()
        var tilt = TiltFilterControl()
        let run: TiltFilterControl.Run

        init(range: TiltFilterControl.Range) { run = tilt.begin(range: range) }
    }

    private let state: Mutex<State>
    private let output: ModulationInputs
    private let handFilter: HandFilterBinding?

    public init(output: ModulationInputs, handFilter: HandFilterBinding? = nil, range: TiltFilterControl.Range = .standard) {
        self.output = output
        self.handFilter = handFilter
        self.state = Mutex(State(range: range))
    }

    public func take(_ reading: PhoneMotion.Reading, at now: Double) {
        state.withLock { state in
            guard state.running, now.isFinite else { return }
            if let handFilter {
                state.tilt.take(roll: reading.roll, stamp: reading.seconds, now: now, run: state.run)
                handFilter.update(state.tilt.value)
                return
            }
            guard reading.seconds.isFinite, reading.seconds <= now,
                  (now - reading.seconds < PhoneMotion.maximumGapSeconds),
                  reading.seconds > (state.latest ?? -.infinity) else { return }
            state.latest = reading.seconds
            let values = state.motion.take(reading)
            for source in PhoneMotion.sources {
                output.set(source, values.value(for: source), mayLeaveDevice: BioEgressPolicy.allowsEgress(.motion))
            }
        }
    }

    /// Called even in the absence of callbacks. Both time arguments use the CoreMotion clock.
    public func isMeasuring(at now: Double) -> Bool {
        state.withLock { state in
            guard state.running else { return false }
            if let handFilter {
                state.tilt.expire(at: now, run: state.run)
                handFilter.update(state.tilt.value)
                return state.tilt.value != nil
            }
            guard let latest = state.latest else { return false }
            if now.isFinite, now - latest < PhoneMotion.maximumGapSeconds {
                return state.motion.values != .absent
            }
            state.latest = nil
            state.motion.reset()
            for source in PhoneMotion.sources { output.set(source, nil) }
            return false
        }
    }

    /// Freshness is a sensor responsibility. A busy editor may delay a status label, never
    /// the release of an expired control. The owner cancels the task when the run ends.
    public func startWatchdog(onChange: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        Task.detached(priority: .utility) { [self] in
            var wasMeasuring = false
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                let measured = isMeasuring(at: ProcessInfo.processInfo.systemUptime)
                if measured != wasMeasuring {
                    wasMeasuring = measured
                    onChange()
                }
            }
        }
    }

    public func stop() {
        state.withLock { state in
            guard state.running else { return }
            state.running = false
            if let handFilter { handFilter.close() }
            else { for source in PhoneMotion.sources { output.set(source, nil) } }
        }
    }
}
