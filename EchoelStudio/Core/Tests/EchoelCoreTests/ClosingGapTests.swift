import Foundation
import XCTest
@testable import EchoelCore

/// Taking a part out of a cut sequence and closing the gap: the parts after it move up by the
/// time it showed, as one step. Until now every later part had to be moved by hand.
final class ClosingGapTests: XCTestCase {
    private let take = MediaFile(name: "Take", path: "Media/take.mov", frameCount: 960_000, sampleRate: 48_000,
                                 kind: .video)
    private let loop = MediaFile(name: "Loop", path: "Media/loop.wav", frameCount: 480_000, sampleRate: 48_000)

    /// Twenty seconds of picture from tick 0, cut at every tick of `cuts`.
    private func sequence(cuts: [Tick], tempoChanges: [(Tick, Double)] = [])
        throws -> (Project, video: TrackID, parts: [RegionID]) {
        var project = Project(tempo: 120)
        let video = TrackID(), first = RegionID()
        for (tick, bpm) in tempoChanges { try Command.setTempoChange(at: tick, bpm: bpm).apply(to: &project) }
        try Command.addTrack(id: video, name: "Video 1", kind: .video, index: nil).apply(to: &project)
        try Command.addMedia(take).apply(to: &project)
        try Command.placeVideo(track: video, id: first, media: take.id, start: 0).apply(to: &project)
        var parts = [first]
        for tick in cuts {
            let piece = RegionID()
            try Command.splitRegion(track: video, try XCTUnwrap(parts.last), at: tick, newID: piece).apply(to: &project)
            parts.append(piece)
        }
        return (project, video, parts)
    }

    private func closing(_ id: RegionID, on video: TrackID, in project: Project) throws -> [Command]? {
        let track = try XCTUnwrap(project.track(video))
        let region = try XCTUnwrap(track.regions.first { $0.id == id })
        return Arranging.removedClosingGap(region, in: track, project: project)
    }

    private func applying(_ commands: [Command], to project: Project) throws -> Project {
        var changed = project
        for command in commands { try command.apply(to: &changed) }
        return changed
    }

    /// The song seconds the picture shows nothing between its first and its last frame.
    private func gaps(in project: Project) -> Double {
        let program = VideoPlan.program(of: project)
        return zip(program, program.dropFirst()).map { Swift.max(0, $1.songSeconds - $0.songEnd) }.reduce(0, +)
    }

    func testTheNextPartBeginsWhereTheRemovedOneBegan() throws {
        let (project, video, parts) = try sequence(cuts: [3_840, 7_680, 15_360])
        let before = try XCTUnwrap(project.track(video)).regions
        XCTAssertEqual(before.map(\.start), [0, 3_840, 7_680, 15_360])

        let commands = try XCTUnwrap(try closing(parts[1], on: video, in: project))
        let closed = try applying(commands, to: project)
        let after = try XCTUnwrap(closed.track(video)).regions
        XCTAssertEqual(after.map(\.id), [parts[0], parts[2], parts[3]])
        XCTAssertEqual(after.map(\.start), [0, 3_840, 11_520], "each later part moved up by the two seconds taken out")
        for kept in after {
            let was = try XCTUnwrap(before.first { $0.id == kept.id })
            XCTAssertEqual(kept.offset, was.offset)
            XCTAssertEqual(kept.length, was.length, "a part shows the stretch of its file it showed")
        }
        XCTAssertEqual(gaps(in: closed), 0, accuracy: 1e-4)
        XCTAssertEqual(VideoPlan.programEnd(of: closed), VideoPlan.programEnd(of: project) - 2, accuracy: 1e-4)
        XCTAssertNoThrow(try closed.validate())
    }

    /// A pause that was in the picture stays as long as it was: only the removed part's own time
    /// is taken out.
    func testAGapThatWasThereStaysAsLongAsItWas() throws {
        var (project, video, parts) = try sequence(cuts: [3_840, 7_680])
        // The last part two bars later than it was cut: four seconds of black before it.
        try Command.moveRegion(track: video, parts[2], start: 15_360).apply(to: &project)
        let commands = try XCTUnwrap(try closing(parts[0], on: video, in: project))
        let closed = try applying(commands, to: project)
        XCTAssertEqual(try XCTUnwrap(closed.track(video)).regions.map(\.start), [0, 11_520])
        XCTAssertEqual(gaps(in: closed), gaps(in: project), accuracy: 1e-4)
        XCTAssertEqual(gaps(in: closed), 4, accuracy: 1e-4)
    }

