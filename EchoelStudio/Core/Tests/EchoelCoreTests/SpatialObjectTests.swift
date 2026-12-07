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
