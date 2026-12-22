import XCTest
@testable import EchoelCore

final class ArrangementBridgeTests: XCTestCase {
    @MainActor
    func testMixedMeterBridgeIsEditableSavedAndUndoneAsOneStep() async throws {
        let store = ProjectStore()
        let texture = TrackID(), kick = TrackID(), clip = ClipID()
        try store.perform(.addTrack(id: texture, name: "Texture", kind: .audio, index: nil))
        try store.perform(.addTrack(id: kick, name: "Kick", kind: .instrument, index: nil))
        try store.perform(.createClip(track: kick, id: clip, name: "Pulse", length: 3_840))
        try store.perform(.addNotes(clip, [Note(pitch: 36, velocity: 100, start: 0, length: 480)]))
        try store.perform(.placeClip(track: kick, id: PlacementID(), clip: clip, start: 3_840))
        try store.perform(.setVolume(.track(texture), db: -6))
        try store.perform(.setTimeSignatureChange(at: 7_680, TimeSignature(7, 8)))
        try store.perform(.setAutomation(.volume(kick), points: [AutomationPoint(tick: 0, value: -2)]))
        let before = store.project
        let priorSteps = store.undoStack.count
        let cue: Tick = 4_500
        let change = try ArrangementBridge.command(in: before, track: texture, cue: cue,
                                                   bars: 2, style: .pullback)
        try store.perform([change], title: "Arrangement Transition")
        XCTAssertEqual(store.undoStack.count, priorSteps + 1)
        XCTAssertEqual(store.project.tracks, before.tracks)
        XCTAssertEqual(store.project.automation(for: .volume(kick)), before.automation(for: .volume(kick)))
        let lane = try XCTUnwrap(store.project.automation(for: .volume(texture)))
        XCTAssertEqual(lane.points.map(\.tick), [3_840, 3_960, 10_980, 11_040])
        XCTAssertEqual(lane.points.map(\.value), [-6, -30, -30, -6])
        XCTAssertEqual(lane.value(atPosition: 3_839.5), -6)
        XCTAssertEqual(lane.value(at: 7_680), -30)
        XCTAssertEqual(lane.value(atPosition: 11_040.5), -6)
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(store.project)), store.project)
        store.undo()
        XCTAssertEqual(store.project, before)
        store.redo()
        XCTAssertEqual(store.project.automation(for: .volume(texture)), lane)
    }

    func testGradualFadePreservesExistingBentSegmentsAndCanAddASecondBridge() throws {
        var song = Project()
        let track = TrackID()
        try Command.addTrack(id: track, name: "Pad", kind: .instrument, index: nil).apply(to: &song)
        let address = ParameterAddress.volume(track)
        let prior = AutomationLane(target: address, points: [
            AutomationPoint(tick: 0, value: -8, curve: 0.8),
            AutomationPoint(tick: 3_840, value: -4),
            AutomationPoint(tick: 7_680, value: -4, curve: -0.5),
            AutomationPoint(tick: 11_520, value: -2)
        ])
        try Command.setAutomation(address, points: prior.points).apply(to: &song)
        try ArrangementBridge.command(in: song, track: track, cue: 3_840, bars: 1,
                                      style: .fadeAndReturn).apply(to: &song)
        let lane = try XCTUnwrap(song.automation(for: address))
        XCTAssertEqual(lane.points.map(\.value), [-8, -4, -16, -4, -2])
        for tick in [0.0, 3812.5, 3_840, 7_680, 7_680.25, 9_013.5, 11_520] {
            XCTAssertEqual(lane.value(atPosition: tick), prior.value(atPosition: tick))
        }
        let middle = try XCTUnwrap(lane.value(atPosition: 5_700))
        XCTAssertEqual(middle, -10, accuracy: 1e-12)
        try ArrangementBridge.command(in: song, track: track, cue: 15_360, bars: 1,
                                      style: .pullback).apply(to: &song)
        let second = try XCTUnwrap(song.automation(for: address))
        XCTAssertEqual(second.value(atPosition: 9_013.5), prior.value(atPosition: 9_013.5))
        XCTAssertEqual(second.value(at: 16_000), -26)
        XCTAssertEqual(second.value(at: 19_200), -2)
    }

    @MainActor
    func testExistingMovementAndLimitsDoNotMutateTheSong() async throws {
        let store = ProjectStore()
        let track = TrackID()
        try store.perform(.addTrack(id: track, name: "Pad", kind: .audio, index: nil))
        let address = ParameterAddress.volume(track)
        // No interior points, but the transition would still overwrite a moving segment.
        try store.perform(.setAutomation(address, points: [.init(tick: 0, value: -6), .init(tick: 11_520, value: -2)]))
        let before = store.project
        let steps = store.undoStack.count
        XCTAssertThrowsError(try ArrangementBridge.command(in: before, track: track, cue: 3_840,
                                                            bars: 1, style: .pullback)) {
            XCTAssertEqual($0 as? ArrangementBridge.Rejection, .existingMovement)
        }
        XCTAssertThrowsError(try ArrangementBridge.command(in: before, track: TrackID(), cue: 3_840,
                                                            bars: 1, style: .pullback)) {
            XCTAssertEqual($0 as? ArrangementBridge.Rejection, .invalidTrack)
        }
        XCTAssertThrowsError(try ArrangementBridge.span(in: before.meterMap, cue: Tick.max, bars: 2)) {
            XCTAssertEqual($0 as? ArrangementBridge.Rejection, .invalidSpan)
        }
        XCTAssertEqual(store.project, before)
        XCTAssertEqual(store.undoStack.count, steps)
        try store.perform(.setAutomation(address, points: [.init(tick: 0, value: MixerStrip.volumeRange.lowerBound)]))
        XCTAssertThrowsError(try ArrangementBridge.command(in: store.project, track: track, cue: 0,
                                                            bars: 1, style: .pullback)) {
            XCTAssertEqual($0 as? ArrangementBridge.Rejection, .noHeadroom)
        }
    }
}