    /// A video part runs at the speed of its file: the same part is more or fewer ticks long
    /// wherever the tempo differs. Each later part is laid by the clock, never by a tick count.
    func testThePartsStayTogetherOverTempoChanges() throws {
        let cuts: [Tick] = [1_920, 3_840, 5_760, 7_680, 9_600, 11_520, 13_440, 15_360]
        let (project, video, parts) = try sequence(cuts: cuts, tempoChanges: [(4_800, 87), (8_640, 141.5), (12_480, 63)])
        XCTAssertEqual(gaps(in: project), 0, accuracy: 1e-4)
        let map = project.tempoMap
        let starts = try XCTUnwrap(project.track(video)).regions.map { map.seconds(at: $0.start) }
        for index in parts.indices {
            let commands = try XCTUnwrap(try closing(parts[index], on: video, in: project), "part \(index)")
            let closed = try applying(commands, to: project)
            let after = try XCTUnwrap(closed.track(video)).regions
            XCTAssertEqual(after.count, parts.count - 1)
            XCTAssertEqual(gaps(in: closed), 0, accuracy: 1e-3, "no gap after part \(index) went")
            // Each part after the removed one is seen earlier by exactly its length, to the tick.
            let taken = (index + 1 < starts.count ? starts[index + 1] : VideoPlan.programEnd(of: project)) - starts[index]
            for (old, region) in zip(parts.indices.filter { $0 != index }, after) {
                let expected = old < index ? starts[old] : starts[old] - taken
                XCTAssertEqual(map.seconds(at: region.start), expected, accuracy: 0.002, "part \(old) after part \(index) went")
            }
            XCTAssertNoThrow(try closed.validate())
        }
    }

    func testNothingElseInTheSongMoves() throws {
        var (project, video, parts) = try sequence(cuts: [3_840, 7_680])
        let second = TrackID(), audio = TrackID()
        try Command.addTrack(id: second, name: "Video 2", kind: .video, index: nil).apply(to: &project)
        try Command.addTrack(id: audio, name: "Audio", kind: .audio, index: nil).apply(to: &project)
        try Command.addMedia(loop).apply(to: &project)
        try Command.placeVideo(track: second, id: RegionID(), media: take.id, start: 7_680).apply(to: &project)
        try Command.placeAudio(track: audio, id: RegionID(), media: loop.id, start: 7_680).apply(to: &project)
        try Command.addMarker(at: 7_680, name: "Drop").apply(to: &project)

        let commands = try XCTUnwrap(try closing(parts[1], on: video, in: project))
        var closed = try applying(commands, to: project)
        let index = try XCTUnwrap(closed.tracks.firstIndex { $0.id == video })
        XCTAssertEqual(closed.tracks[index].regions.map(\.id), [parts[0], parts[2]])
        XCTAssertEqual(closed.tracks[index].regions[0], try XCTUnwrap(project.track(video)).regions[0], "the part before stays")
        // With the one track put back as it was, the two songs are the same song.
        closed.tracks[index] = try XCTUnwrap(project.track(video))
        XCTAssertEqual(closed, project)
    }

    func testTheLastPartIsSimplyRemoved() throws {
        let (project, video, parts) = try sequence(cuts: [3_840, 7_680])
        let commands = try XCTUnwrap(try closing(parts[2], on: video, in: project))
        XCTAssertEqual(commands.count, 1)
        guard case let .removeRegion(track, id) = try XCTUnwrap(commands.first) else { return XCTFail("one removal") }
        XCTAssertEqual(track, video)
        XCTAssertEqual(id, parts[2])
    }

    /// Two parts on top of each other have no single gap to close; the plain removal is the
    /// honest offer there. Audio parts are left to their own slice: a take folder moves with them.
    func testThereIsNoOfferWhereClosingHasNoClearMeaning() throws {
        var (project, video, parts) = try sequence(cuts: [3_840, 7_680])
        let audio = TrackID(), sound = RegionID(), over = RegionID()
        try Command.addTrack(id: audio, name: "Audio", kind: .audio, index: nil).apply(to: &project)
        try Command.addMedia(loop).apply(to: &project)
        try Command.placeAudio(track: audio, id: sound, media: loop.id, start: 0).apply(to: &project)
        let heard = try XCTUnwrap(project.track(audio))
        XCTAssertNil(Arranging.removedClosingGap(heard.regions[0], in: heard, project: project), "an audio track")

        let shown = try XCTUnwrap(project.track(video))
        XCTAssertNil(Arranging.removedClosingGap(shown.regions[0], in: heard, project: project), "not a part of that track")

        // Another part begins while the middle one shows.
        try Command.placeVideo(track: video, id: over, media: take.id, start: 5_000).apply(to: &project)
        XCTAssertNil(try closing(parts[1], on: video, in: project))
        XCTAssertNotNil(try closing(parts[2], on: video, in: project), "the part after both is not in the way")
    }

    func testRemovingAndClosingIsOneUndoStep() async throws {
        let (project, video, parts) = try sequence(cuts: [3_840, 7_680, 11_520, 15_360])
        let commands = try XCTUnwrap(try closing(parts[1], on: video, in: project))
        XCTAssertEqual(commands.count, 4, "one removal and three moves")
        try await MainActor.run {
            let store = ProjectStore(project: project)
            try store.perform(commands, title: "Delete and Close Gap")
            XCTAssertEqual(store.project.track(video)?.regions.map(\.start), [0, 3_840, 7_680, 11_520])
            XCTAssertEqual(store.undoTitle, "Delete and Close Gap")
            store.undo()
            XCTAssertEqual(store.project, project)
            XCTAssertFalse(store.canUndo)
        }
    }
}
