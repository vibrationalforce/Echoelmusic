import Foundation

/// Factory mappings use only destinations already consumed by Studio's modulation engine.
/// They never start a sensor, change a base value, enable a connection, or write new song keys.
public enum MappingPreset: String, CaseIterable, Sendable {
    case tiltPan = "Tilt Pan"
    case motionXY = "Tilt XY: Pan and Filter"
    case tiltFilter = "Tilt Filter"
    case turnPan = "Turn Pan"
    case movementFilter = "Movement Filter"
    case breathFilter = "Breath Filter"
    case heartFilter = "Heart Rate Filter"
    case hrvFilter = "HRV Filter"
    case coherencePan = "Coherence Pan"
    case lfoPan = "Bar LFO Pan"
    case weaveFilter = "Bar Weave Filter"
    case envelopeFilter = "Envelope Filter"

    public struct RouteSpec: Equatable, Sendable {
        public let source: ModulationSource
        public let target: ParameterAddress
        public let depth: Double
        public let polarity: ModulationRoute.Polarity
        public let curve: ModulationRoute.Curve
    }

    public enum Failure: Error, Equatable, Sendable {
        case missingTrack, unsupportedTarget, existingPair, capacity
    }

    /// The song clock is always available. A loaded, active Envelope Follower can measure silence.
    public static func availableSources(measuring: Set<ModulationSource>, followerLevel: Double?) -> Set<ModulationSource> {
        var sources = measuring.union([.lfo1, .weave1])
        if followerLevel != nil { sources.insert(.envelope1) }
        return sources
    }

    /// The stable order of factory cases is the ranking. Inputs are explicitly measured or
    /// song-generated. The same project and source set always yield the same recommendation.
    public static func suggested(in project: Project, track: TrackID,
                                 available: Set<ModulationSource>) -> MappingPreset? {
        allCases.first { preset in
            guard let specs = try? preset.plan(in: project, track: track) else { return false }
            return specs.allSatisfy { available.contains($0.source) }
        }
    }

    /// No UUID allocation until a preview is created. Existing enabled, disabled and kept
    /// newer-build routes own their pairs. A factory preset never overwrites them.
    public func plan(in project: Project, track id: TrackID) throws -> [RouteSpec] {
        guard let track = project.track(id), track.kind != .video else { throw Failure.missingTrack }
        let pan = ParameterAddress.pan(id)
        let filter = ParameterAddress(.track(id), SynthParameter.cutoff.key)
        func route(_ source: ModulationSource, _ target: ParameterAddress, _ depth: Double,
                   _ polarity: ModulationRoute.Polarity = .bipolar,
                   _ curve: ModulationRoute.Curve = .linear) -> RouteSpec {
            RouteSpec(source: source, target: target, depth: depth, polarity: polarity, curve: curve)
        }
        let specs: [RouteSpec]
        switch self {
        case .tiltPan: specs = [route(.motionTiltX, pan, 0.25)]
        case .motionXY: specs = [route(.motionTiltX, pan, 0.25), route(.motionTiltY, filter, 0.25)]
        case .tiltFilter: specs = [route(.motionTiltY, filter, 0.25)]
        case .turnPan: specs = [route(.motionRotation, pan, 0.20)]
        case .movementFilter: specs = [route(.motionEnergy, filter, 0.20, .unipolar, .square)]
        case .breathFilter: specs = [route(.breath, filter, 0.20, .unipolar)]
        case .heartFilter: specs = [route(.heartRate, filter, 0.10, .unipolar)]
        case .hrvFilter: specs = [route(.hrv, filter, 0.10, .unipolar)]
        case .coherencePan: specs = [route(.coherence, pan, 0.10, .unipolar)]
        case .lfoPan: specs = [route(.lfo1, pan, 0.25)]
        case .weaveFilter: specs = [route(.weave1, filter, 0.20, .unipolar)]
        case .envelopeFilter: specs = [route(.envelope1, filter, 0.15, .unipolar)]
        }
        for spec in specs {
            if spec.target == filter {
                guard track.kind == .instrument, track.instrument.device == .synth else {
                    throw Failure.unsupportedTarget
                }
            }
            guard project.descriptor(for: spec.target) != nil else { throw Failure.unsupportedTarget }
            let known = project.modRoutes.contains { $0.source == spec.source && $0.target == spec.target }
            let kept = project.storedRoutes.kept.contains { part in
                guard part.target == spec.target, case .object(let fields) = part.raw else { return false }
                return fields["source"] == .string(spec.source.rawValue)
            }
            guard !known, !kept else { throw Failure.existingPair }
        }
        guard project.modRoutes.count + project.keptRouteCount + specs.count <= Modulation.routeLimit else {
            throw Failure.capacity
        }
        return specs
    }

    /// The existing project preview owns snapshot validation, all-or-nothing Apply and one Undo.
    @MainActor public func preview(in store: ProjectStore, track: TrackID) throws -> CreativeSongTool.Preview {
        let specs = try plan(in: store.project, track: track)
        let commands = specs.map { spec in
            Command.setModRoute(ModulationRoute(source: spec.source, target: spec.target,
                depth: spec.depth, curve: spec.curve, polarity: spec.polarity))
        }
        let detail = specs.map { spec in
            let target = store.project.descriptor(for: spec.target)?.title ?? spec.target.description
            return "\(spec.source.rawValue) → \(target) · \(Int((spec.depth * 100).rounded()))% · \(spec.polarity.rawValue)"
        }.joined(separator: "\n")
        return try CreativeSongTool.Preview(commands, title: rawValue, detail: detail, store: store)
    }
}
