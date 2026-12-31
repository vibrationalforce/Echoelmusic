import Foundation

/// ADM polar coordinates, relative to the listener: positive azimuth is left, positive elevation
/// is up, and unit distance is the loudspeaker circle. The distance is authored, never inferred
/// from a phone's orientation.
public struct SpatialPosition: Codable, Equatable, Sendable {
    public var azimuth: Double
    public var elevation: Double
    public var distance: Double
    public init(azimuth: Double, elevation: Double, distance: Double) {
        self.azimuth = azimuth; self.elevation = elevation; self.distance = distance
    }
    public var isValid: Bool { (-180...180).contains(azimuth) && (-90...90).contains(elevation) && (0...1).contains(distance) }
    public static func from(pan: Double) -> Self {
        .init(azimuth: -90 * max(-1, min(1, pan)), elevation: 0, distance: 1)
    }
}

public struct SpatialObject: Codable, Equatable, Sendable {
    /// Stable ADM-OSC object number. The ADM-BWF export uses it for the audioObject ID.
    public let number: Int
    public var position: SpatialPosition
    /// Whether an automated azimuth turns the shorter way, also behind the listener (format 9).
    /// Nil in a song moved before that existed: its azimuth runs through the front, as it was heard.
    public var turnsShortWay: Bool?

    init(number: Int, position: SpatialPosition, turnsShortWay: Bool? = nil) {
        self.number = number
        self.position = position
        self.turnsShortWay = turnsShortWay
    }

    /// Where the object is at `tick` with the lanes of its track. Arithmetic only, render-safe.
    @inline(__always)
    public func position(at tick: Double, azimuth: AutomationLane?, elevation: AutomationLane?,
                         distance: AutomationLane?) -> SpatialPosition {
        SpatialPosition(azimuth: (turnsShortWay == true ? azimuth?.turn(atPosition: tick) : azimuth?.value(atPosition: tick))
                            ?? position.azimuth,
                        elevation: elevation?.value(atPosition: tick) ?? position.elevation,
                        distance: distance?.value(atPosition: tick) ?? position.distance)
    }
}

public enum SpatialAxis: String, CaseIterable, Codable, Sendable {
    case azimuth, elevation, distance
    public var key: ParameterKey { ParameterKey(rawValue: "object." + rawValue) }
    public init?(key: ParameterKey) {
        guard key.rawValue.hasPrefix("object.") else { return nil }
        self.init(rawValue: String(key.rawValue.dropFirst(7)))
    }
    var field: WritableKeyPath<SpatialPosition, Double> {
        switch self { case .azimuth: \.azimuth; case .elevation: \.elevation; case .distance: \.distance }
    }
    var range: ClosedRange<Double> {
        switch self { case .azimuth: -180...180; case .elevation: -90...90; case .distance: 0...1 }
    }
    public func value(in pose: SpatialPosition) -> Double { pose[keyPath: field] }
    func descriptor(track: Track) -> ParameterDescriptor {
        ParameterDescriptor(address: .init(.track(track.id), key), title: track.name + " " + rawValue.capitalized,
                            unit: .amount, range: range, defaultValue: self == .distance ? 1 : 0, taper: .linear)
    }
}

extension Project {
    /// Preserve legacy numbering until a track is explicitly placed. Reserve every authored
    /// number first, then route unplaced tracks to the remaining slots in song order.
    public var spatialNumbers: [TrackID: Int] {
        var taken = Set(tracks.compactMap { $0.spatialObject?.number })
        var next = 1
        var result: [TrackID: Int] = [:]
        for track in tracks {
            if let number = track.spatialObject?.number { result[track.id] = number; continue }
            while taken.contains(next) { next += 1 }
            result[track.id] = next
            taken.insert(next)
            next += 1
        }
        return result
    }

    public func spatialPosition(of track: Track, at position: Double) -> SpatialPosition {
        guard let object = track.spatialObject else {
            return .from(pan: automation(for: .pan(track.id))?.value(atPosition: position) ?? track.mixer.pan)
        }
        func lane(_ axis: SpatialAxis) -> AutomationLane? { automation(for: .init(.track(track.id), axis.key)) }
        return object.position(at: position, azimuth: lane(.azimuth), elevation: lane(.elevation), distance: lane(.distance))
    }

    /// All three axes at the same tick in one undo group. A new lane is anchored at the
    /// preceding static position at song start, and writing an existing tick replaces it.
    public func spatialCommands(track id: TrackID, position: SpatialPosition, at tick: Tick?) -> [Command] {
        guard let track = track(id) else { return [] }
        guard let tick else { return [.setSpatialPosition(track: id, position: position)] }
        let initial = track.spatialObject?.position ?? spatialPosition(of: track, at: 0)
        var commands: [Command] = track.spatialObject == nil ? [.setSpatialPosition(track: id, position: initial)] : []
        for axis in SpatialAxis.allCases {
            let address = ParameterAddress(.track(id), axis.key)
            var points = automation(for: address)?.points ?? []
            if points.isEmpty && tick > 0 { points.append(AutomationPoint(tick: 0, value: axis.value(in: initial))) }
            if let index = points.firstIndex(where: { $0.tick == tick }) {
                points[index].value = axis.value(in: position)
            } else {
                points.append(AutomationPoint(tick: tick, value: axis.value(in: position)))
                points.sort { $0.tick < $1.tick }
            }
            commands.append(.setAutomation(address, points: points))
        }
        return commands
    }
}

extension Project {
    /// Whether the lane `target` turns the short way behind the listener once it holds `points`, or
    /// as it stands. The first step of more than half a circle decides it for the whole lane: a lane
    /// an earlier build gave such a step keeps going the way its numbers say, also for steps added now.
    public func turnsShortWay(_ target: ParameterAddress, with points: [AutomationPoint]? = nil) -> Bool {
        guard target.key == SpatialAxis.azimuth.key, case .track(let id) = target.owner,
              let object = track(id)?.spatialObject else { return false }
        guard let points else { return object.turnsShortWay == true }
        guard AutomationLane.turnsPastHalf(points) else { return false }
        return object.turnsShortWay == true || !AutomationLane.turnsPastHalf(automation(for: target)?.points ?? [])
    }
}
