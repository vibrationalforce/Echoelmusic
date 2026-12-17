import Foundation

/// One explicitly requested print of a live route, not a sensor take. Only the resulting
/// stereo pan values are retained. The existing automation reader can play the result offline.
public struct BioPanCapture: Sendable {
    private let route: ModulationRoute
    private let descriptor: ParameterDescriptor
    private let base: Double
    private let outputGeneration: UInt64
    private var points: [AutomationPoint] = []
    private var moved = false

    public init?(track id: TrackID, in song: Project, outputGeneration: UInt64 = 0) {
        let target = ParameterAddress.pan(id)
        guard let track = song.track(id), track.kind == .audio || track.kind == .instrument,
              track.spatialObject == nil, song.automation(for: target) == nil,
              let descriptor = song.descriptor(for: target) else { return nil }
        let routes = song.modRoutes.filter { $0.enabled && $0.target == target }
        guard routes.count == 1, let route = routes.first,
              [.heartRate, .hrv, .coherence, .breath].contains(route.source),
              route.depth != 0, !song.storedRoutes.kept.contains(where: { $0.target == target }) else { return nil }
        self.route = route
        self.descriptor = descriptor
        base = track.mixer.pan
        self.outputGeneration = outputGeneration
    }

    public var source: ModulationSource { route.source }

    public func matches(track: TrackID, in project: Project) -> Bool {
        guard let current = Self(track: track, in: project) else { return false }
        return current.route == route && current.base == base
    }

    /// A take cannot join samples timed against different audio outputs or graph generations.
    public func acceptsOutput(_ generation: UInt64) -> Bool { generation == outputGeneration }

    /// The caller ends the take on transport discontinuities or loss of the measured source.
    /// No allocations or locks are added to the audio callback.
    public mutating func sample(_ reading: Double, at tick: Tick, outputGeneration: UInt64 = 0) -> Bool {
        guard acceptsOutput(outputGeneration), reading.isFinite, (0...1).contains(reading),
              tick > 0, tick < MusicalTime.maximumTick,
              points.count < AutomationLane.maximumPoints - 2 else { return false }
        if let last = points.last {
            guard tick >= last.tick else { return false }
            if tick == last.tick { return true }
        }
        let offset = Modulation.contribution(of: reading, depth: route.depth, curve: route.curve, polarity: route.polarity)
        let pan = descriptor.value(forNormalized: Swift.min(1, Swift.max(0, descriptor.normalized(base) + offset)))
        points.append(.init(tick: tick, value: pan))
        moved = moved || abs(pan - base) > 1e-12
        return true
    }

    public func commands() -> [Command] {
        guard moved, points.count >= 2, let first = points.first, let last = points.last else { return [] }
        var muted = route
        muted.enabled = false
        // Restore the original pan outside the capture instead of extending its endpoints over the song.
        let lane = [AutomationPoint(tick: first.tick - 1, value: base)] + points
            + [AutomationPoint(tick: last.tick + 1, value: base)]
        return [.setAutomation(route.target, points: lane), .setModRoute(muted)]
    }
}
