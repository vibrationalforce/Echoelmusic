import Foundation
import XCTest
@testable import EchoelCore

final class SpatialObjectTests: XCTestCase {
    @MainActor func testAuthoredCoordinatesPlayOnBothTransportsAndSurviveReorderAndUndo() async throws {
        let a = TrackID(), b = TrackID()
        let store = ProjectStore(project: Project(tempo: 120))
        try store.perform([.addTrack(id: a, name: "One", kind: .audio, index: nil),
                           .addTrack(id: b, name: "Two", kind: .instrument, index: nil),
                           .setPan(.track(a), pan: 0.5)], title: "Source tracks")
        let seed = store.project
        XCTAssertEqual(seed.formatVersion, 5)
        let back = SpatialPosition(azimuth: 165, elevation: -38, distance: 0.35)
        let left = SpatialPosition(azimuth: 35, elevation: 57, distance: 0.90)
        try store.perform(.setSpatialPosition(track: b, position: back))
        XCTAssertEqual(store.project.track(b)?.spatialObject?.number, 2)
        XCTAssertEqual(store.project.formatVersion, 6)
        let json = try XCTUnwrap(String(data: ProjectCodec.encode(store.project), encoding: .utf8))
        XCTAssertTrue(json.contains("\"formatVersion\" : 6"))
        XCTAssertThrowsError(try ProjectCodec.decode(Data(json.replacingOccurrences(of: "\"formatVersion\" : 6", with: "\"formatVersion\" : 5").utf8)))
        try store.perform(store.project.spatialCommands(track: b, position: left, at: 960), title: "Write three axes")
        XCTAssertEqual(store.project.automation.count, 3)
        try store.perform(.moveTrack(b, toIndex: 0))
        let saved = try ProjectCodec.decode(ProjectCodec.encode(store.project))
        let oscs = ADMObject.tracks(in: saved, atPosition: 480) { _ in 0.25 }
        XCTAssertEqual(oscs.map(\.index), [2, 1])
        let object = oscs[0]
        XCTAssertEqual(object.positionMessage.floats[0], 100, accuracy: 0.001)
        XCTAssertEqual(object.positionMessage.floats[1], 9.5, accuracy: 0.001)
        XCTAssertEqual(object.positionMessage.floats[2], 0.625, accuracy: 0.0001)
        XCTAssertEqual(oscs[1].azimuth, -45)
        try store.perform(.setSpatialPosition(track: b, position: nil))
        XCTAssertTrue(store.project.automation.isEmpty)
        XCTAssertEqual(store.project.formatVersion, 5)
        store.undo()
        XCTAssertEqual(store.project, saved)
        XCTAssertEqual(store.project.formatVersion, 6)
        store.undo(); store.undo(); store.undo()
        XCTAssertEqual(store.project, seed)
        XCTAssertEqual(store.project.formatVersion, 5)
    }

    func testCalibratedFrontRearRightUpAndStalenessLeaveAuthoredDistanceAlone() throws {
        let neutral = try XCTUnwrap(PointingDirection(x: 0, y: 1, z: 0))
        let authored = SpatialPosition(azimuth: 19, elevation: 0, distance: 0.42)
        var calibration = PointingCalibration()
        calibration.observe(neutral, seconds: 1)
        XCTAssertTrue(calibration.setNeutral(at: 1))
        let poses: [(Double, Double, Double, Double, Double)] = [(0,1,0,0,0), (1,0,0,-90,0),
            (-1,0,0,90,0), (0,-1,0,-180,0), (0,0,1,19,90), (0,0,-1,19,-90)]
        for (i,item) in poses.enumerated() {
            let t = 1.05 + Double(i)*0.02
            calibration.observe(PointingDirection(x: item.0,y: item.1,z: item.2), seconds: t)
            let p = try XCTUnwrap(calibration.objectPosition(at: t, keeping: authored)).1
            if abs(item.3) == 180 { XCTAssertEqual(abs(p.azimuth), 180, accuracy: 0.000001) }
            else { XCTAssertEqual(p.azimuth,item.3,accuracy:0.000001) }
            XCTAssertEqual(p.elevation,item.4,accuracy:0.000001)
            XCTAssertEqual(p.distance,0.42)
        }
        XCTAssertNil(calibration.objectPosition(at: 4, keeping: authored))
        calibration.observe(neutral, seconds: 4.1)
        XCTAssertNil(calibration.objectPosition(at: 4.1, keeping: authored))
        XCTAssertTrue(calibration.setNeutral(at: 4.1))
    }

