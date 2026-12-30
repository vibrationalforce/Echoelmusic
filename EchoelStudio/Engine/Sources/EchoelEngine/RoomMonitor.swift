import EchoelCore
import EchoelDSP
import Foundation
import Synchronization

/// Compiled while building the hardware graph. Never constructed in a song or export.
/// Each section belongs to one discrete hardware output. Bypass is a short linear blend.
public final class RoomMonitor: @unchecked Sendable {
    private struct Strip {
        let output: Int
        var first = Biquad(), second = Biquad(), third = Biquad()
        var wet: Float = 0

        init?(_ output: Int, cuts: [RoomCut], rate: Double) {
            guard (1...3).contains(cuts.count), cuts.allSatisfy({
                (50...500).contains($0.hz) && (-6...0).contains($0.gainDB) && (1...8).contains($0.q)
            }) else { return nil }
            self.output = output
            for (index, cut) in cuts.enumerated() {
                let b = Biquad.make(.bell, hz: cut.hz, gain: cut.gainDB, q: cut.q, sampleRate: rate)
                switch index {
                case 0: first = b
                case 1: second = b
                default: third = b
                }
            }
        }

        mutating func process(_ data: UnsafeMutablePointer<Float>, frames: Int, on: Bool, step: Float) {
            guard on || wet > 0 else { return }
            for i in 0..<frames {
                let dry = data[i].isFinite ? data[i] : 0
                let a = first.process(dry)
                let b = second.process(a)
                let filtered = third.process(b)
                wet = on ? min(1, wet + step) : max(0, wet - step)
                let y = dry + wet * (filtered - dry)
                // A cut can still raise a transient through phase shift. Keep the output ceiling.
                data[i] = y.isFinite ? min(0.8912509, max(-0.8912509, y)) : 0
                if wet == 0 {
                    first.reset()
                    second.reset()
                    third.reset()
                    return
                }
            }
        }
    }

    private let enabled = Atomic<Bool>(false)
    private let detached = Atomic<Bool>(false)
    private let channelCount: Int
    private let step: Float
    private var strips: [Strip]

    public init?(sampleRate: Double, channels: Int, cuts: [Int: [RoomCut]]) {
        guard (32_000...192_000).contains(sampleRate),
              (1...Track.outputChannelLimit).contains(channels), !cuts.isEmpty else { return nil }
        var result: [Strip] = []
        for (index, bands) in cuts {
            guard (0..<channels).contains(index), let strip = Strip(index, cuts: bands, rate: sampleRate) else { return nil }
            result.append(strip)
        }
        channelCount = channels
        step = Float(1 / (0.015 * sampleRate))
        strips = result
    }

    public func enable(_ on: Bool) { enabled.store(on, ordering: .releasing) }
    /// Graph invalidated, route changed or a streaming tap needs the unprocessed source.
    public func detach() { detached.store(true, ordering: .releasing) }

    public func process(_ outputs: UnsafePointer<UnsafeMutablePointer<Float>>, channels: Int, frames: Int) {
        guard channels == channelCount, frames > 0, !detached.load(ordering: .acquiring) else { return }
        let on = enabled.load(ordering: .acquiring)
        for i in strips.indices {
            let buffer = outputs[strips[i].output]
            strips[i].process(buffer, frames: frames, on: on, step: step)
        }
    }
}

/// Exclusive calibration graph. The output side plays only after the selected mic has
/// delivered real samples. While waiting, between runs, after loss or on cancel it is silent.
/// The UI owns start/take, the sink writes mic samples and the source reads the sweep.
public final class RoomProbe: @unchecked Sendable {
    public let sampleRate: Double
    public let channels: Int
    private let stimulus: AudioRing
    private let recorded: AudioRing
    private let input = Atomic<Int>(-1)
    private let output = Atomic<Int>(-1)
    private let state = Atomic<Int>(0)
    private let started = Atomic<Bool>(false)
    public var hasStarted: Bool { started.load(ordering: .acquiring) }
    private static let idle = 0, armed = 1, running = 2, done = 3, stopped = 4, drained = 5

