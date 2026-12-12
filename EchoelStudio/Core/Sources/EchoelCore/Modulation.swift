import Foundation

/// Where a modulation's value comes from. The names are the G-A contract's proposed sources
/// (`.claude/skills/g-a-body-modulation/references/CONTRACT.md`); more LFOs, macros and MIDI
/// controllers get their own names before anything is written to a song. A new source goes at the
/// END: the engine finds a source's live value by its place in `allCases`, and a song stores the
/// name (`StoredNamesTests`).
public enum ModulationSource: String, Codable, Sendable, CaseIterable {
    case heartRate = "body.heartRate"
    case hrv = "body.hrv"
    case coherence = "body.coherence"
    case breath = "body.breath"
    case lfo1 = "lfo.1"
    case macro1 = "macro.1"
    case midiCC1 = "midi.cc.1"
    /// The iPhone itself (Recovery 9, `PhoneMotion`): sideways tilt, forward tilt, turning, and
    /// how much it is moved. Added inside format 4, 2026-11-04.
    case motionTiltX = "body.motion.tiltX"
    case motionTiltY = "body.motion.tiltY"
    case motionRotation = "body.motion.rotation"
    case motionEnergy = "body.motion.energy"
    /// The song's Weave (`BarWeave`): in each bar, the share of the lit cells in that bar's row of
    /// the Weave (its generation is the bar's number), glided into over the bar's first eighth.
    /// Read from the song position and the key, like `lfo.1`, so an export moves exactly as
    /// playback does — whatever the Field look shows. Added inside format 4, 2026-11-06.
    case weave1 = "weave.1"
    /// The level of the song's Envelope Follower (a standard effect on an insert), 0 … 1: the first
    /// one, tracks in their order, then the master. Read from the sound itself at least every 64
    /// frames on the song's grid, at the same points in an export as in playback. Added inside
    /// format 4, 2026-12-03.
    case envelope1 = "envelope.1"
}

/// One route: a source moves one parameter by `depth` (−1 … 1) through a curve. Wave W2. Stored
/// with exactly these keys (`id`, `source`, `target`, `depth`, `curve`, `polarity`, `enabled`), all
/// required, the target in its text form; an unknown source, curve or polarity refuses the file
/// rather than being guessed (G-A contract).
public struct ModulationRoute: Codable, Equatable, Sendable, Identifiable {
    public enum Curve: String, Codable, Sendable { case linear, square }
    /// Unipolar reads the source 0 … 1 as is; bipolar centres it, −1 … 1.
    public enum Polarity: String, Codable, Sendable { case unipolar, bipolar }

    public let id: UUID
    public var source: ModulationSource
    public var target: ParameterAddress
    public var depth: Double
    public var curve: Curve
    public var polarity: Polarity
    public var enabled: Bool

    public init(id: UUID = UUID(), source: ModulationSource, target: ParameterAddress, depth: Double,
                curve: Curve = .linear, polarity: Polarity = .unipolar, enabled: Bool = true) {
        self.id = id
        self.source = source
        self.target = target
        self.depth = depth
        self.curve = curve
        self.polarity = polarity
        self.enabled = enabled
    }
}

/// An existing mapping as shown when a menu or number pad opened.
public struct ModulationRouteSelection: Sendable {
    public let route: ModulationRoute
    public let generation: Int
    public static let depthFormat = NumberEntryFormat(scale: 100, decimals: 1, unit: "%")

    public init(_ route: ModulationRoute, generation: Int) {
        self.route = route
        self.generation = generation
    }

    @MainActor public func edit(in store: ProjectStore, _ change: (inout ModulationRoute) -> Void) throws {
        try requireCurrent(in: store)
        var changed = route
        change(&changed)
        try store.perform([.setModRoute(changed)], title: "Modulation")
    }

    @MainActor public func remove(from store: ProjectStore) throws {
        try requireCurrent(in: store)
        try store.perform([.removeModRoute(route.id)], title: "Remove Modulation")
    }

    @MainActor private func requireCurrent(in store: ProjectStore) throws {
        guard store.documentGeneration == generation, Modulation.isCurrent(route, in: store.project.modRoutes) else {
            throw CommandError.invalidValue(parameter: "route", reason: "the mapping changed. Select it again")
        }
    }
}

