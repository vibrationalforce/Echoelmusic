import Dispatch
import EchoelCore
import EchoelEngine
import Foundation

/// A paced, headless host comparison; no audio device or physical sensor is opened.
@main
struct MeasureTilt {
    static let frames = 256
    static let rate = 48_000.0
    static let blocks = 1_875  // ten seconds
    static let warmup = 375    // two seconds
    static var budgetNS: Double { Double(frames) * 1_000_000_000 / rate }

    static func main() async throws {
        let song = try phrase()
        print("condition,blocks,delivered_motion_samples,p50_us,p99_us,max_us,render_over_budget,late_finishes,nonfinite,peak")
        for moving in [false, true, true, false] {
            try await measure(song, moving: moving)
        }
    }

    /// The same two-beat chord on each pass; a single built-in synth and one local filter route.
    static func phrase() throws -> Project {
        let track = TrackID(), clip = ClipID()
        let notes = [48, 55, 60, 63].map { pitch in Note(pitch: pitch, velocity: 62, start: 0, length: 1_800) }
        let cutoff = SynthParameter.cutoff.key
        let routing = ModulationRoute(source: .motionTiltX, target: ParameterAddress(.track(track), cutoff),
                                      depth: 0.12, polarity: .bipolar)
        var song = Project()
        let commands: [Command] = [
            .addTrack(id: track, name: "Filter", kind: .instrument, index: nil),
            .setInstrumentParameter(track, key: cutoff.rawValue, value: 500),
            .createClip(track: track, id: clip, name: "Chord", length: 1_920), .addNotes(clip, notes),
            .placeClip(track: track, id: PlacementID(), clip: clip, start: 0), .setModRoute(routing)
        ]
        for command in commands { try command.apply(to: &song) }
        return song
    }

    /// The producer owns its calibrator and writes only the engine's lock-free input cell.
    static func producer(_ binding: HandFilterBinding) async -> Int {
        let clock = ContinuousClock()
        var control = TiltFilterControl()
        let run = control.begin(range: .standard)
        var samples = 0
        let start = clock.now
        while !Task.isCancelled {
            let time = ProcessInfo.processInfo.systemUptime
            let roll = 0.6 * sin(Double(samples) * 2 * .pi / 120)
            control.take(roll: roll, stamp: time, now: time, run: run)
            binding.update(control.value)
            samples += 1
            let next = start.advanced(by: .nanoseconds(Int64(samples) * 1_000_000_000 / 30))
            do { try await clock.sleep(until: next) } catch { break }
        }
        control.stop()
        binding.update(control.value)
        return samples
    }

    static func measure(_ song: Project, moving: Bool) async throws {
        guard let track = song.tracks.first else { return }
        let binding = HandFilterBinding(track: track.id)
        let engine = EngineCore(sampleRate: rate, slotCapacity: 1)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: song)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: song), project: song, slots: slots.slots,
                                      sampleRate: rate, generation: 1, handFilter: moving ? binding : nil))
        engine.setLoop(0..<1_920)
        engine.play()
        var left = [Float](repeating: 0, count: frames)
        var right = left
        var durations: [UInt64] = []
        durations.reserveCapacity(blocks)
        var over = 0, late = 0, nonfinite = 0
        var peak: Float = 0
        let task = moving ? Task.detached { await producer(binding) } : nil
        defer { task?.cancel() }
        let clock = ContinuousClock()
        let start = clock.now
        for i in 0..<(warmup + blocks) {
            let due = start.advanced(by: .nanoseconds(Int64(Double(i) * budgetNS)))
            try await clock.sleep(until: due)
            let before = DispatchTime.now().uptimeNanoseconds
            engine.render(frameCount: frames, left: &left, right: &right)
            let elapsed = DispatchTime.now().uptimeNanoseconds - before
            let finish = clock.now
            guard i >= warmup else { continue }
            durations.append(elapsed)
            if Double(elapsed) > budgetNS { over += 1 }
            if finish > due.advanced(by: .nanoseconds(Int64(budgetNS))) { late += 1 }
            for channel in [left, right] {
                for sample in channel {
                    if sample.isFinite { peak = max(peak, abs(sample)) } else { nonfinite += 1 }
                }
            }
        }
        task?.cancel()
        let samples = await task?.value ?? 0
        durations.sort()
        func microseconds(at percentile: Double) -> Double {
            let index = Int(ceil(percentile * Double(durations.count))) - 1
            return Double(durations[index]) / 1_000
        }
        print("\(moving ? "tilt" : "off"),\(blocks),\(samples),\(microseconds(at: 0.5)),\(microseconds(at: 0.99)),\(microseconds(at: 1)),\(over),\(late),\(nonfinite),\(peak)")
        guard nonfinite == 0, peak > 0, peak <= 1, !moving || samples > 0 else { throw InvalidMeasurement() }
    }

    struct InvalidMeasurement: Error {}
}