    public init?(sampleRate: Double, channels: Int) {
        guard (32_000...192_000).contains(sampleRate), (1...Track.outputChannelLimit).contains(channels) else { return nil }
        self.sampleRate = sampleRate
        self.channels = channels
        stimulus = AudioRing(capacity: Int(3.5 * sampleRate))
        recorded = AudioRing(capacity: Int(4.25 * sampleRate))
    }

    public var invalid: Bool { state.load(ordering: .acquiring) == Self.stopped }
    public var complete: Bool { state.load(ordering: .acquiring) == Self.done }
    public var requestedInput: Int? {
        let status = state.load(ordering: .acquiring)
        guard status == Self.armed || status == Self.running || status == Self.drained else { return nil }
        return input.load(ordering: .relaxed)
    }

    public func cancel() { state.store(Self.stopped, ordering: .releasing) }

    /// On the control thread, with an optional physical verification of the proposed filter.
    public func start(input: Int, output: Int, verify: [RoomCut] = []) -> Bool {
        guard state.load(ordering: .acquiring) == Self.idle, (0..<Track.inputChannelLimit).contains(input),
              (0..<channels).contains(output), stimulus.available == 0, recorded.available == 0 else { return false }
        var samples = RoomMeasurement.sweep(sampleRate: sampleRate)
        if !verify.isEmpty {
            guard let filter = RoomMonitor(sampleRate: sampleRate, channels: 1, cuts: [0: verify]) else { return false }
            filter.enable(true)
            samples.withUnsafeMutableBufferPointer { buffer in
                guard var pointer = buffer.baseAddress else { return }
                filter.process(&pointer, channels: 1, frames: buffer.count)
            }
            // Also cap verification transients at the probe's peak.
            for i in samples.indices { samples[i] = min(0.015, max(-0.015, samples[i])) }
        }
        let count = samples.withUnsafeBufferPointer { buffer -> Int in
            guard let start = buffer.baseAddress else { return 0 }
            return stimulus.write(start, count: buffer.count)
        }
        guard count == stimulus.capacity else { cancel(); return false }
        started.store(true, ordering: .releasing)
        self.input.store(input, ordering: .relaxed)
        self.output.store(output, ordering: .relaxed)
        return state.compareExchange(expected: Self.idle, desired: Self.armed, ordering: .releasing).exchanged
    }

    public func receive(_ samples: UnsafePointer<Float>, count: Int) {
        guard count > 0, requestedInput != nil else { return }
        let n = min(recorded.capacity - recorded.available, count)
        for i in 0..<n where !samples[i].isFinite || abs(samples[i]) >= 0.99 {
            cancel()
            return
        }
        recorded.write(samples, count: n)
        _ = state.compareExchange(expected: Self.armed, desired: Self.running, ordering: .releasing)
        if recorded.available == recorded.capacity {
            if !state.compareExchange(expected: Self.drained, desired: Self.done, ordering: .acquiringAndReleasing).exchanged { cancel() }
        }
    }

    public func render(_ outputs: UnsafePointer<UnsafeMutablePointer<Float>>, count: Int, frames: Int) {
        guard frames > 0 else { return }
        for i in 0..<count { outputs[i].update(repeating: 0, count: frames) }
        guard count == channels else { cancel(); return }
        guard state.load(ordering: .acquiring) == Self.running else { return }
        // The microphone can stall without a route notification. Never run more than
        // 150 ms ahead of actual captured frames, including this callback.
        let remaining = stimulus.available
        let sent = stimulus.capacity - remaining
        guard sent + min(frames, remaining) <= recorded.available + Int(sampleRate * 0.15) else {
            cancel()
            return
        }
        let index = output.load(ordering: .relaxed)
        _ = stimulus.read(into: outputs[index], count: frames)
        if stimulus.available == 0 {
            _ = state.compareExchange(expected: Self.running, desired: Self.drained, ordering: .releasing)
        }
    }

    public func take() -> [Float]? {
        guard complete else { return nil }
        var samples = [Float](repeating: 0, count: recorded.capacity)
        let count = samples.withUnsafeMutableBufferPointer { buffer -> Int in
            guard let start = buffer.baseAddress else { return 0 }
            return recorded.read(into: start, count: buffer.count)
        }
        guard count == recorded.capacity,
              state.compareExchange(expected: Self.done, desired: Self.idle, ordering: .acquiringAndReleasing).exchanged else { return nil }
        return samples
    }
}
