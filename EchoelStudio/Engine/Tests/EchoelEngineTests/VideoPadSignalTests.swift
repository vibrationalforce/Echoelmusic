import EchoelCore
import XCTest
@testable import EchoelEngine

final class VideoPadSignalTests: XCTestCase {
    func testOnlyRoutedPadsClaimThePictureAndLastKeyUpReleasesIt() throws {
        var monitor = VideoPadMonitor(count: 4)
        monitor.receive(source: 1, status: 0x92, 40, 100)
        monitor.receive(source: 1, status: 0x92, 35, 100)
        XCTAssertNil(monitor.signal)
        monitor.receive(source: 1, status: 0x92, 39, 127)
        let first = try XCTUnwrap(monitor.signal)
        XCTAssertEqual(first.index, 3)
        XCTAssertEqual(first.velocity, 1)
        XCTAssertEqual(first.slide, 0.5)
        monitor.receive(source: 2, status: 0x93, 36, 90)
        monitor.receive(source: 1, status: 0x82, 39, 0)
        XCTAssertEqual(monitor.signal?.index, 0)
        XCTAssertEqual(monitor.signal?.held, true)
        monitor.receive(source: 1, status: 0x92, 36, 0)
        XCTAssertEqual(monitor.signal?.held, false, "A final release on a merged key can come from another port.")
        let ended = monitor.signal
        monitor.receive(source: 2, status: 0xD3, 125, 0)
        XCTAssertEqual(monitor.signal, ended, "Do not move a released picture with the next note's pressure.")
    }

    func testMPEZoneRemembersPreBendAndIsolatesPortMemberAndPolyPressure() throws {
        var monitor = VideoPadMonitor(count: 16)
        monitor.receive(source: 1, status: 0xE2, 0, 96)
        monitor.receive(source: 1, status: 0x92, 51, 125)
        let initial = try XCTUnwrap(monitor.signal)
        XCTAssertEqual(initial.bendSemitones, 24)
        monitor.receive(source: 1, status: 0xB3, 74, 0)
        monitor.receive(source: 2, status: 0xD2, 127, 0)
        monitor.receive(source: 2, status: 0xE0, 0, 0)
        monitor.receive(source: 1, status: 0xA2, 50, 127)
        XCTAssertEqual(monitor.signal, initial)
        monitor.receive(source: 1, status: 0xA2, 51, 127)
        monitor.receive(source: 1, status: 0xB2, 74, 127)
        monitor.receive(source: 1, status: 0xE0, 0, 0)
        let expressive = try XCTUnwrap(monitor.signal)
        XCTAssertEqual(expressive.began, initial.began)
        XCTAssertEqual(expressive.bendSemitones, 22)
        XCTAssertEqual(expressive.slide, 1)
        XCTAssertEqual(expressive.pressure, 1)
        monitor.receive(source: 1, status: 0xB2, 121, 0)
        XCTAssertEqual(monitor.signal?.bendSemitones, -2)
        XCTAssertEqual(monitor.signal?.pressure, 0)
        XCTAssertEqual(monitor.signal?.slide, 0.5)
    }

    func testGestureCreatesAValidPoseAndAllThreeAxesAtOnePlayheadTick() throws {
        var monitor = VideoPadMonitor(count: 4)
        monitor.receive(source: 1, status: 0x92, 36, 110)
        monitor.receive(source: 1, status: 0xE2, 0, 96)
        monitor.receive(source: 1, status: 0xD2, 127, 0)
        monitor.receive(source: 1, status: 0xB2, 74, 0)
        let pose = try XCTUnwrap(monitor.signal?.spatialPosition)
        XCTAssertTrue(pose.isValid)
        XCTAssertEqual(pose.azimuth, -90)
        XCTAssertEqual(pose.elevation, -90)
        XCTAssertEqual(pose.distance, 0.2, accuracy: 1e-10)
        var song = Project()
        let id = TrackID()
        try Command.addTrack(id: id, name: "Pads", kind: .instrument, index: nil).apply(to: &song)
        let commands = song.spatialCommands(track: id, position: pose, at: 960)
        for command in commands { try command.apply(to: &song) }
        let track = try XCTUnwrap(song.track(id))
        XCTAssertEqual(song.spatialPosition(of: track, at: 960), pose)
        XCTAssertEqual(song.spatialPosition(of: track, at: 0), .from(pan: 0))
    }

