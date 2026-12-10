import EchoelCore
import EchoelKernels
import Foundation

/// The routes on one mixer value (a track's or the master's volume or pan), compiled for the
/// render thread (wave W2). The value moves along its control's travel — the fader's, the pan
/// knob's — by the sum of the routes whose source is measured right now, clamped once, after the
/// last route; with every source absent it is exactly the stored or automated value. Arithmetic
/// is `Modulation.contribution`, the one the song's own rules use. Render-safe: no allocation,
/// no lock. Export can follow explicitly saved phone motion in song time.
/// Without an enabled take, only a live input can supply the reading. `lfo.1` and `weave.1` are read
/// from the song position (`Modulation.songLFO`, `Modulation.songWeave`), so they move an export
/// exactly as they move playback; `envelope.1` from the song's Envelope Follower after its last
/// piece, which the engine cuts on the song's 64-frame grid while such a route plays
/// (`EngineCore.followerSegment`; a piece that carries a fade runs on to a later point): the same
/// readings in an export, plus one where a device buffer ends between two points of the grid.
public struct MixModulation: Sendable {
    /// Snapshot construction validates the stored curves once. The callback only sees immutable
    /// arrays and the index compiled into each route; it never searches the project for a take.
    struct Recordings {
        let takes: [BodyTake]
        init(_ project: Project? = nil) {
            guard let project else { takes = []; return }
            // Phone Motion is the source family with explicit song capture and playback controls.
            takes = PhoneMotion.sources.compactMap { source in
                project.bodyTakes.first { $0.source == source && $0.enabled && $0.problem == nil }
            }
        }
    }

    private enum Source: Sendable {
        case live(Int), recorded(Int), lfo, weave, follower
    }

    private struct Route: Sendable {
        let source: Source
        let depth: Double
        let curve: ModulationRoute.Curve
        let polarity: ModulationRoute.Polarity
    }

    let usesRecordedTime: Bool
    let descriptor: ParameterDescriptor
    private let routes: [Route]
    private let takes: [BodyTake]
    let inputs: ModulationInputs?
    /// The song's Envelope Follower, which `envelope.1` reads.
    var follower: (any HostedProcessor)?
    let meter: MeterMap
    /// The Weave's first row, from the song's key, for `weave.1`.
    let weaveSeed: UInt64
    /// The player's hand on one internal synth's cutoff, for this session only: never a route
    /// in the song, never in an export. Read with one relaxed atomic load.
    private let handFilter: HandFilterBinding?

    /// Nil when no enabled route moves `target`, so the render thread keeps its fixed path.
    /// An offline render compiles only sources available in the song or its audio output.
    public init?(_ target: ParameterAddress, in project: Project, inputs: ModulationInputs?,
                 follower: (any HostedProcessor)? = nil, handFilter: HandFilterBinding? = nil) {
        self.init(target, in: project, inputs: inputs, follower: follower, recordings: Recordings(),
                  handFilter: handFilter)
    }

    init?(_ target: ParameterAddress, in project: Project, inputs: ModulationInputs?,
          follower: (any HostedProcessor)?, recordings: Recordings, handFilter: HandFilterBinding? = nil) {
        guard let descriptor = project.descriptor(for: target) else { return nil }
        let ordered = project.modRoutes
            .filter { $0.enabled && $0.target == target }
            .sorted { $0.id.uuidString.lowercased() < $1.id.uuidString.lowercased() }
        let compiled = ordered.compactMap { route -> Route? in
            let source: Source
            switch route.source {
            case .lfo1: source = .lfo
            case .weave1: source = .weave
            case .envelope1:
                guard follower != nil else { return nil }
                source = .follower
            default:
                guard let cell = ModulationInputs.index(route.source) else { return nil }
                if let take = recordings.takes.firstIndex(where: { $0.source == route.source }) {
                    source = .recorded(take)
                } else {
                    guard inputs != nil else { return nil }
                    source = .live(cell)
                }
            }
            return Route(source: source, depth: route.depth, curve: route.curve, polarity: route.polarity)
        }
        // The hand reaches only the cutoff of the internal synth it was bound to. A route the song
        // itself makes from phone motion onto that cutoff wins: the session's hand steps aside
        // rather than move the same knob a second time from the same sensor.
        let songMovesItByMotion = ordered.contains { PhoneMotion.sources.contains($0.source) }
        let hand = handFilter.flatMap { binding -> HandFilterBinding? in
            guard target == ParameterAddress(.track(binding.track), SynthParameter.cutoff.key),
                  project.track(binding.track)?.instrument.device == .synth,
                  !songMovesItByMotion else { return nil }
            return binding
        }
        guard !compiled.isEmpty || hand != nil else { return nil }
        self.handFilter = hand
        self.descriptor = descriptor
        usesRecordedTime = compiled.contains {
            if case .recorded = $0.source { return true }
            return false
        }
        routes = compiled
        takes = recordings.takes
        self.inputs = inputs
        self.follower = follower
        meter = project.meterMap
        weaveSeed = BarWeave.seed(keyMask: BarWeave.keyMask(project.context))
    }

    /// Whether a route reads the song position, so the value moves while the song plays.
    public var followsSongClock: Bool {
        routes.contains { route in
            switch route.source {
            case .lfo, .weave, .recorded: true
            case .live, .follower: false
            }
        }
    }

    /// `base` moved by the routes at song position `position` (ticks; nil while the song stands,
    /// when a route on the song clock adds nothing). Render-safe.
    public func value(_ base: Double, at position: Double? = nil) -> Double {
        var sum = 0.0
        var moved = false
        // The hand's neutral (0.5) leaves the base; a full tilt moves it 0.12 of the knob's travel.
        if let hand = handFilter?.value {
            sum = (2 * hand - 1) * 0.12
            moved = sum != 0
        }
        // A destination can bind the same one of the four phone channels many times.
        // All its recorded routes share one song position for this evaluation.
        var recordedValues = SIMD4<Double>(repeating: .nan)
        var readChannels: UInt8 = 0
        for route in routes {
            let measured: Double?
            switch route.source {
            case .lfo: measured = position.flatMap { Modulation.songLFO(at: $0, meter: meter) }
            case .weave: measured = position.flatMap { Modulation.songWeave(at: $0, meter: meter, seed: weaveSeed) }
            case .follower: measured = follower?.modulationLevel
            case .live(let cell): measured = inputs?.value(at: cell)
            case .recorded(let index):
                guard let position else { continue }
                let bit = UInt8(1) << index
                if readChannels & bit == 0 {
                    recordedValues[index] = takes[index].value(atPosition: position) ?? .nan
                    readChannels |= bit
                }
                measured = recordedValues[index]
            }
            guard let reading = measured, reading.isFinite else { continue }
            sum += Modulation.contribution(of: reading, depth: route.depth, curve: route.curve, polarity: route.polarity)
            moved = true
        }
        guard moved else { return base }
        let position = Swift.min(1, Swift.max(0, descriptor.normalized(base) + sum))
        return descriptor.value(forNormalized: position)
    }
}
