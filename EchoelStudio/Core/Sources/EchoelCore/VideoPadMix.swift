import Foundation

/// Crossfade the first pair on X, the next pair on Y, and two banks on Z.
/// A partial bank uses only the axes it needs. Linear weights sum to unity even
/// for identical, fully correlated samples. The mix never boosts a layer.
public struct VideoPadBlend: Equatable, Sendable {
    public let x, y, z: Double
    public static let limit = 8

    public init(x: Double = 0.5, y: Double = 0.5, z: Double = 0.5) {
        self.x = Self.unit(x)
        self.y = Self.unit(y)
        self.z = Self.unit(z)
    }

    private static func unit(_ x: Double) -> Double { x.isFinite ? min(1, max(0, x)) : 0.5 }

    public static func corner(_ i: Int) -> Self {
        Self(x: Double(i & 1), y: Double((i >> 1) & 1), z: Double((i >> 2) & 1))
    }

    /// Scalar path for the mixer. No collections or transcendentals.
    public func weight(_ index: Int, count: Int) -> Double {
        guard count > 0, count <= Self.limit, index >= 0, index < count else { return 0 }
        let bank = index < 4 ? min(4, count) : count - 4
        let pair = index & 2 == 0 ? min(2, bank) : bank - 2
        let a = pair < 2 ? 1 : (index & 1 == 0 ? 1 - x : x)
        let b = bank < 3 ? 1 : (index & 2 == 0 ? 1 - y : y)
        let c = count < 5 ? 1 : (index < 4 ? 1 - z : z)
        return a * b * c
    }

    public func weights(count: Int) -> [Double] {
        guard (1...Self.limit).contains(count) else { return [] }
        return (0..<count).map { weight($0, count: count) }
    }
}

/// Shared by the selection UI, the mix snapshot and the offline edit. A percussion
/// lane occupies its own XYZ corner without becoming a movie or changing film indices.
public struct VideoPadMixSource: Equatable, Sendable {
    public let track: TrackID
    public let audio: MediaID
    public let movie: MediaID?

    public init?(_ track: Track, in project: Project) {
        guard let sample = track.instrument.sample else { return nil }
        let picture = VideoPadPlan.source(for: track, in: project)
        guard picture != nil || WorldKit.isExpressive(track: track, in: project) else { return nil }
        self.track = track.id
        audio = sample
        movie = picture?.id
    }

    public static func selection(_ ids: [TrackID], in project: Project) -> [Self]? {
        guard (2...VideoPadBlend.limit).contains(ids.count), Set(ids).count == ids.count else { return nil }
        let layers = ids.compactMap { id in project.track(id).flatMap { Self($0, in: project) } }
        guard layers.count == ids.count, layers.contains(where: { $0.movie != nil }) else { return nil }
        return layers
    }
}

/// Where a layer pass stands. The live blend around it can end at any moment: another app, a call,
/// headphones in or out. What was performed until then waits for the performer all the same, until
/// Keep, Discard, another song or leaving the sampler's page.
public struct VideoPadMixPass: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case none, recording, waiting }
    public private(set) var phase = Phase.none

    public init() {}

    public var isRecording: Bool { phase == .recording }
    public var isWaiting: Bool { phase == .waiting }

    public mutating func record() {
        if phase == .none { phase = .recording }
    }

    /// The song stopped, looped, or the blend ended: a pass being recorded waits for the
    /// performer when it holds enough to keep. False when it was too short.
    @discardableResult
    public mutating func end(canKeep: Bool) -> Bool {
        guard phase == .recording else { return true }
        phase = canKeep ? .waiting : .none
        return canKeep
    }

    /// Kept, discarded, or its song is gone. Whether something performed goes with it.
    @discardableResult
    public mutating func clear() -> Bool {
        defer { phase = .none }
        return phase != .none
    }
}

/// A take is transient until the performer keeps it. Only manual controls and
/// played MIDI are captured. No camera, health or motion reading is an input.
public struct VideoPadMixTake: Sendable {
    public enum Failure: String, LocalizedError {
        case selection = "Choose two to eight video or percussion samplers, including at least one video."
        case protected = "A selected track has volume automation or a level mapping. Its mix is protected."
        case changed = "The sampler or its mix changed. Record a new layer pass."
        case duration = "Play forward while moving the layer controls."
        case dense = "This pass needs too many volume points. Record a shorter section."
        case silent = "No arranged pad is visible in this pass. Keep just the volume lanes or record pad notes first."
        public var errorDescription: String? { rawValue }
    }

    private struct Point: Sendable {
        let tick: Tick
        let pose: VideoPadBlend
    }
    private let sources: [Track]
    private let layers: [VideoPadMixSource]
    private var points: [Point] = []
    public var canKeep: Bool { points.count >= 2 }