/// The rules every route follows, as the G-A contract and its vectors (`ModulationTests`) fix them:
/// - the base is the automated value where there is one, else the stored one, both 0 … 1;
/// - a missing, out-of-range or disabled source adds exactly nothing — never a centred stand-in,
///   so a missing bipolar source is not −depth;
/// - routes add in the order of their ids, and the sum is clamped to 0 … 1 ONCE, after the last
///   route, never after each one.
/// Validation runs off the render thread, when routes are compiled; `value` is plain arithmetic.
public enum Modulation {
    /// Only perform a menu action on the exact mapping the musician saw.
    public static func isCurrent(_ shown: ModulationRoute, in routes: [ModulationRoute]) -> Bool {
        routes.first(where: { $0.id == shown.id }) == shown
    }

    /// The most routes a song may hold, disabled ones included — a capacity, not a speed proof.
    public static let routeLimit = 64

    public enum Failure: Error, Equatable {
        case routeLimit, duplicateID, target, depth, base
    }

    /// The routes in the order they add, after checking them all: at most `routeLimit`, ids
    /// unique, each target among `targets` (the registry's addresses), each depth finite and
    /// within −1 … 1. One bad route refuses the whole list.
    public static func validate(_ routes: [ModulationRoute], targets: Set<ParameterAddress>) throws -> [ModulationRoute] {
        guard routes.count <= routeLimit else { throw Failure.routeLimit }
        var seen = Set<UUID>()
        for route in routes {
            guard seen.insert(route.id).inserted else { throw Failure.duplicateID }
            guard targets.contains(route.target) else { throw Failure.target }
            guard route.depth.isFinite, (-1...1).contains(route.depth) else { throw Failure.depth }
        }
        return routes.sorted { $0.id.uuidString.lowercased() < $1.id.uuidString.lowercased() }
    }

    /// The normalized value of `target` once `routes` move it. `sources` holds only sources that
    /// are measured now; a source missing from it adds nothing.
    public static func value(of target: ParameterAddress, base: Double, automation: Double? = nil,
                             routes: [ModulationRoute], sources: [ModulationSource: Double],
                             targets: Set<ParameterAddress>) throws -> Double {
        guard targets.contains(target) else { throw Failure.target }
        guard base.isFinite, (0...1).contains(base) else { throw Failure.base }
        if let automation { guard automation.isFinite, (0...1).contains(automation) else { throw Failure.base } }
        var sum = automation ?? base
        for route in try validate(routes, targets: targets) where route.enabled && route.target == target {
            sum += contribution(of: sources[route.source], depth: route.depth, curve: route.curve, polarity: route.polarity)
        }
        return Swift.min(1, Swift.max(0, sum))
    }

    /// What one route adds for one reading: nothing for a missing, non-finite or out-of-range
    /// reading, else `depth × curve(position)`. Plain arithmetic, render-safe; the engine calls it
    /// with the same rules as `value`, so the two can never disagree.
    @inline(__always)
    public static func contribution(of reading: Double?, depth: Double, curve: ModulationRoute.Curve,
                                    polarity: ModulationRoute.Polarity) -> Double {
        guard let reading, reading.isFinite, reading >= 0, reading <= 1 else { return 0 }
        let position = polarity == .unipolar ? reading : 2 * reading - 1
        let curved = curve == .linear ? position : position * Swift.abs(position)
        return depth * curved
    }

    /// The reading of `lfo.1` at song position `tick`: a sine over each bar of the song's meter —
    /// 0.5 on the bar line, 1 a quarter of the way in, 0 at three quarters — so a change of time
    /// signature changes its period with the bar. It comes from the song position, never a wall
    /// clock, so an export moves exactly as playback does. Nil for a position that is not finite
    /// or beyond any song. Arithmetic only, render-safe.
    public static func songLFO(at tick: Double, meter: MeterMap) -> Double? {
        guard tick.isFinite, Swift.abs(tick) < 4.0e18 else { return nil }
        let whole = Tick(tick.rounded(.down))
        let length = meter.ticksPerBar(at: whole)
        guard length > 0 else { return nil }
        let phase = (tick - Double(meter.barStart(at: whole))) / Double(length)
        return 0.5 + 0.5 * sin(2 * Double.pi * phase)
    }

