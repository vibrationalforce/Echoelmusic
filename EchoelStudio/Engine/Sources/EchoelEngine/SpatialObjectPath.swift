import EchoelCore

/// The three authored ADM lanes, resolved while building the snapshot. Renderers only
/// evaluate these immutable curves; they never search the project or construct addresses.
struct SpatialObjectPath: Sendable {
    private let object: SpatialObject
    private let azimuth: AutomationLane?
    private let elevation: AutomationLane?
    private let distance: AutomationLane?

    init?(track: Track, automation: (ParameterAddress) -> AutomationLane?) {
        guard let object = track.spatialObject else { return nil }
        self.object = object
        azimuth = automation(.init(.track(track.id), SpatialAxis.azimuth.key))
        elevation = automation(.init(.track(track.id), SpatialAxis.elevation.key))
        distance = automation(.init(.track(track.id), SpatialAxis.distance.key))
    }

    var isAutomated: Bool { azimuth != nil || elevation != nil || distance != nil }

    func value(at tick: Double) -> SpatialPosition {
        object.position(at: tick, azimuth: azimuth, elevation: elevation, distance: distance)
    }
}
