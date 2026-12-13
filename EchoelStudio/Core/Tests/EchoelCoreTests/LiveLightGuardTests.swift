import EchoelCore
import XCTest

final class LiveLightGuardTests: XCTestCase {
    func testHoldNeverReadsIncomingSingleAndBlackoutStaysDarkUntilRelease() {
        let target = LightFixture.Look(dimmer: 1, red: 0.4, green: 0.5, blue: 0.6)
        func forbidden() -> LightFixture.Look { XCTFail("Read a fresh level during Hold"); return target }
        var guardRail = LiveLightGuard()
        XCTAssertEqual(guardRail.fixture(forbidden(), after: 1, hold: true, blackout: false), .dark)
        let live = guardRail.fixture(target, after: 0.1, hold: false, blackout: false)
        XCTAssertGreaterThan(live.dimmer, 0)
        for _ in 0..<90 {
            XCTAssertEqual(guardRail.fixture(forbidden(), after: 0.05, hold: true, blackout: false), live)
        }
        _ = guardRail.fixture(forbidden(), after: 0.05, hold: true, blackout: true)
        XCTAssertEqual(guardRail.fixture(forbidden(), after: 1, hold: true, blackout: false), .dark)
        let resumed = guardRail.fixture(target, after: 0.05, hold: false, blackout: false)
        XCTAssertEqual(resumed.dimmer, FlashLimit.maximumRate * 0.05, accuracy: 1e-10)
    }

    func testHeldRigFreezesMotionParksSpecialChannelsAndDropsRepatch() throws {
        var project = Project()
        let head = PatchedFixture(name: "Head", profile: .movingHead, universe: 1, address: 1)
        let uv = PatchedFixture(name: "UV", profile: .rgbaUV, universe: 1, address: 9)
        let strobe = PatchedFixture(name: "Flash", profile: .strobe, universe: 1, address: 14)
        for item in [head, uv, strobe] { try Command.addFixture(item).apply(to: &project) }
        let patch = project.lighting
        var cue = patch.restState
        cue[head.id]?[.pan] = 0.3
        cue[head.id]?[.dimmer] = 0.65
        cue[head.id]?[.red] = 0.4
        cue[uv.id]?[.uv] = 0.55
        cue[uv.id]?[.blue] = 0.35
        cue[strobe.id]?[.dimmer] = 0.85
        var guardRail = LiveLightGuard()
        let lit = guardRail.show(cue, lighting: patch, after: 2, hold: false, blackout: false)
        XCTAssertEqual(lit[head.id]?[.dimmer], 0.65)
        let held = guardRail.show(patch.restState, lighting: patch, after: 2, hold: true, blackout: false)
        XCTAssertEqual(held[head.id], lit[head.id])
        XCTAssertEqual(held[uv.id]?[.uv], 0)
        XCTAssertEqual(held[strobe.id]?[.dimmer], 0)
        let original = patch.universes(held)
        for i in 0..<100 {
            let frame = guardRail.show(i.isMultiple(of: 2) ? cue : patch.restState, lighting: patch,
                                       after: 0.025, hold: true, blackout: false)
            XCTAssertEqual(patch.universes(frame), original)
        }
        XCTAssertEqual(guardRail.positionForExit?[head.id]?[.pan], 0.3)
        try Command.patchFixture(head.id, universe: 2, address: 2).apply(to: &project)
        let moved = guardRail.show(cue, lighting: project.lighting, after: 1, hold: true, blackout: false)
        XCTAssertEqual(moved[head.id]?[.dimmer], 0)
        XCTAssertEqual(moved[uv.id]?[.blue], 0.35, "untouched rig channels must not blink")
        let single = LightFixture.Look(dimmer: 1, red: 1, green: 1, blue: 1)
        XCTAssertEqual(guardRail.fixture(single, after: 1, hold: true, blackout: false), .dark)
    }
}
