import XCTest
@testable import EchoelCore

final class ArrangeContactsTests: XCTestCase {
    @MainActor func testBlockAndGripKeepTheirHorizontalThresholdInBothDirections() async {
        XCTAssertEqual(ArrangeDragZone.block.rawValue, 6)
        XCTAssertEqual(ArrangeDragZone.grip.rawValue, 2)
        for zone in ArrangeDragZone.allCases {
            for sign in [-1.0, 1.0] {
                let contacts = ArrangeContacts()
                contacts.began(1)
                let minimum = zone.rawValue
                XCTAssertFalse(contacts.allowsBlockDrag(zone, dx: sign * (minimum - 0.1), dy: 0))
                XCTAssertFalse(contacts.blocksEdits, "A stationary tap remains available")
                XCTAssertTrue(contacts.allowsBlockDrag(zone, dx: sign * minimum, dy: 1))
                XCTAssertTrue(contacts.allowsBlockDrag(zone, dx: sign * 80, dy: -12))
                XCTAssertFalse(contacts.allowsBlockDrag(zone, dx: 0, dy: 0), "No snap on return to origin")
                contacts.ended(1)
            }
        }
    }

    @MainActor func testScrollCancelsPreviewEvenIfTheFingerTurnsBackBeforeLift() async {
        for zone in ArrangeDragZone.allCases {
            for dy in [-80.0, 80.0] {
                for dx in [-12.0, 0, 12] {
                    let contacts = ArrangeContacts()
                    contacts.began(1)
                    XCTAssertTrue(contacts.allowsBlockDrag(zone, dx: 14, dy: 1))
                    XCTAssertFalse(contacts.allowsBlockDrag(zone, dx: dx, dy: dy))
                    XCTAssertTrue(contacts.blocksEdits)
                    XCTAssertFalse(contacts.allowsBlockDrag(zone, dx: 120, dy: 8))
                    contacts.ended(1)
                    contacts.resetContacts()
                    XCTAssertFalse(contacts.allowsBlockDrag(zone, dx: 120, dy: 8))
                    XCTAssertTrue(contacts.canAppendClip(editable: true, accessibilityAction: true))
                    contacts.began(1)
                    XCTAssertTrue(contacts.allowsBlockDrag(zone, dx: -25, dy: 3))
                    contacts.ended(1)
                }
            }
        }
    }

    @MainActor func testAmbiguousOrInvalidMotionCannotCommitAtRelease() async {
        for zone in ArrangeDragZone.allCases {
            let threshold = zone.rawValue
            let samples: [(Double, Double)] = [(threshold, -threshold), (0, threshold),
                                               (.nan, 1), (12, .infinity), (-.infinity, 0)]
            for (dx, dy) in samples {
                let contacts = ArrangeContacts()
                contacts.began(1)
                contacts.ended(1)
                XCTAssertFalse(contacts.allowsBlockDrag(zone, dx: dx, dy: dy))
                XCTAssertFalse(contacts.allowsBlockDrag(zone, dx: 90, dy: 0))
            }
        }
    }

    @MainActor func testPinchAndSystemCancellationBlockAHorizontalFinishForEveryGrip() async {
        for zone in ArrangeDragZone.allCases {
            for cancelled in [false, true] {
                let contacts = ArrangeContacts()
                contacts.began(1)
                XCTAssertTrue(contacts.allowsBlockDrag(zone, dx: 15, dy: 0))
                if !cancelled {
                    contacts.began(1)
                    XCTAssertFalse(contacts.allowsBlockDrag(zone, dx: 18, dy: 0))
                    contacts.ended(1)
                }
                contacts.ended(1, cancelled: cancelled)
                contacts.resetContacts()
                XCTAssertFalse(contacts.allowsBlockDrag(zone, dx: 32, dy: 1))
            }
        }
    }

