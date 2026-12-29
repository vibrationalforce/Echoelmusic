import Foundation
import XCTest
@testable import EchoelCore

/// A cut at the playhead for the parts of audio and video tracks, asked of the core as it has been
/// for clips (`Arranging.split`): the line the magnet picks, and nil when there is nothing to cut
/// there, so a view can say so before the musician asks.
final class PartCutTests: XCTestCase {
    private let take = MediaFile(name: "Take", path: "Media/take.mov", frameCount: 480_000, sampleRate: 48_000,
                                 kind: .video)
    private let loop = MediaFile(name: "Loop", path: "Media/loop.wav", frameCount: 480_000, sampleRate: 48_000)

    /// Ten seconds of picture and ten of sound from bar 2 (tick 3 840). At 120 BPM both end five
    /// bars later, at tick 23 040.
    private func song() throws -> (Project, video: TrackID, audio: TrackID, shot: RegionID, sound: RegionID) {
        var project = Project(tempo: 120)
        let video = TrackID(), audio = TrackID(), shot = RegionID(), sound = RegionID()
        try Command.addTrack(id: video, name: "Video 1", kind: .video, index: nil).apply(to: &project)
        try Command.addTrack(id: audio, name: "Audio", kind: .audio, index: nil).apply(to: &project)
        try Command.addMedia(take).apply(to: &project)
        try Command.addMedia(loop).apply(to: &project)
        try Command.placeVideo(track: video, id: shot, media: take.id, start: 3_840).apply(to: &project)
        try Command.placeAudio(track: audio, id: sound, media: loop.id, start: 3_840).apply(to: &project)
        return (project, video, audio, shot, sound)
    }

    private func part(_ id: RegionID, on track: TrackID, in project: Project) throws -> (AudioRegion, Track) {
        let held = try XCTUnwrap(project.track(track))
        return (try XCTUnwrap(held.regions.first { $0.id == id }), held)
    }

    private func applying(_ commands: [Command], to project: Project) throws -> Project {
        var changed = project
        for command in commands { try command.apply(to: &changed) }
        return changed
    }

    /// The second of the file the song's picture shows at `tick`, nil where it shows none.
    private func fileSecond(at tick: Tick, in project: Project) -> Double? {
        VideoPlan.shot(in: project, atSeconds: project.tempoMap.seconds(at: tick))?.fileSeconds
    }

    func testTheCutLiesOnTheMagnetsLineNearestThePlayhead() throws {
        let (project, video, _, shot, _) = try song()
        let (region, track) = try part(shot, on: video, in: project)
        // The playhead at tick 8 200: the nearest bar line is 7 680, the nearest beat 8 640.
        for (snap, line) in [(SnapGrid.bar, Tick(7_680)), (.beat, 8_640), (.off, 8_200)] {
            let command = try XCTUnwrap(Arranging.split(region, in: track, at: 8_200, project: project, snap: snap))
            guard case let .splitRegion(onTrack, id, at, _) = command else { return XCTFail("a cut is one split") }
            XCTAssertEqual(onTrack, video)
            XCTAssertEqual(id, shot)
            XCTAssertEqual(at, line, "magnet \(snap.rawValue)")
            let cut = try applying([command], to: project)
            let pieces = try XCTUnwrap(cut.track(video)).regions
            XCTAssertEqual(pieces.map(\.start), [3_840, line])
            XCTAssertEqual(pieces.map(\.length).reduce(0, +), take.frameCount, "nothing of the file is lost")
            XCTAssertEqual(pieces[1].offset, pieces[0].length, "the second part goes on where the first stops")
            XCTAssertNoThrow(try cut.validate())
        }
    }