    public init(tracks: [TrackID], in project: Project) throws {
        guard let resolved = VideoPadMixSource.selection(tracks, in: project) else { throw Failure.selection }
        layers = resolved
        sources = try tracks.map { id in
            guard let track = project.track(id) else { throw Failure.selection }
            guard project.automation(for: .volume(id)) == nil,
                  !project.modRoutes.contains(where: { $0.enabled && $0.target == .volume(id) })
            else { throw Failure.protected }
            return track
        }
    }

    /// A loop or seek ends the pass. Do not silently overwrite an earlier lap.
    public mutating func add(_ pose: VideoPadBlend, at tick: Tick) -> Bool {
        guard tick >= 0, tick < MusicalTime.maximumTick, tick >= (points.last?.tick ?? 0) else { return false }
        let point = Point(tick: tick, pose: pose)
        if tick == points.last?.tick { points[points.count - 1] = point; return true }
        if points.count >= 2, points.last?.pose == pose, points[points.count - 2].pose == pose {
            points[points.count - 1] = point
            return true
        }
        guard points.count < 4096 else { return false }
        points.append(point)
        return true
    }

    public func commands(in project: Project, film: Bool, resumeHeldPads: Bool = false) throws -> [Command] {
        guard canKeep, let first = points.first, let last = points.last else { throw Failure.duration }
        let now = try Self(tracks: sources.map(\.id), in: project)
        guard layers == now.layers else { throw Failure.changed }
        for (old, current) in zip(sources, now.sources) {
            guard old.instrument.sample == current.instrument.sample, old.instrument.slices == current.instrument.slices,
                  old.mixer.volumeDB == current.mixer.volumeDB else { throw Failure.changed }
        }
        var result: [Command] = []
        for (i, track) in sources.enumerated() {
            let base = track.mixer.volumeDB
            let floor = MixerStrip.volumeRange.lowerBound
            var lane: [AutomationPoint] = []
            if first.tick > 0 { lane.append(.init(tick: max(0, first.tick - 12), value: base)) }
            // The mix interpolates linear amplitudes. The song interpolates dB.
            // Subdivide where their difference would exceed 0.2% of full gain,
            // including corner-to-corner moves through an otherwise silent layer.
            func amplitude(_ p: Point) -> Double { p.pose.weight(i, count: sources.count) }
            func add(_ p: Point) throws {
                guard lane.count < AutomationLane.maximumPoints - 1 else { throw Failure.dense }
                let w = amplitude(p)
                let db = w > 0 ? max(floor, base + 20 * log10(w)) : floor
                lane.append(.init(tick: p.tick, value: db))
            }
            func interpolate(_ a: Point, _ b: Point) throws {
                let delta = b.tick - a.tick
                if delta > 1, a.pose != b.pose {
                    let mid = a.tick + delta / 2
                    let t = Double(mid - a.tick) / Double(delta)
                    let p = Point(tick: mid, pose: VideoPadBlend(
                        x: a.pose.x + (b.pose.x - a.pose.x) * t,
                        y: a.pose.y + (b.pose.y - a.pose.y) * t,
                        z: a.pose.z + (b.pose.z - a.pose.z) * t))
                    let approx = pow(amplitude(a), 1 - t) * pow(amplitude(b), t)
                    if abs(approx - amplitude(p)) > 0.002 {
                        try interpolate(a, p)
                        try interpolate(p, b)
                        return
                    }
                }
                try add(b)
            }
            try add(first)
            for (a, b) in zip(points, points.dropFirst()) { try interpolate(a, b) }
            lane.append(.init(tick: min(MusicalTime.maximumTick, last.tick + 12), value: base))
            result.append(.setAutomation(.volume(track.id), points: lane))
        }
        if film {
            result += try edit(in: project, window: first.tick..<last.tick, resume: resumeHeldPads)
        }
        return result
    }