    @MainActor func testScrollLeavesOffGridPlacementAndUndoHistoryUntouched() async throws {
        let bar = MusicalTime.ticksPerBar(.common)
        let trackID = TrackID(), clipID = ClipID()
        var song = Project()
        try Command.addTrack(id: trackID, name: "Keys", kind: .instrument, index: nil).apply(to: &song)
        try Command.createClip(track: trackID, id: clipID, name: "A", length: bar).apply(to: &song)
        try Command.placeClip(track: trackID, id: PlacementID(), clip: clipID, start: 17).apply(to: &song)
        let track = try XCTUnwrap(song.track(trackID))
        let placement = try XCTUnwrap(track.placements.first)
        let store = ProjectStore(project: song)
        let contacts = ArrangeContacts()
        let meter = MeterMap(signature: .common)
        // Even a zero horizontal translation could snap tick 17 back to bar one.
        XCTAssertNotNil(Arranging.moved(placement, in: track, byTicks: 0, meter: meter, snap: .bar))
        @MainActor func release(dx: Double, dy: Double) throws {
            contacts.ended(1)
            guard contacts.allowsBlockDrag(.block, dx: dx, dy: dy) else { return }
            let ticks = ArrangeZoom.ticks(dragged: dx, ticksPerPoint: Double(bar) / 100)
            let command = try XCTUnwrap(Arranging.moved(placement, in: track, byTicks: ticks, meter: meter, snap: .bar))
            try store.perform(command)
        }
        contacts.began(1)
        try release(dx: 0, dy: 80)
        contacts.began(1)
        XCTAssertFalse(contacts.allowsBlockDrag(.block, dx: 12, dy: -80))
        try release(dx: 100, dy: 1)
        XCTAssertEqual(store.project, song)
        XCTAssertEqual(store.undoStack.count, 0)
        contacts.began(1)
        for dx in [10.0, 50, 90] {
            XCTAssertTrue(contacts.allowsBlockDrag(.block, dx: dx, dy: 2))
        }
        try release(dx: 100, dy: 2)
        XCTAssertEqual(store.project.track(trackID)?.placements.first?.start, bar)
        XCTAssertEqual(store.undoStack.count, 1)
        store.undo()
        XCTAssertEqual(store.project, song)
    }

    func testScrollAcrossRulerLoopAndTakeRowsNeverBecomesATapOrEdit() {
        for sign in [-1.0, 1.0] {
            for dx in [0.0, 2, 6, 12, 49] {
                XCTAssertEqual(ArrangeGesture(dx: sign * dx, dy: sign * 80), .scroll)
                XCTAssertEqual(ArrangeGesture(dx: sign * dx, dy: -sign * 80), .scroll)
            }
            XCTAssertEqual(ArrangeGesture(dx: sign * 5.9, dy: -6), .tap)
            XCTAssertEqual(ArrangeGesture(dx: sign * 6, dy: 2), .horizontal)
            XCTAssertEqual(ArrangeGesture(dx: sign * 100, dy: -70), .horizontal)
        }
        XCTAssertEqual(ArrangeGesture(dx: .nan, dy: 1), .scroll)
        XCTAssertEqual(ArrangeGesture(dx: 4, dy: .infinity), .scroll)
    }

    @MainActor func testPinchVetoSurvivesBothLiftsAndRecognizerReset() async {
        let touches = ArrangeContacts()
        touches.began(1)
        XCTAssertFalse(touches.blocksEdits)
        touches.began(1)
        XCTAssertTrue(touches.blocksEdits)
        touches.ended(1)
        XCTAssertTrue(touches.blocksEdits)
        touches.ended(1)
        touches.resetContacts()
        XCTAssertTrue(touches.blocksEdits)
        touches.began(1)
        XCTAssertFalse(touches.blocksEdits)
        touches.ended(1)
        XCTAssertFalse(touches.blocksEdits)
    }

    @MainActor func testSimultaneousTouchesAndSystemCancellationVetoTheEdit() async {
        let touches = ArrangeContacts()
        touches.began(2)
        touches.ended(2)
        XCTAssertTrue(touches.blocksEdits)
        touches.began(1)
        touches.ended(1, cancelled: true)
        XCTAssertTrue(touches.blocksEdits)
    }

    @MainActor func testExplicitClipActionsAfterPinchOrCancellationKeepTheLateDragBlocked() async {
        for cancelled in [false, true] {
            let contacts = ArrangeContacts()
            contacts.began(1)
            XCTAssertFalse(contacts.canAppendClip(editable: true, accessibilityAction: true))
            if !cancelled {
                contacts.began(1)
                XCTAssertFalse(contacts.canAppendClip(editable: true, accessibilityAction: true))
                contacts.ended(1)
                XCTAssertFalse(contacts.canAppendClip(editable: true, accessibilityAction: true))
            }
            contacts.ended(1, cancelled: cancelled)
            contacts.resetContacts()
            XCTAssertTrue(contacts.canAppendClip(editable: true, accessibilityAction: true))
            XCTAssertTrue(contacts.blocksEdits)
            XCTAssertFalse(contacts.canAppendClip(editable: true, accessibilityAction: false))
            for action in [true, false] {
                XCTAssertFalse(contacts.canAppendClip(editable: false, accessibilityAction: action))
            }
            contacts.began(1)
            XCTAssertTrue(contacts.canAppendClip(editable: true, accessibilityAction: false))
            contacts.ended(1)
        }
    }
}
