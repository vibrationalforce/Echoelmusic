import XCTest
@testable import EchoelCore

final class CommandErrorSentenceTests: XCTestCase {
    /// A refused edit is said in one sentence: a reason that reads alone as it is, one written
    /// against a parameter as "does not fit", a missing part as gone.
    func testARefusedEditIsSaidInOneSentence() {
        XCTAssertEqual(CommandError.invalidValue(parameter: "clip", reason: "an audio clip has no notes").sentence,
                       "Not done: an audio clip has no notes.")
        XCTAssertEqual(CommandError.invalidValue(parameter: "name", reason: "must not be empty").sentence,
                       "Not done: that does not fit here.")
        XCTAssertEqual(CommandError.invalidValue(parameter: "channel", reason: "0…14").sentence,
                       "Not done: that does not fit here.")
        XCTAssertEqual(CommandError.invalidValue(parameter: "name", reason: "  ").sentence,
                       "Not done: that does not fit here.")
        XCTAssertEqual(CommandError.unknownClip(ClipID()).sentence, "Not done: that part of the song is no longer there.")
        XCTAssertEqual(CommandError.duplicateID("x").sentence, "Not done: that is already in the song.")
    }

    /// A reason of two sentences ends in a full stop of its own. The line still ends in one.
    func testARefusalEndsInOneFullStop() {
        XCTAssertEqual(CommandError.invalidValue(parameter: "start", reason: "another take is selected there. Choose a free stretch.").sentence,
                       "Not done: another take is selected there. Choose a free stretch.")
        XCTAssertEqual(CommandError.invalidValue(parameter: "start", reason: ".").sentence, "Not done: that does not fit here.")
    }

    /// A cut that would not fall inside the clip or the region is refused with that reason. The
    /// status line can only say why when the reason reads as a clause of its own.
    func testARefusedSplitSaysThatTheCutIsNotInside() throws {
        var project = Project(tempo: 120)
        let keys = TrackID(), audio = TrackID(), clip = ClipID(), placed = PlacementID(), sound = RegionID()
        let loop = MediaFile(name: "Loop", path: "Media/loop.wav", frameCount: 96_000, sampleRate: 48_000)
        try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.addTrack(id: audio, name: "Audio", kind: .audio, index: nil).apply(to: &project)
        try Command.createClip(track: keys, id: clip, name: "Riff", length: 3_840).apply(to: &project)
        try Command.placeClip(track: keys, id: placed, clip: clip, start: 3_840).apply(to: &project)
        try Command.addMedia(loop).apply(to: &project)
        try Command.placeAudio(track: audio, id: sound, media: loop.id, start: 3_840).apply(to: &project)

        // The clip and the two seconds of sound both run from tick 3 840 to 7 680.
        for tick: Tick in [0, 3_840, 7_680, 9_600] {
            let cuts: [(Command, String)] = [
                (.splitPlacement(track: keys, placed, at: tick, head: ClipID(), tail: ClipID(), placement: PlacementID()),
                 "Not done: the cut does not fall inside the clip."),
                (.splitRegion(track: audio, sound, at: tick, newID: RegionID()),
                 "Not done: the cut does not fall inside the region."),
            ]
            for (cut, sentence) in cuts {
                var scratch = project
                XCTAssertThrowsError(try cut.apply(to: &scratch), "tick \(tick)") { error in
                    XCTAssertEqual((error as? CommandError)?.sentence, sentence, "tick \(tick)")
                }
                XCTAssertEqual(scratch, project, "a refused cut leaves the song as it was")
            }
        }
        // Inside, both are taken.
        var cut = project
        XCTAssertNoThrow(try Command.splitPlacement(track: keys, placed, at: 5_760, head: ClipID(), tail: ClipID(),
                                                    placement: PlacementID()).apply(to: &cut))
        XCTAssertNoThrow(try Command.splitRegion(track: audio, sound, at: 5_760, newID: RegionID()).apply(to: &cut))
    }
}
