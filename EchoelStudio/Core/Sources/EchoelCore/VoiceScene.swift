import Foundation

/// A proposal for one track. Only its modulation routes and spatial pose belong to the song.
/// The Field and the headphone monitor are local, and the musician chooses the body source.
public struct VoiceScene: Equatable, Sendable {
    public var heartFilter: Bool
    public var breathFilter: Bool
    /// ADM degrees. Left is positive. An omitted axis keeps its existing value.
    public var azimuth: Double?
    public var elevation: Double?
    /// Listener to speaker ring, 0...1.
    public var distance: Double?
    public var visuals: Bool

    public init(heartFilter: Bool = false, breathFilter: Bool = false,
                azimuth: Double? = nil, elevation: Double? = nil,
                distance: Double? = nil, visuals: Bool = false) {
        self.heartFilter = heartFilter
        self.breathFilter = breathFilter
        self.azimuth = azimuth
        self.elevation = elevation
        self.distance = distance
        self.visuals = visuals
    }

    public var hasPosition: Bool { azimuth != nil || elevation != nil || distance != nil }
    public var usesFilter: Bool { heartFilter || breathFilter }
    public var needsTrack: Bool { usesFilter || hasPosition }
    public var isEmpty: Bool { !needsTrack && !visuals }

    public var detail: String {
        var lines: [String] = []
        if heartFilter { lines.append("Heart rate → synth cutoff") }
        if breathFilter { lines.append("Estimated breath → synth cutoff") }
        if usesFilter { lines.append("Choose a body source separately. Missing readings add no modulation.") }
        if let azimuth { lines.append("Azimuth \(azimuth)° (+ left, − right)") }
        if let elevation { lines.append("Elevation \(elevation)°") }
        if let distance { lines.append("Distance \(distance) of the speaker radius") }
        if hasPosition { lines.append("To hear the position, turn on Headphone Spatial Monitor.") }
        if visuals { lines.append("Show a local Field following the music and available body signals.") }
        return lines.joined(separator: "\n")
    }

    public enum Failure: LocalizedError, Equatable, Sendable {
        case chooseTrack, needsSynth, directOutput, automatedAxis, position, existingRoute, routeLimit

        public var errorDescription: String? {
            switch self {
            case .chooseTrack: "Choose an audio or instrument track."
            case .needsSynth: "Choose a built-in synth track for filter modulation."
            case .directOutput: "Choose a track routed to the master. Direct outputs bypass headphone positioning."
            case .automatedAxis: "Automation already controls this spatial axis. Edit its points in 3D Object."
            case .position: "Use azimuth −180…180°, elevation −90…90° and distance 0…1."
            case .existingRoute: "This filter mapping already exists. Review it in Modulation."
            case .routeLimit: "There is no room for all requested modulation routes."
            }
        }
    }

    /// Check the entire proposal on a private copy, including tracks created by a hum or a
    /// composition earlier in the same request. Return ONLY the extra commands. The caller
    /// appends them to prior in the same checked Preview and undo group.
    public func commands(in project: Project, track: TrackID?, after prior: [Command] = []) throws -> [Command] {
        var proposed = project
        for command in prior { try command.apply(to: &proposed) }
        guard needsTrack else { return [] }
        guard let id = track, let channel = proposed.track(id),
              channel.kind == .audio || channel.kind == .instrument else { throw Failure.chooseTrack }
        var result: [Command] = []
        if hasPosition {
            guard channel.output == nil else { throw Failure.directOutput }
            var pose = channel.spatialObject?.position ?? SpatialPosition.from(pan: channel.mixer.pan)
            for axis in SpatialAxis.allCases {
                let value: Double? = switch axis {
                case .azimuth: azimuth
                case .elevation: elevation
                case .distance: distance
                }
                guard let value else { continue }
                let target = ParameterAddress(.track(id), axis.key)
                guard proposed.automation(for: target) == nil else { throw Failure.automatedAxis }
                pose[keyPath: axis.field] = value
            }
            guard pose.isValid else { throw Failure.position }
            let place = Command.setSpatialPosition(track: id, position: pose)
            try place.apply(to: &proposed)
            result.append(place)
        }
        var presets: [MappingPreset] = []
        if heartFilter { presets.append(.heartFilter) }
        if breathFilter { presets.append(.breathFilter) }
        do {
            // Validate against the accumulating plan so two routes cannot claim the last slot.
            for preset in presets {
                for spec in try preset.plan(in: proposed, track: id) {
                    let route = ModulationRoute(source: spec.source, target: spec.target, depth: spec.depth,
                                                curve: spec.curve, polarity: spec.polarity)
                    let edit = Command.setModRoute(route)
                    try edit.apply(to: &proposed)
                    result.append(edit)
                }
            }
        } catch MappingPreset.Failure.existingPair {
            throw Failure.existingRoute
        } catch MappingPreset.Failure.capacity {
            throw Failure.routeLimit
        } catch MappingPreset.Failure.unsupportedTarget {
            throw Failure.needsSynth
        }
        return result
    }
}
