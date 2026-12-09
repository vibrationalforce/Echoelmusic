import EchoelCore
import Foundation

/// SceneKit/RealityKit look down −Z; ADM looks forwards at 0° and turns left at +90°.
enum SpatialPlacement: String, CaseIterable {
    case front, left, back, right, above, below

    func position(distance: Double) -> SpatialPosition {
        switch self {
        case .front: .init(azimuth: 0, elevation: 0, distance: distance)
        case .left: .init(azimuth: 90, elevation: 0, distance: distance)
        case .back: .init(azimuth: 180, elevation: 0, distance: distance)
        case .right: .init(azimuth: -90, elevation: 0, distance: distance)
        case .above: .init(azimuth: 0, elevation: 90, distance: distance)
        case .below: .init(azimuth: 0, elevation: -90, distance: distance)
        }
    }

    func commands(in project: Project, for track: Track) -> [Command] {
        let current = project.spatialPosition(of: track, at: 0)
        return Self.commands(for: position(distance: current.distance), in: project, track: track)
    }

    static func commands(for pose: SpatialPosition, in project: Project, track: Track) -> [Command] {
        let hasAutomation = SpatialAxis.allCases.contains {
            project.automation(for: .init(.track(track.id), $0.key)) != nil
        }
        return project.spatialCommands(track: track.id, position: pose,
                                       at: hasAutomation ? 0 : nil)
    }

    /// The source keeps its prior bearing at the poles and both angles at the listener.
    static func position(at point: SIMD3<Float>, previous: SpatialPosition) -> SpatialPosition? {
        let x = Double(point.x), y = Double(point.y), z = Double(point.z)
        guard x.isFinite, y.isFinite, z.isFinite else { return nil }
        let horizontal = hypot(x, z), distance = hypot(horizontal, y)
        guard distance > 0.000_001 else {
            return .init(azimuth: previous.azimuth, elevation: previous.elevation, distance: 0)
        }
        let azimuth = horizontal > 0.000_001 ? atan2(-x, -z) * 180 / .pi : previous.azimuth
        return .init(azimuth: azimuth, elevation: atan2(y, horizontal) * 180 / .pi, distance: min(1, distance))
    }

    static func point(for position: SpatialPosition) -> SIMD3<Float> {
        let a = position.azimuth * .pi / 180, e = position.elevation * .pi / 180
        let radius = Float(position.distance)
        return radius * SIMD3(Float(-sin(a) * cos(e)), Float(sin(e)), Float(-cos(a) * cos(e)))
    }
}