    /// Editable hard cuts follow the strongest sounding picture at frame resolution.
    /// Keep a full-resolution source reference, never a preview or a flattened proxy.
    private func edit(in project: Project, window: Range<Tick>, resume: Bool) throws -> [Command] {
        guard project.canAddTrack(.video) else { throw VideoPadPerformance.Failure.noTrack }
        let map = project.tempoMap
        let start = map.seconds(at: window.lowerBound), end = map.seconds(at: window.upperBound)
        guard end > start, end - start <= 600 else { throw VideoPadPerformance.Failure.tooManyEvents }
        var plans: [(Int, VideoPadPerformance, MediaFile)] = []
        var boundaries: Set<Tick> = [window.lowerBound, window.upperBound]
        for (index, track) in sources.enumerated() where layers[index].movie != nil {
            try Task.checkCancellation()
            do {
                let plan = try VideoPadPerformance(track: track.id, in: project, range: window, resumeHeldPads: resume)
                guard let media = project.mediaFile(plan.media) else { throw Failure.changed }
                plans.append((index, plan, media))
                for cut in plan.cuts {
                    boundaries.insert(cut.start)
                    let stop = map.tick(atSeconds: cut.seconds + Double(cut.length) / media.sampleRate)
                    if window.contains(stop) { boundaries.insert(stop) }
                }
            } catch VideoPadPerformance.Failure.muted { continue }
              catch VideoPadPerformance.Failure.noNotes { continue }
        }
        guard !plans.isEmpty else { throw Failure.silent }
        for f in 1...max(1, Int(ceil((end - start) * 30))) {
            let tick = map.tick(atSeconds: start + Double(f) / 30)
            if window.contains(tick) { boundaries.insert(tick) }
        }
        // Sample controls in tick time. Include each control point so short changes
        // and handoffs between picture frames retain the musician's timing.
        boundaries.formUnion(points.map(\.tick))
        // In a complete pair, row or bank the leader changes exactly as its
        // control crosses centre. Keep that tick even between two video frames.
        for (a, b) in zip(points, points.dropFirst()) {
            for (lo, hi) in [(a.pose.x,b.pose.x), (a.pose.y,b.pose.y), (a.pose.z,b.pose.z)] {
                guard min(lo, hi) < 0.5, max(lo, hi) > 0.5 else { continue }
                let fraction = (0.5 - lo) / (hi - lo)
                boundaries.insert(a.tick + Tick((fraction * Double(b.tick - a.tick)).rounded()))
            }
        }
        let ticks = boundaries.sorted()
        struct Shot {
            let index: Int, start: Tick, offset: Int, cut: Tick, media: MediaFile
            var length: Int
        }
        var shots: [Shot] = []
        var current = 0
        var next = Array(repeating: 0, count: sources.count)
        for (tick, stop) in zip(ticks, ticks.dropFirst()) {
            try Task.checkCancellation()
            while current + 1 < points.count - 1 && points[current + 1].tick <= tick { current += 1 }
            let a = points[current], b = points[current + 1]
            let t = (Double(tick - a.tick) + 0.5 * Double(stop - tick)) / Double(b.tick - a.tick)
            let pose = VideoPadBlend(x: a.pose.x + (b.pose.x - a.pose.x) * t,
                                     y: a.pose.y + (b.pose.y - a.pose.y) * t,
                                     z: a.pose.z + (b.pose.z - a.pose.z) * t)
            let seconds = map.seconds(at: tick), until = map.seconds(at: stop)
            var winner: Shot?
            // The percussion corner controls sound only. Keep the first playing,
            // unmuted picture when no sounding movie has a positive weight.
            let percussion = layers.indices.contains { layers[$0].movie == nil && pose.weight($0, count: layers.count) > 0 }
            var best = percussion ? -1.0 : 0.0
            for (index, plan, media) in plans {
                while next[index] + 1 < plan.cuts.count, plan.cuts[next[index] + 1].start <= tick { next[index] += 1 }
                let cut = plan.cuts[next[index]]
                guard tick >= cut.start, sources[index].mixer.volumeDB > MixerStrip.volumeRange.lowerBound else { continue }
                let from = Int(((seconds - cut.seconds) * media.sampleRate).rounded())
                let to = min(cut.length, Int(((until - cut.seconds) * media.sampleRate).rounded()))
                let w = pose.weight(index, count: sources.count)
                guard w > best, from >= 0, from < to else { continue }
                best = w
                winner = Shot(index: index, start: tick, offset: cut.offset + from, cut: cut.start, media: media, length: to - from)
            }
            guard let shot = winner else { continue }
            if let last = shots.last, last.index == shot.index, last.cut == shot.cut, last.offset + last.length == shot.offset {
                shots[shots.count - 1].length += shot.length
            } else {
                guard shots.count < 960 else { throw VideoPadPerformance.Failure.tooManyCuts }
                shots.append(shot)
            }
        }
        guard !shots.isEmpty else { throw Failure.silent }
        let film = TrackID()
        let title = Names.unique("Layer Film", taken: project.tracks.map(\.name))
        var result: [Command] = [.addTrack(id: film, name: title, kind: .video, index: project.tracks.firstIndex { $0.kind == .video })]
        for shot in shots {
            let id = RegionID()
            result.append(.placeVideo(track: film, id: id, media: shot.media.id, start: shot.start))
            result.append(.trimRegion(track: film, id, offset: shot.offset, length: shot.length))
        }
        return result
    }
}