    func testAddressedExpressionHonoursOwnerAndDetach() throws {
        var monitor = VideoPadMonitor(count: 1)
        monitor.receive(source: 1, status: 0x92, 36, 127, owner: 11)
        monitor.express(.pressure(.max), pitch: 36, owner: 12)
        monitor.express(.pressure(.max), pitch: 37, owner: 11)
        XCTAssertEqual(monitor.signal?.pressure, 0)
        monitor.express(.pitchBend(0), pitch: 36, owner: 11)
        monitor.express(.brightness(0), pitch: 36, owner: 11)
        monitor.express(.pressure(.max), pitch: 36, owner: 11)
        let first = try XCTUnwrap(monitor.signal)
        XCTAssertEqual(first.pressure, 1)
        XCTAssertEqual(first.slide, 0)
        XCTAssertEqual(first.bendSemitones, -48)
        monitor.express(.reset, pitch: 36, owner: 11)
        monitor.express(.detach, pitch: 36, owner: 11)
        monitor.express(.pitchBend(0), pitch: 36, owner: 11)
        XCTAssertEqual(monitor.signal?.bendSemitones, 0)
        XCTAssertEqual(monitor.signal?.slide, 0.5)
        XCTAssertEqual(monitor.signal?.pressure, 0)
    }

    func testDisconnectAndPanicDoNotLeakControllerState() {
        var monitor = VideoPadMonitor(count: 1)
        for clear in [0, 120, 123] {
            monitor.receive(source: 1, status: 0xD1, 126, 0)
            monitor.receive(source: 1, status: 0x91, 36, 100)
            XCTAssertNotNil(monitor.signal)
            if clear == 0 { monitor.disconnect(1) }
            else { monitor.receive(source: 1, status: 0xB1, UInt8(clear), 0) }
            XCTAssertNil(monitor.signal)
            monitor.receive(source: 1, status: 0x91, 36, 100)
            XCTAssertEqual(monitor.signal?.pressure, 0)
        }
    }

    func testBodyRouteNeedsRealSignalAndExplicitEgressAndNeverSharesHealth() {
        let id = TrackID(), inputs = ModulationInputs()
        var project = Project(modRoutes: [
            ModulationRoute(source: .heartRate, target: .pan(id), depth: 0.25, curve: .square, polarity: .bipolar),
            ModulationRoute(source: .breath, target: .volume(id), depth: 0.5),
            ModulationRoute(source: .motionRotation, target: .pan(id), depth: 0.1, enabled: false)
        ])
        func offset(_ destination: VideoPadPan.Destination) -> Double? {
            VideoPadPan.offset(track: id, in: project, inputs: inputs, at: nil, destination: destination)
        }
        let sharing = VideoPadPan.Destination.outgoing(.init(sharesBody: true))
        inputs.set(.breath, 1)
        inputs.set(.motionRotation, 1)
        XCTAssertNil(offset(.local))
        inputs.set(.heartRate, 0.25, mayLeaveDevice: false)
        XCTAssertEqual(offset(.local), -0.125)
        XCTAssertNil(offset(sharing))
        inputs.set(.heartRate, 0.75)
        XCTAssertNil(offset(.outgoing(.off)))
        XCTAssertEqual(offset(sharing), 0.125)
        inputs.set(.heartRate, .nan)
        XCTAssertNil(offset(.local))
        project.modRoutes = []
        inputs.set(.heartRate, 1)
        XCTAssertNil(offset(.local))
    }

    func testMotionTakesOnlyOverrideLiveReadingsForAnOfflineRender() {
        let id = TrackID(), inputs = ModulationInputs()
        var project = Project(modRoutes: [.init(source: .motionTiltX, target: .pan(id), depth: 0.5)])
        project.bodyTakes = [.init(source: .motionTiltX, runs: [
            .init(points: [.init(tick: 20, value: 0), .init(tick: 40, value: 1)])
        ])]
        inputs.set(.motionTiltX, 1)
        XCTAssertEqual(VideoPadPan.offset(track: id, in: project, inputs: inputs, at: nil, destination: .local), 1)
        XCTAssertEqual(VideoPadPan.offset(track: id, in: project, inputs: inputs, at: 30, destination: .local), 1)
        inputs.set(.motionTiltX, .nan)
        XCTAssertNil(VideoPadPan.offset(track: id, in: project, inputs: inputs, at: 30, destination: .local))
        inputs.set(.motionTiltX, 1)
        func offset(_ tick: Double?) -> Double? {
            VideoPadPan.offset(track: id, in: project, inputs: inputs, at: tick, destination: .local,
                               renderRecordedMotion: true)
        }
        XCTAssertEqual(offset(30), 0.5)
        XCTAssertNil(offset(19))
        XCTAssertNil(offset(41))
        XCTAssertNil(offset(nil))
        project.bodyTakes = []
        XCTAssertEqual(offset(30), 1)
    }
}