    /// From behind on the left to behind on the right in one second.
    private func behind() throws -> (Project, Track) {
        let id = TrackID()
        var song = Project(tempo: 120)
        try Command.addTrack(id: id, name: "Round", kind: .audio, index: nil).apply(to: &song)
        try Command.setSpatialPosition(track: id, position: .init(azimuth: 170, elevation: 0, distance: 1)).apply(to: &song)
        XCTAssertEqual(song.formatVersion, 6, "an object at rest needs nothing new")
        for command in song.spatialCommands(track: id, position: .init(azimuth: -170, elevation: 0, distance: 1), at: 1_920) {
            try command.apply(to: &song)
        }
        return (song, try XCTUnwrap(song.track(id)))
    }

    func testAnObjectMovingFromLeftToRightBehindTheListenerStaysBehind() throws {
        let (song, track) = try behind()
        XCTAssertEqual(song.formatVersion, 9)
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(song)), song)
        for tick in stride(from: 0.0, through: 1_920, by: 60) {
            let place = song.spatialPosition(of: track, at: tick)
            XCTAssertGreaterThanOrEqual(abs(place.azimuth), 170, "tick \(tick)")
            XCTAssertTrue(place.isValid)
            XCTAssertEqual(ADMObject.tracks(in: song, atPosition: tick) { _ in 1 }.first?.azimuth ?? 0, Float(place.azimuth), accuracy: 0.001)
        }
        XCTAssertEqual(song.spatialPosition(of: track, at: 480).azimuth, 175, accuracy: 0.001)
        XCTAssertEqual(song.spatialPosition(of: track, at: 1_440).azimuth, -175, accuracy: 0.001)

        // In the file, no block runs through the numbers between the two sides.
        let lane = try XCTUnwrap(song.automation(for: .init(.track(track.id), SpatialAxis.azimuth.key)))
        let blocks = ADMBWF.blocks(position: try XCTUnwrap(track.spatialObject).position, lanes: [.azimuth: lane], turnsShortWay: true,
                                   tempoMap: song.tempoMap, duration: 100_000)
        XCTAssertEqual(blocks.map(\.duration).reduce(0, +), 100_000)
        XCTAssertTrue(blocks.allSatisfy { abs($0.azimuth) >= 170 })
        for (one, next) in zip(blocks, blocks.dropFirst()) where abs(one.azimuth - next.azimuth) > 180 { XCTAssertTrue(next.jumps) }
        XCTAssertEqual(blocks.dropFirst().filter(\.jumps).count, 1)
    }

    /// A song moved by an earlier build sounds as it did, and saves as it did.
    func testAnObjectMovedBeforeKeepsItsWay() throws {
        var (song, track) = try behind()
        song.tracks[0].spatialObject?.turnsShortWay = nil
        track = song.tracks[0]
        XCTAssertEqual(song.formatVersion, 6)
        XCTAssertEqual(song.spatialPosition(of: track, at: 960).azimuth, 0, accuracy: 0.001)
        for command in song.spatialCommands(track: track.id, position: .init(azimuth: -90, elevation: 0, distance: 1), at: 2_880) {
            try command.apply(to: &song)
        }
        XCTAssertEqual(song.spatialPosition(of: song.tracks[0], at: 960).azimuth, 0, accuracy: 0.001)
        XCTAssertEqual(song.formatVersion, 6)
    }

    /// A point added at the playhead and the first movement of a pass leave what plays before them.
    func testAnEditInsideATurnBehindKeepsTheTurn() throws {
        let (song, track) = try behind()
        let address = ParameterAddress(.track(track.id), SpatialAxis.azimuth.key)
        let lane = try XCTUnwrap(song.automation(for: address))
        XCTAssertTrue(song.turnsShortWay(address))
        let before = stride(from: 0.0, through: 1_920, by: 60).map { song.spatialPosition(of: track, at: $0).azimuth }
        var added = song
        try Command.setAutomation(address, points: lane.pointsAdding(at: 960, fallback: 0, turning: true)).apply(to: &added)
        XCTAssertEqual(added.automation(for: address)?.points.count, lane.points.count + 1)
        let after = stride(from: 0.0, through: 1_920, by: 60).map { added.spatialPosition(of: added.tracks[0], at: $0).azimuth }
        for (one, other) in zip(before, after) { XCTAssertEqual(Foundation.cos((one - other) * .pi / 180), 1, accuracy: 1e-9) }

        var moved = song
        let pass = lane.pointsRecording(150, at: 960, after: nil, initialValue: 0, turning: true)
        try Command.setAutomation(address, points: pass).apply(to: &moved)
        for tick in stride(from: 0.0, to: 960, by: 60) {
            let way = moved.spatialPosition(of: moved.tracks[0], at: tick).azimuth - song.spatialPosition(of: track, at: tick).azimuth
            XCTAssertEqual(Foundation.cos(way * .pi / 180), 1, accuracy: 1e-6)
        }
        XCTAssertFalse(song.turnsShortWay(address, with: [AutomationPoint(tick: 0, value: 10)]))
        XCTAssertFalse(song.turnsShortWay(.init(.track(track.id), SpatialAxis.elevation.key)))
    }

    /// The other way round is one point more; without points nothing of the new way is stored.
    func testAPointInFrontSendsItPastTheFrontAndClearingForgetsTheTurn() throws {
        var (song, track) = try behind()
        try Command.setSpatialPosition(track: track.id, position: .init(azimuth: 20, elevation: 0, distance: 1)).apply(to: &song)
        XCTAssertEqual(song.tracks[0].spatialObject?.turnsShortWay, true, "a new resting place keeps the way it moves")
        for command in song.spatialCommands(track: track.id, position: .init(azimuth: 0, elevation: 0, distance: 1), at: 960) {
            try command.apply(to: &song)
        }
        XCTAssertEqual(song.spatialPosition(of: song.tracks[0], at: 480).azimuth, 85, accuracy: 0.001)
        XCTAssertEqual(song.formatVersion, 6, "no step past half a circle, nothing an older build would miss")
        try Command.setAutomation(.init(.track(track.id), SpatialAxis.azimuth.key), points: []).apply(to: &song)
        XCTAssertEqual(song.formatVersion, 6)
        track = song.tracks[0]
        XCTAssertEqual(song.spatialPosition(of: track, at: 960).azimuth, 20)
    }

    func testOffGridTurnIsPreservedInADMBlocksAndBadCoordinatesAreRejected() throws {
        let track = TrackID()
        var project = Project(tempo: 120)
        try Command.addTrack(id: track, name: "Close turn", kind: .audio, index: nil).apply(to: &project)
        let home = SpatialPosition.from(pan: 0)
        try Command.setSpatialPosition(track: track, position: home).apply(to: &project)
        for p in [SpatialPosition(azimuth: 181,elevation: 0,distance: 1),
                  SpatialPosition(azimuth: 0,elevation: .nan,distance: 1),
                  SpatialPosition(azimuth: 0,elevation: 0,distance: -0.1)] {
            XCTAssertThrowsError(try Command.setSpatialPosition(track: track, position: p).apply(to: &project))
        }
        let address = ParameterAddress(.track(track), SpatialAxis.elevation.key)
        let lane = AutomationLane(target: address, points: [AutomationPoint(tick:0,value:0),
            AutomationPoint(tick:11,value:50),AutomationPoint(tick:18,value:0)])
        let blocks = ADMBWF.blocks(position: home, lanes: [.elevation: lane], tempoMap: project.tempoMap, duration: 20_000)
        XCTAssertEqual(try XCTUnwrap(blocks.map(\.elevation).max()), 50, accuracy: 0.09)
        XCTAssertEqual(blocks.map(\.duration).reduce(0,+),20_000)
        XCTAssertTrue(blocks.allSatisfy { $0.duration > 0 })
    }
}
