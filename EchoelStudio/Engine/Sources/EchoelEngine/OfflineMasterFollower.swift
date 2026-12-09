import EchoelCore
import EchoelDSP
import EchoelKernels

/// For a pre-master stem or object, advance a separate full mix that feeds its master's detector.
/// Each export owns both sets of processors. The isolated signal never passes through master effects.
public final class OfflineMasterFollower: HostedProcessor, @unchecked Sendable {
    private let core: EngineCore
    private let detector: any HostedProcessor
    private let scratch: UnsafeMutablePointer<Float>
    private let instruments: [any HostedInstrument]
    private let processors: [any HostedProcessor]
    public let sampleRate: Double
    public let isBypassed = false
    public let insert: InsertID? = nil
    public let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    public var modulationLevel: Double? { detector.modulationLevel }
    public var renderFailures: Int {
        instruments.reduce(0) { $0 + $1.renderFailures } + processors.reduce(0) { $0 + $1.renderFailures }
    }

    public init?(project: Project, sampleRate: Double, samples: [MediaID: SampleBuffer],
                 units: [TrackID: any HostedInstrument], effects: [TrackID: [any HostedProcessor]],
                 master: [any HostedProcessor]) {
        guard project.modRoutes.contains(where: { $0.enabled && $0.source == .envelope1 }),
              let meter = master.first(where: { !$0.isBypassed && $0.sampleRate == sampleRate && $0.modulationLevel != nil })
        else { return nil }
        let mix = EngineCore(sampleRate: sampleRate)
        var slots = SlotAssigner(capacity: mix.slotCapacity)
        slots.update(for: project)
        let snapshot = EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                      sampleRate: sampleRate, generation: 1, samples: samples, units: units,
                                      effects: OfflineConvolution.chains(in: project, samples: samples, rate: sampleRate, hosted: effects),
                                      masterEffects: master, renderRecordedMotion: true,
                                      warped: RegionWarp.prepare(project, samples: samples),
                                      wavetables: Wavetables.prepare(project, samples: samples))
        guard snapshot.limited(toSlots: mix.slotCapacity, returnCapacity: EngineCore.returnCapacity).selectedFollower === meter
        else { return nil }
        self.sampleRate = sampleRate
        core = mix
        detector = meter
        instruments = Array(units.values)
        processors = effects.values.flatMap { $0 } + master
        scratch = .allocate(capacity: EngineCore.maximumFrames * 2)
        scratch.initialize(repeating: 0, count: EngineCore.maximumFrames * 2)
        mix.setClickEnabled(false)
        mix.publish(snapshot)
        mix.play()
    }

    deinit { scratch.deallocate() }

    public func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}

    public func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        var remaining = frames
        while remaining > 0 {
            let count = min(remaining, EngineCore.maximumFrames)
            let other = scratch + EngineCore.maximumFrames
            scratch.update(repeating: 0, count: count)
            other.update(repeating: 0, count: count)
            core.render(frameCount: count, left: scratch, right: other)
            remaining -= count
        }
    }
}