    /// Nil exactly where the command would refuse, so a greyed-out button and a refused cut can
    /// never disagree: on and outside the part's edges, and for both kinds of part.
    func testThereIsACutExactlyWhereTheCommandTakesOne() throws {
        let (project, video, audio, shot, sound) = try song()
        let ticks: [Tick] = [0, 3_838, 3_839, 3_840, 3_841, 3_842, 7_680, 12_345, 23_038, 23_039, 23_040, 23_041, 30_000]
        for (id, on) in [(shot, video), (sound, audio)] {
            let (region, track) = try part(id, on: on, in: project)
            for tick in ticks {
                let offered = Arranging.split(region, in: track, at: tick, project: project, snap: .off)
                var scratch = project
                let taken = (try? Command.splitRegion(track: on, id, at: tick, newID: RegionID()).apply(to: &scratch)) != nil
                XCTAssertEqual(offered != nil, taken, "tick \(tick) on a \(track.kind) track")
            }
            XCTAssertNotNil(Arranging.split(region, in: track, at: 12_345, project: project, snap: .off))
            XCTAssertNil(Arranging.split(region, in: track, at: 3_900, project: project, snap: .bar),
                         "the nearest bar line is the part's own start")
        }
        let (region, _) = try part(shot, on: video, in: project)
        let other = try XCTUnwrap(project.track(audio))
        XCTAssertNil(Arranging.split(region, in: other, at: 12_345, project: project, snap: .off), "not a part of that track")
    }

    func testBothHalvesOfACutVideoPartKeepItsColour() throws {
        var (project, video, _, shot, _) = try song()
        let look = ColorGrade(exposure: 0.4, contrast: 1.2, saturation: 0.7, temperature: 0.3, tint: -0.2)
        try Command.setRegionGrade(track: video, shot, grade: look).apply(to: &project)
        let (region, track) = try part(shot, on: video, in: project)
        let command = try XCTUnwrap(Arranging.split(region, in: track, at: 11_520, project: project, snap: .bar))
        let cut = try applying([command], to: project)
        XCTAssertEqual(try XCTUnwrap(cut.track(video)).regions.map(\.grade), [look, look])
    }

    /// "Trim Start to Playhead": what lies before the line goes, and the picture that stays is
    /// seen at the same moment of the song as before.
    func testTrimmingTheStartToThePlayheadLeavesTheRestWhereItWas() throws {
        let (project, video, _, shot, _) = try song()
        let (region, track) = try part(shot, on: video, in: project)
        let commands = try XCTUnwrap(Arranging.trimmed(region, edge: .start, to: 8_200, in: track, project: project, snap: .bar))
        let cut = try applying(commands, to: project)
        let kept = try XCTUnwrap(cut.track(video)).regions
        XCTAssertEqual(kept.map(\.id), [shot], "the part is shortened, not cut in two")
        XCTAssertEqual(kept[0].start, 7_680)
        XCTAssertEqual(kept[0].offset, 96_000, "two bars at 120 BPM are four seconds of the file")
        XCTAssertEqual(kept[0].length, take.frameCount - 96_000)
        XCTAssertNil(fileSecond(at: 5_000, in: cut), "no picture before the line")
        for tick: Tick in [7_680, 9_600, 23_000] {
            let before = try XCTUnwrap(fileSecond(at: tick, in: project))
            XCTAssertEqual(try XCTUnwrap(fileSecond(at: tick, in: cut)), before, accuracy: 1e-9, "tick \(tick)")
        }
        XCTAssertNoThrow(try cut.validate())
    }

    /// "Trim End to Playhead": what lies after the line goes.
    func testTrimmingTheEndToThePlayheadLeavesTheStartWhereItWas() throws {
        let (project, video, _, shot, _) = try song()
        let (region, track) = try part(shot, on: video, in: project)
        let commands = try XCTUnwrap(Arranging.trimmed(region, edge: .end, to: 8_200, in: track, project: project, snap: .bar))
        let cut = try applying(commands, to: project)
        let kept = try XCTUnwrap(cut.track(video)).regions
        XCTAssertEqual(kept.map(\.id), [shot])
        XCTAssertEqual(kept[0].start, 3_840)
        XCTAssertEqual(kept[0].offset, 0)
        XCTAssertEqual(kept[0].length, 96_000)
        XCTAssertEqual(Arranging.end(of: kept[0], in: cut), 7_680)
        XCTAssertNil(fileSecond(at: 7_680, in: cut), "no picture from the line on")
        for tick: Tick in [3_840, 5_000, 7_600] {
            let before = try XCTUnwrap(fileSecond(at: tick, in: project))
            XCTAssertEqual(try XCTUnwrap(fileSecond(at: tick, in: cut)), before, accuracy: 1e-9, "tick \(tick)")
        }
    }

