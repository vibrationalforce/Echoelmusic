import Foundation
import XCTest
@testable import EchoelCore

final class ModulationRouteEditTests: XCTestCase {
    @MainActor
    func testPrepareDoesNotEditThenCommitAndUndoUseOneSongEntry() throws {
        let store = ProjectStore()
        let before = store.project
        let route = ModulationRoute(source: .lfo1, target: .masterPan, depth: -0.375, polarity: .bipolar)
        let command = try XCTUnwrap(ModulationRouteEdit.save(route, replacing: nil, owner: .master, in: before))
        XCTAssertEqual(store.project, before)
        try store.perform([command], title: "Add Modulation Route")
        XCTAssertEqual(store.project.modRoutes, [route])
        store.undo()
        XCTAssertEqual(store.project, before)
    }

    func testNewPairCannotDoubleAnExistingDisabledRoute() {
        let old = ModulationRoute(source: .heartRate, target: .masterPan, depth: 0.25, enabled: false)
        let proposed = ModulationRoute(source: .heartRate, target: .masterPan, depth: -0.5)
        var song = Project()
        song.modRoutes = [old]
        XCTAssertThrowsError(try ModulationRouteEdit.save(proposed, replacing: nil, owner: .master, in: song)) {
            XCTAssertEqual($0 as? ModulationRouteEdit.Failure, .duplicatePair)
        }
    }

    func testConflictingEditAndRemoveBothRejectTheStaleSnapshot() {
        let old = ModulationRoute(source: .heartRate, target: .masterPan, depth: 0.25)
        var newer = old
        newer.depth = 0.5
        var song = Project()
        song.modRoutes = [newer]
        var proposed = old
        proposed.polarity = .bipolar
        XCTAssertThrowsError(try ModulationRouteEdit.save(proposed, replacing: old, owner: .master, in: song)) {
            XCTAssertEqual($0 as? ModulationRouteEdit.Failure, .stale)
        }
        XCTAssertThrowsError(try ModulationRouteEdit.remove(old, owner: .master, in: song)) {
            XCTAssertEqual($0 as? ModulationRouteEdit.Failure, .stale)
        }
        XCTAssertEqual(song.modRoutes, [newer])
    }

    func testNoOpAndCapacityHaveSeparateOutcomes() throws {
        var song = Project()
        let old = ModulationRoute(source: .heartRate, target: .masterPan, depth: 0.25)
        song.modRoutes = [old] + (1..<Modulation.routeLimit).map { _ in
            ModulationRoute(source: .hrv, target: .masterVolume, depth: 0.25)
        }
        XCTAssertNil(try ModulationRouteEdit.save(old, replacing: old, owner: .master, in: song))
        var muted = old
        muted.enabled = false
        XCTAssertNotNil(try ModulationRouteEdit.save(muted, replacing: old, owner: .master, in: song))
        let newPair = ModulationRoute(source: .lfo1, target: .masterPan, depth: 0.25)
        XCTAssertThrowsError(try ModulationRouteEdit.save(newPair, replacing: nil, owner: .master, in: song)) {
            XCTAssertEqual($0 as? ModulationRouteEdit.Failure, .capacity)
        }
    }

    func testUnsupportedAndMissingTargetsAndInvalidDepthAreRefused() {
        let song = Project()
        XCTAssertEqual(ModulationRouteEdit.targets(for: .master, in: song), [.masterVolume, .masterPan])
        XCTAssertTrue(ModulationRouteEdit.targets(for: .project, in: song).isEmpty)
        let missing = TrackID(UUID())
        XCTAssertTrue(ModulationRouteEdit.targets(for: .track(missing), in: song).isEmpty)
        let lost = ModulationRoute(source: .lfo1, target: .pan(missing), depth: 0.25)
        XCTAssertThrowsError(try ModulationRouteEdit.save(lost, replacing: nil, owner: .track(missing), in: song)) {
            XCTAssertEqual($0 as? ModulationRouteEdit.Failure, .target)
        }
        for depth in [Double.nan, .infinity, -1.01, 1.01] {
            let invalid = ModulationRoute(source: .lfo1, target: .masterPan, depth: depth)
            XCTAssertThrowsError(try ModulationRouteEdit.save(invalid, replacing: nil, owner: .master, in: song)) {
                XCTAssertEqual($0 as? ModulationRouteEdit.Failure, .depth)
            }
        }
    }
}
