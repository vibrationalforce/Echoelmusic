import EchoelCore

/// The three authored ADM lanes, resolved while building the snapshot. Renderers only
/// evaluate these immutable curves; they never search the project or construct addresses.
struct SpatialObjectPath: Sendable {
    private let position: SpatialPosition
    private let azimuth: AutomationLane?
    private let elevation: AutomationLane?
    private let distance: AutomationLane?

    init?(track: Track, automation: (ParameterAddress) -> AutomationLane?) {
        guard let object = track.spatialObject else { return nil }
        position = object.position
        azimuth = automation(.init(.track(track.id), SpatialAxis.azimuth.key))
        elevation = automation(.init(.track(track.id), SpatialAxis.elevation.key))
        distance = automation(.init(.track(track.id), SpatialAxis.distance.key))
    }

    var isAutomated: Bool { azimuth != nil || elevation != nil || distance != nil }

    func value(at tick: Double) -> SpatialPosition {
        SpatialPosition(azimuth: azimuth?.value(atPosition: tick) ?? position.azimuth,
                        elevation: elevation?.value(atPosition: tick) ?? position.elevation,
                        distance: distance?.value(atPosition: tick) ?? position.distance)
    }
}