    /// The playhead has to be inside the part: a trim to it never makes a part longer.
    func testAPlayheadOutsideThePartTrimsNothing() throws {
        let (project, video, audio, shot, sound) = try song()
        for (id, on) in [(shot, video), (sound, audio)] {
            let (region, track) = try part(id, on: on, in: project)
            for edge in [Arranging.Edge.start, .end] {
                for tick: Tick in [0, 3_840, 23_040, 30_000] {
                    XCTAssertNil(Arranging.trimmed(region, edge: edge, to: tick, in: track, project: project, snap: .off),
                                 "tick \(tick)")
                }
                XCTAssertNil(Arranging.trimmed(region, edge: edge, to: 3_900, in: track, project: project, snap: .bar),
                             "the nearest bar line is the part's own start")
                XCTAssertNotNil(Arranging.trimmed(region, edge: edge, to: 12_345, in: track, project: project, snap: .off))
            }
        }
    }

    /// A part cut shorter than its file grows again under a drag. Under a trim to the playhead it
    /// never does: outside the part there is no offer, whatever the file still holds beyond it.
    func testATrimToThePlayheadNeverGivesBackWhatWasCutAway() throws {
        let (project, video, audio, shot, sound) = try song()
        for (id, on) in [(shot, video), (sound, audio)] {
            let (whole, track) = try part(id, on: on, in: project)
            // Seconds 4 to 6 of the file remain: there is file left beyond both edges.
            let fromFour = try XCTUnwrap(Arranging.trimmed(whole, edge: .start, to: 11_520, in: track, project: project,
                                                           snap: .off))
            var short = try applying(fromFour, to: project)
            let (later, heldLater) = try part(id, on: on, in: short)
            let toSix = try XCTUnwrap(Arranging.trimmed(later, edge: .end, to: 15_360, in: heldLater, project: short,
                                                        snap: .off))
            short = try applying(toSix, to: short)
            let (region, held) = try part(id, on: on, in: short)
            XCTAssertEqual(region.start, 11_520)
            XCTAssertEqual(region.offset, 192_000)
            XCTAssertEqual(region.length, 96_000)
            for tick: Tick in [3_840, 7_680, 11_520, 15_360, 19_200, 23_040] {
                for edge in [Arranging.Edge.start, .end] {
                    XCTAssertNil(Arranging.trimmed(region, edge: edge, to: tick, in: held, project: short, snap: .off),
                                 "\(edge) to tick \(tick)")
                }
            }
        }
    }

    /// A video part runs at the speed of its file, so its length in ticks depends on the tempo
    /// under it. The cut and both trims hold over a tempo change as well.
    func testCutAndTrimHoldOverATempoChange() throws {
        var (project, video, _, shot, _) = try song()
        try Command.setTempoChange(at: 7_680, bpm: 90).apply(to: &project)
        let (region, track) = try part(shot, on: video, in: project)
        let line: Tick = 11_520
        let whole = VideoPlan.program(of: project)
        XCTAssertEqual(whole.count, 1)

        let split = try XCTUnwrap(Arranging.split(region, in: track, at: line, project: project, snap: .bar))
        let halves = VideoPlan.program(of: try applying([split], to: project))
        XCTAssertEqual(halves.count, 2)
        XCTAssertEqual(halves[0].songSeconds, whole[0].songSeconds, accuracy: 1e-9)
        XCTAssertEqual(halves[1].songEnd, whole[0].songEnd, accuracy: 1e-9)
        XCTAssertEqual(halves[1].songSeconds, halves[0].songEnd, accuracy: 1.0 / 48_000, "no gap at the cut")
        XCTAssertEqual(halves[1].fileSeconds, halves[0].fileSeconds + halves[0].duration, accuracy: 1e-9,
                       "the file goes on unbroken")

        for edge in [Arranging.Edge.start, .end] {
            let commands = try XCTUnwrap(Arranging.trimmed(region, edge: edge, to: line, in: track, project: project, snap: .bar))
            let cut = try applying(commands, to: project)
            let stays: Tick = edge == .start ? 15_000 : 6_000
            let goes: Tick = edge == .start ? 6_000 : 15_000
            XCTAssertNil(fileSecond(at: goes, in: cut))
            XCTAssertEqual(try XCTUnwrap(fileSecond(at: stays, in: cut)), try XCTUnwrap(fileSecond(at: stays, in: project)),
                           accuracy: 1.0 / 48_000, "the picture that stays is seen when it was")
        }
    }