    /// The reading of `weave.1` at song position `tick`: the share of the lit cells, 0 … 1, in the
    /// Weave's row for the bar the position is in, the weave started from `seed` (`BarWeave.seed`
    /// of the song's key). From the previous bar's share it glides into it over the bar's first
    /// eighth — at least a sixteenth note, the whole of a shorter bar — along a smoothstep, so a
    /// fader moved by it never jumps; then it holds to the bar's end. The first bar starts at its
    /// own share. Nil for a position that is not finite or beyond any song. Arithmetic only,
    /// render-safe.
    public static func songWeave(at tick: Double, meter: MeterMap, seed: UInt64) -> Double? {
        guard tick.isFinite, Swift.abs(tick) < 4.0e18 else { return nil }
        let whole = Tick(tick.rounded(.down))
        let bar = meter.bar(at: whole)
        let share = weaveShare(bar, seed: seed)
        let length = Double(meter.ticksPerBar(at: whole))
        guard bar > 0, length > 0 else { return share }
        let glide = Swift.max(length * weaveGlideShare, Swift.min(length, Double(MusicalTime.ticksPerQuarter) / 4))
        let into = Swift.max(0, (tick - Double(meter.barStart(at: whole))) / glide)
        guard into < 1 else { return share }
        let previous = weaveShare(bar - 1, seed: seed)
        return previous + (share - previous) * into * into * (3 - 2 * into)
    }

    /// The share of a bar the Bar Weave glides over into its value.
    public static let weaveGlideShare = 0.125

    /// The share of the lit cells in the Weave's row for `bar`.
    static func weaveShare(_ bar: Int64, seed: UInt64) -> Double {
        Double(BarWeave.row(bar, seed: seed).nonzeroBitCount) / Double(BarWeave.width)
    }
}

extension Modulation {
    /// Resolve against the live song at the time of the tap. Opening a menu is not an edit.
    /// A muted route still owns its pair. Existing intentional stacks remain individually editable.
    public enum Pair: Equatable, Sendable {
        case existing([ModulationRoute])
        case available
        case full
        case preserved
    }

    public static func pair(_ source: ModulationSource, to target: ParameterAddress,
                            in routes: [ModulationRoute]) -> Pair {
        let found = routes.filter { $0.source == source && $0.target == target }
        if !found.isEmpty { return .existing(found) }
        return routes.count < routeLimit ? .available : .full
    }

    /// Include routes preserved from newer songs. They occupy slots even if this build
    /// cannot play their curve, and adding a second copy would change the newer song.
    public static func pair(_ source: ModulationSource, to target: ParameterAddress, in project: Project) -> Pair {
        let result = pair(source, to: target, in: project.modRoutes)
        guard result == .available else { return result }
        if project.storedRoutes.kept.contains(where: { part in
            guard part.target == target, case .object(let fields) = part.raw else { return false }
            return fields["source"] == .string(source.rawValue)
        }) { return .preserved }
        return project.storedRoutes.count < routeLimit ? .available : .full
    }

    /// The destinations compiled by the mixer and the currently playing instrument.
    /// A descriptor can also exist for an inactive patch or a send with no bus tap.
    public static func targets(for owner: ParameterAddress.Owner, in project: Project) -> [ParameterAddress] {
        switch owner {
        case .master: return [.masterVolume, .masterPan]
        case .project: return []
        case .track(let id):
            guard let track = project.track(id), track.kind != .video else { return [] }
            var targets: [ParameterAddress] = [.volume(id), .pan(id)]
            targets += track.sends.map { .send(id, to: $0.target) }
            if track.kind == .instrument {
                targets += track.instrument.device.parameters.map { ParameterAddress(owner, $0.key) }
            }
            return targets
        }
    }

    /// Both mapping menus recheck the song at activation, including after Undo or Open.
    @MainActor public static func newRoute(_ source: ModulationSource, to target: ParameterAddress,
                                           in store: ProjectStore, generation: Int) -> ModulationRoute? {
        let project = store.project
        guard store.documentGeneration == generation,
              targets(for: target.owner, in: project).contains(target),
              project.descriptor(for: target) != nil,
              pair(source, to: target, in: project) == .available else { return nil }
        return ModulationRoute(source: source, target: target, depth: 0.25)
    }
}
