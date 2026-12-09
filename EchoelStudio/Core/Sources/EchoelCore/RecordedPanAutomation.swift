import Foundation

/// Print an explicitly recorded phone gesture to the ordinary, editable track pan lane. The
/// existing lane readers then play it live and export it without consulting any sensor. No new
/// song keys or render-thread machinery are needed. Apply disables the printed route in the
/// same undo step so an offline bounce cannot add the movement a second time.
public struct RecordedPanAutomation {
    public let lane: AutomationLane
    public let edit: CreativeSongTool.Preview

    public enum Failure: String, LocalizedError {
        case track = "Choose an audio or instrument track with stereo pan."
        case spatial = "This track has a 3D object path. Use its spatial automation."
        case lane = "This track already has pan automation. Its lane is protected."
        case route = "Use one enabled linear Phone Motion route on this track’s pan."
        case take = "Record and include a phone motion take for this pan route first."
        case length = "A recorded stretch is too short to restore pan across its gap."
        case capacity = "The gesture exceeds the pan lane’s 10,000-point limit."
        case constant = "The captured motion never moves this track’s pan."

        public var errorDescription: String? { rawValue }
    }

    @MainActor public static func preview(in store: ProjectStore, track id: TrackID) throws -> Self {
        let song = store.project
        let target = ParameterAddress.pan(id)
        guard let track = song.track(id), track.kind == .instrument || track.kind == .audio,
              let descriptor = song.descriptor(for: target) else { throw Failure.track }
        guard track.spatialObject == nil else { throw Failure.spatial }
        guard song.automation(for: target) == nil else { throw Failure.lane }
        let routes = song.modRoutes.filter { $0.enabled && $0.target == target }
        guard routes.count == 1, var route = routes.first, route.curve == .linear,
              PhoneMotion.sources.contains(route.source),
              !song.storedRoutes.kept.contains(where: { $0.target == target }) else { throw Failure.route }
        guard let take = song.bodyTake(of: route.source), take.enabled, take.problem == nil else { throw Failure.take }

        let points = try breakpoints(take, route: route, base: track.mixer.pan, descriptor: descriptor)
        guard points.contains(where: { abs($0.value - track.mixer.pan) > 1e-12 }) else { throw Failure.constant }
        let lane = AutomationLane(target: target, points: points)
        route.enabled = false
        let commands: [Command] = [.setAutomation(target, points: points), .setModRoute(route)]
        let low = points.lazy.map(\.value).min() ?? track.mixer.pan
        let high = points.lazy.map(\.value).max() ?? track.mixer.pan
        let detail = "\(track.name) · \(points.count) pan points, from \(Spoken.pan(low)) to \(Spoken.pan(high)). The pan route turns off and the original take stays in the song. Playback, exports and any enabled ADM-OSC output follow this editable lane. Gaps hold the track’s pan, with one-tick transitions inside the recorded stretches."
        return try Self(lane: lane, edit: CreativeSongTool.Preview(commands, title: "Print Recorded Pan",
                                                                    detail: detail, store: store))
    }

    /// With one linear route and a fixed track pan, each input segment stays linear until the pan
    /// reaches a rail. The neighbouring integer ticks around a crossing retain its clipped shape
    /// on the song grid. Boundary transitions lie *inside* each run: even fractional ticks in a
    /// gap hold the stored pan. Tick zero can start directly at its measured value.
    private static func breakpoints(_ take: BodyTake, route: ModulationRoute, base: Double,
                                    descriptor: ParameterDescriptor) throws -> [AutomationPoint] {
        let origin = descriptor.normalized(base)
        func position(_ reading: Double) -> Double {
            origin + Modulation.contribution(of: reading, depth: route.depth, curve: route.curve, polarity: route.polarity)
        }
        var points: [AutomationPoint] = []
        for run in take.runs {
            guard let first = run.points.first, let last = run.points.last else { throw Failure.take }
            guard points.count + run.points.count <= AutomationLane.maximumPoints else { throw Failure.capacity }
            if last.tick - first.tick == 1,
               run.points.contains(where: { abs(descriptor.value(forNormalized: position($0.value)) - base) > 1e-12 }) {
                throw Failure.length
            }
            var ticks = Set(run.points.map(\.tick))
            if first.tick > 0 { ticks.insert(first.tick + 1) }
            ticks.insert(last.tick - 1)
            for (a, b) in zip(run.points, run.points.dropFirst()) {
                let start = position(a.value), end = position(b.value)
                for rail in [0.0, 1.0] where rail > min(start, end) && rail < max(start, end) {
                    let crossing = Double(a.tick) + (rail - start) / (end - start) * Double(b.tick - a.tick)
                    ticks.insert(Tick(crossing.rounded(.down)))
                    ticks.insert(Tick(crossing.rounded(.up)))
                }
            }
            guard points.count + ticks.count <= AutomationLane.maximumPoints else { throw Failure.capacity }
            for tick in ticks.sorted() {
                let pan: Double
                if (tick == first.tick && tick > 0) || tick == last.tick {
                    pan = base
                } else {
                    guard let value = BodyTake.value(in: run.points, atPosition: Double(tick)) else { throw Failure.take }
                    pan = descriptor.value(forNormalized: position(value))
                }
                points.append(.init(tick: tick, value: pan))
            }
        }
        return points
    }
}