    /// A take in a folder keeps the stretch its comp chose when its start is trimmed, as a drag
    /// on its edge does: what is left of the choice is heard where it was, and what the trim took
    /// from the take falls silent. The other take does not come in for it.
    func testTrimmingATakesStartToThePlayheadKeepsItsComp() throws {
        var (project, _, audio, _, sound) = try song()
        let second = RegionID(), folder = TakeGroupID()
        try Command.placeAudio(track: audio, id: second, media: loop.id, start: 3_840).apply(to: &project)
        try Command.foldTake(track: audio, take: second.rawValue, group: folder).apply(to: &project)
        // The first take from the second beat of bar 2 to bar 4, the second take around it.
        try Command.compTake(track: audio, group: folder, take: sound.rawValue, start: 4_800, end: 11_520).apply(to: &project)
        /// Which take is heard at the middle of each beat from bar 2 to bar 5.
        func heard(in project: Project) throws -> [String] {
            let track = try XCTUnwrap(project.track(audio))
            let played = track.playedRegions(in: project)
            return stride(from: Tick(4_320), to: 15_360, by: 960).map { tick in
                played.filter { $0.start <= tick && tick < Arranging.end(of: $0, in: project) ?? 0 }
                    .map { $0.id == sound ? "first" : $0.id == second ? "second" : "?" }.joined(separator: "+")
            }
        }
        XCTAssertEqual(try heard(in: project), ["second"] + Array(repeating: "first", count: 7) + Array(repeating: "second", count: 4))

        let (region, track) = try part(sound, on: audio, in: project)
        let commands = try XCTUnwrap(Arranging.trimmed(region, edge: .start, to: 7_680, in: track, project: project, snap: .bar))
        XCTAssertTrue(commands.contains { if case .trimRegionStart = $0 { true } else { false } })
        let trimmed = try applying(commands, to: project)
        XCTAssertNoThrow(try trimmed.validate())
        XCTAssertEqual(try heard(in: trimmed), ["second"] + Array(repeating: "", count: 3) + Array(repeating: "first", count: 4)
                       + Array(repeating: "second", count: 4), "three beats are cut from the first take, and nothing else changes")
    }

    func testACutAndATrimAreOneUndoStepEach() async throws {
        let (project, video, _, shot, _) = try song()
        let (region, track) = try part(shot, on: video, in: project)
        let split = try XCTUnwrap(Arranging.split(region, in: track, at: 8_200, project: project, snap: .bar))
        let trim = try XCTUnwrap(Arranging.trimmed(region, edge: .start, to: 8_200, in: track, project: project, snap: .bar))
        try await MainActor.run {
            let store = ProjectStore(project: project)
            try store.perform(split)
            XCTAssertEqual(store.project.track(video)?.regions.count, 2)
            store.undo()
            XCTAssertEqual(store.project, project)
            try store.perform(trim, title: "Trim Start to Playhead")
            XCTAssertEqual(store.undoTitle, "Trim Start to Playhead")
            XCTAssertNotEqual(store.project, project)
            store.undo()
            XCTAssertEqual(store.project, project)
            XCTAssertFalse(store.canUndo)
        }
    }
}
