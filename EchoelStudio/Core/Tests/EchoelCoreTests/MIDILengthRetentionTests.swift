import XCTest
@testable import EchoelCore

final class MIDILengthRetentionTests: XCTestCase {
    let bar: Tick = 3_840

    func testRecoveryRechecksTheNeighbourAndNeverReappliesAnOldLength() throws {
        let track = Track(name: "Keys", kind: .instrument)
        var song = Project(tracks: [track])
        let id = ClipID(), other = ClipID(), neighbour = PlacementID()
        let late = Note(pitch: 65, start: 3 * bar, length: 240)
        try Command.createClip(track: track.id, id: id, name: "Take", length: 4 * bar).apply(to: &song)
        try Command.placeClip(track: track.id, id: PlacementID(), clip: id, start: 0).apply(to: &song)
        try Command.addNotes(id, [late]).apply(to: &song)
        try Command.setClipLength(id, length: bar).apply(to: &song)
        let savedMenu = try XCTUnwrap(song.tracks.first?.clips.first)
        try Command.createClip(track: track.id, id: other, name: "Next", length: bar).apply(to: &song)
        try Command.placeClip(track: track.id, id: neighbour, clip: other, start: 2 * bar).apply(to: &song)
        XCTAssertEqual(ClipLength.restoreHiddenMIDI(for: savedMenu, in: song), .failure(.runsIntoNextClip))
        for edit in try ClipLength.commands(for: id, bars: 2, repeating: false, in: song).get() {
            try edit.apply(to: &song)
        }
        song = try ProjectCodec.decode(ProjectCodec.encode(song))
        XCTAssertEqual(song.tracks.first?.clips.first?.retainedSourceLength, 4 * bar)
        try Command.movePlacement(track: track.id, neighbour, start: 6 * bar).apply(to: &song)
        for edit in try ClipLength.restoreHiddenMIDI(for: savedMenu, in: song).get() {
            try edit.apply(to: &song)
        }
        XCTAssertEqual(song.tracks.first?.clips.first?.notes, [late])
        try Command.setClipLength(id, length: 5 * bar).apply(to: &song)
        XCTAssertEqual(try ClipLength.restoreHiddenMIDI(for: savedMenu, in: song).get(), [])
    }

    func testClipEditorShortenReopenExtendRestoresNotesControlsAndPerNoteBend() throws {
        let track = Track(name: "Lead", kind: .instrument)
        var song = Project(tracks: [track])
        let clip = ClipID()
        try Command.createClip(track: track.id, id: clip, name: "Original", length: 4 * bar).apply(to: &song)
        try Command.placeClip(track: track.id, id: PlacementID(), clip: clip, start: 0).apply(to: &song)
        let crossing = Note(pitch: 60, start: 2 * bar - 240, length: 480,
                            pitchBends: [.init(offset: 0, value: 0x80000000), .init(offset: 300, value: 0xb0000000)])
        let late = Note(pitch: 72, start: 3 * bar, length: 960)
        let pedal = ControlChange(kind: .controller(number: 64), start: bar, value: 127)
        let bend = ControlChange(kind: .pitchBend, start: 3 * bar, value: 10_000)
        let release = ControlChange(kind: .controller(number: 64), start: 3 * bar, value: 0)
        try Command.addNotes(clip, [crossing, late]).apply(to: &song)
        try Command.setControls(clip, [pedal, bend, release]).apply(to: &song)
        let original = song
        for command in try ClipLength.commands(for: clip, bars: 2, repeating: false, in: song).get() {
            try command.apply(to: &song)
        }
        XCTAssertEqual(song.formatVersion, 8)
        let encoded = try ProjectCodec.encode(song)
        song = try ProjectCodec.decode(encoded)
        let shortened = try XCTUnwrap(song.tracks.first?.clips.first)
        XCTAssertEqual(shortened.notes, [crossing])
        XCTAssertEqual(shortened.controls, [pedal])
        let events = try XCTUnwrap(PlaybackPlan(compiling: song).tracks.first).events
        XCTAssertTrue(events.contains { $0.pitch == 60 && $0.tick == 2 * bar && $0.kind == .noteOff })
        XCTAssertTrue(events.contains { $0.tick == 2 * bar && $0.kind == .control(number: 64, value: 0) })
        XCTAssertFalse(events.contains { $0.pitch == 72 || $0.tick > 2 * bar })
        XCTAssertEqual(ClipLength.commands(for: clip, bars: 4, repeating: true, in: song),
                       .failure(.restoreHiddenMIDIFirst))
        for command in try ClipLength.restoreHiddenMIDI(for: shortened, in: song).get() {
            try command.apply(to: &song)
        }
        XCTAssertEqual(song, original)
        XCTAssertEqual(try ProjectCodec.encode(song), try ProjectCodec.encode(original))
        XCTAssertThrowsError(try ProjectCodec.decode(Data(String(decoding: encoded, as: UTF8.self)
            .replacingOccurrences(of: "\"formatVersion\" : 8", with: "\"formatVersion\" : 7").utf8)))
    }

    func testArrangeRightEdgeReopenAndExtendDoesNotChangeLinkedSlot() throws {
        let track = Track(name: "Lead", kind: .instrument)
        let clip = Clip(id: ClipID(), name: "Original", length: 4 * bar,
                        notes: [Note(pitch: 69, start: 3 * bar, length: 240)],
                        controls: [ControlChange(kind: .pitchBend, start: 3 * bar, value: 10_000)])
        let scene = Scene(name: "Keep Full")
        var heldTrack = track
        heldTrack.clips = [clip]
        heldTrack.slots = [SlotAssignment(scene: scene.id, clip: clip.id)]
        var song = Project(tracks: [heldTrack], scenes: [scene])
        let id = PlacementID()
        try Command.placeClip(track: track.id, id: id, clip: clip.id, start: bar).apply(to: &song)
        func trimEnd(_ delta: Tick, in song: inout Project) throws {
            let track = try XCTUnwrap(song.tracks.first)
            let place = try XCTUnwrap(track.placements.first)
            let commands = try XCTUnwrap(Arranging.trimmed(place, edge: .end, byTicks: delta, in: track,
                                                         project: song, snap: .off))
            for command in commands { try command.apply(to: &song) }
        }
        try trimEnd(-2 * bar, in: &song)
        song = try ProjectCodec.decode(ProjectCodec.encode(song))
        let lane = try XCTUnwrap(song.tracks.first)
        let place = try XCTUnwrap(lane.placements.first)
        XCTAssertNotEqual(place.clip, clip.id)
        XCTAssertEqual(lane.slots, heldTrack.slots)
        XCTAssertEqual(lane.clips.first { $0.id == clip.id }, clip)
        XCTAssertEqual(lane.clips.first { $0.id == place.clip }?.notes, [])
        XCTAssertFalse(song.arrangementHasEvents)
        XCTAssertNil(Arranging.trimmed(place, edge: .start, byTicks: 1, in: lane, project: song, snap: .off))
        XCTAssertThrowsError(try Command.splitPlacement(track: track.id, id, at: 2 * bar, head: ClipID(),
                                                       tail: ClipID(), placement: PlacementID()).apply(to: &song))
        try trimEnd(2 * bar, in: &song)
        let restored = try XCTUnwrap(song.tracks.first?.clips.first { $0.id == place.clip })
        XCTAssertEqual(restored.length, clip.length)
        XCTAssertEqual(restored.notes, clip.notes)
        XCTAssertEqual(restored.controls, clip.controls)
        XCTAssertTrue(song.arrangementHasEvents)
        XCTAssertEqual(song.formatVersion, Project.baselineFormatVersion)
    }
}
