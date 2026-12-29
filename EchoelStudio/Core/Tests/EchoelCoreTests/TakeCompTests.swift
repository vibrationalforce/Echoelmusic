import Foundation
import XCTest
@testable import EchoelCore

/// Recovery 4: takes of one track stacked as lanes of a folder, and the comp — which take sounds
/// where — kept as a list of stretches. The takes themselves are never touched.
final class TakeCompTests: XCTestCase {
    /// Two seconds at 48 kHz: one 4/4 bar at 120 BPM, 25 frames per tick.
    private let first = MediaFile(name: "Take 1", path: "Media/take1.wav", frameCount: 96_000, sampleRate: 48_000)
    private let second = MediaFile(name: "Take 2", path: "Media/take2.wav", frameCount: 96_000, sampleRate: 48_000)

    private struct Song {
        var project: Project
        var track: TrackID
        var a: RegionID
        var b: RegionID
    }

    /// Two takes recorded over the same bar, the second folded with the first as recording does.
    private func song(foldAs group: TakeGroupID = TakeGroupID()) throws -> Song {
        var p = Project(tempo: 120)
        let track = TrackID(), a = RegionID(), b = RegionID()
        try Command.addTrack(id: track, name: "Vocal", kind: .audio, index: nil).apply(to: &p)
        try Command.addMedia(first).apply(to: &p)
        try Command.addMedia(second).apply(to: &p)
        try Command.placeAudio(track: track, id: a, media: first.id, start: 0).apply(to: &p)
        try Command.placeAudio(track: track, id: b, media: second.id, start: 0).apply(to: &p)
        try Command.foldTake(track: track, take: b.rawValue, group: group).apply(to: &p)
        return Song(project: p, track: track, a: a, b: b)
    }

    func testANewTakeFoldsWithWhatItOverlapsAndSoundsOverItsSpan() throws {
        let group = TakeGroupID()
        let s = try song(foldAs: group)
        let folder = try XCTUnwrap(s.project.track(s.track)?.takeGroups.first)
        XCTAssertEqual(folder.id, group)
        XCTAssertEqual(folder.takes, [s.a.rawValue, s.b.rawValue], "oldest first; the new take is the last lane")
        XCTAssertEqual(folder.comp, [CompSegment(start: 0, end: 3_840, take: s.b.rawValue)])
        XCTAssertEqual(s.project.track(s.track)?.regions.count, 2, "both takes stay as recorded")
    }

    func testATakeOverNothingStaysAPlainRegion() throws {
        var p = Project(tempo: 120)
        let track = TrackID(), a = RegionID(), b = RegionID()
        try Command.addTrack(id: track, name: "Vocal", kind: .audio, index: nil).apply(to: &p)
        try Command.addMedia(first).apply(to: &p)
        try Command.addMedia(second).apply(to: &p)
        try Command.placeAudio(track: track, id: a, media: first.id, start: 0).apply(to: &p)
        try Command.placeAudio(track: track, id: b, media: second.id, start: 3_840).apply(to: &p)
        let before = p
        try Command.foldTake(track: track, take: b.rawValue, group: TakeGroupID()).apply(to: &p)
        XCTAssertEqual(p, before, "a take that overlaps nothing changes nothing")
        XCTAssertEqual(p.track(track)?.playedRegions(in: p), p.track(track)?.regions)
    }

    func testAThirdTakeJoinsTheFolderAndOlderTakesOnlyFillGaps() throws {
        var s = try song()
        let c = RegionID()
        let third = MediaFile(name: "Take 3", path: "Media/take3.wav", frameCount: 48_000, sampleRate: 48_000)
        try Command.addMedia(third).apply(to: &s.project)
        try Command.placeAudio(track: s.track, id: c, media: third.id, start: 1_920).apply(to: &s.project)
        try Command.foldTake(track: s.track, take: c.rawValue, group: TakeGroupID()).apply(to: &s.project)
        let groups = try XCTUnwrap(s.project.track(s.track)?.takeGroups)
        XCTAssertEqual(groups.count, 1, "joins the folder it overlaps, no second folder")
        XCTAssertEqual(groups[0].takes, [s.a.rawValue, s.b.rawValue, c.rawValue])
        XCTAssertEqual(groups[0].comp, [CompSegment(start: 0, end: 1_920, take: s.b.rawValue),
                                        CompSegment(start: 1_920, end: 3_840, take: c.rawValue)])
        var folders = [TakeGroup(takes: [s.a.rawValue, s.b.rawValue], comp: [CompSegment(start: 100, end: 200, take: s.b.rawValue)])]
        folders.fill(s.a.rawValue, in: 0, over: [0..<300], beside: folders.map(\.comp))
        XCTAssertEqual(folders[0].comp,
                       [CompSegment(start: 0, end: 100, take: s.a.rawValue), CompSegment(start: 100, end: 200, take: s.b.rawValue),
                        CompSegment(start: 200, end: 300, take: s.a.rawValue)])
    }

    func testChoosingATakePaintsItsStretchAndIsValidatedAtTheDoor() throws {
        var s = try song()
        let group = try XCTUnwrap(s.project.track(s.track)?.takeGroups.first?.id)
        try Command.compTake(track: s.track, group: group, take: s.a.rawValue, start: 960, end: 1_920).apply(to: &s.project)
        XCTAssertEqual(s.project.track(s.track)?.takeGroups.first?.comp,
                       [CompSegment(start: 0, end: 960, take: s.b.rawValue), CompSegment(start: 960, end: 1_920, take: s.a.rawValue),
                        CompSegment(start: 1_920, end: 3_840, take: s.b.rawValue)])
        // Painting the same take back joins the stretches again.
        try Command.compTake(track: s.track, group: group, take: s.b.rawValue, start: 960, end: 1_920).apply(to: &s.project)
        XCTAssertEqual(s.project.track(s.track)?.takeGroups.first?.comp, [CompSegment(start: 0, end: 3_840, take: s.b.rawValue)])

        let before = s.project
        let refused: [Command] = [
            .compTake(track: s.track, group: group, take: UUID(), start: 0, end: 960),
            .compTake(track: s.track, group: group, take: s.a.rawValue, start: 960, end: 960),
            .compTake(track: s.track, group: group, take: s.a.rawValue, start: -1, end: 960),
            .compTake(track: s.track, group: group, take: s.a.rawValue, start: 0, end: MusicalTime.maximumTick + 1),
            .compTake(track: s.track, group: TakeGroupID(), take: s.a.rawValue, start: 0, end: 960),
            .compTake(track: TrackID(), group: group, take: s.a.rawValue, start: 0, end: 960),
            .removeTakeGroup(track: s.track, TakeGroupID()),
            .foldTake(track: s.track, take: UUID(), group: TakeGroupID()),
        ]
        for command in refused {
            XCTAssertThrowsError(try command.apply(to: &s.project), "\(command)")
            XCTAssertEqual(s.project, before, "a refused command leaves the song as it was")
        }
    }

    func testDeletingATakeDissolvesAFolderOfTwoAndUnfoldingKeepsTheTakes() throws {
        var s = try song()
        try Command.removeRegion(track: s.track, s.a).apply(to: &s.project)
        XCTAssertTrue(s.project.track(s.track)?.takeGroups.isEmpty ?? false, "one take is no folder")
        XCTAssertNoThrow(try s.project.validate())

        var t = try song()
        let group = try XCTUnwrap(t.project.track(t.track)?.takeGroups.first?.id)
        try Command.removeTakeGroup(track: t.track, group).apply(to: &t.project)
        XCTAssertTrue(t.project.track(t.track)?.takeGroups.isEmpty ?? false)
        XCTAssertEqual(t.project.track(t.track)?.regions.count, 2, "unfolding keeps every take")

        var u = try song()
        try Command.removeTrack(u.track).apply(to: &u.project)
        XCTAssertNoThrow(try u.project.validate())
    }

    func testSplittingATakeKeepsTheFolderSoundingAsBefore() throws {
        var s = try song()
        let tail = RegionID()
        try Command.splitRegion(track: s.track, s.b, at: 1_920, newID: tail).apply(to: &s.project)
        let folder = try XCTUnwrap(s.project.track(s.track)?.takeGroups.first)
        XCTAssertEqual(folder.takes, [s.a.rawValue, s.b.rawValue, tail.rawValue])
        XCTAssertEqual(folder.comp, [CompSegment(start: 0, end: 1_920, take: s.b.rawValue),
                                     CompSegment(start: 1_920, end: 3_840, take: tail.rawValue)])
        // The file runs on across the split: two pieces, no fade between them.
        let played = try XCTUnwrap(s.project.track(s.track)?.playedRegions(in: s.project))
        XCTAssertEqual(played.map(\.offset), [0, 48_000])
        XCTAssertEqual(played.map(\.length), [48_000, 48_000])
        XCTAssertTrue(played.allSatisfy { $0.fadeIn == nil && $0.fadeOut == nil })
    }

    /// At a cut the outgoing take falls and the incoming one rises over 10 ms around it (10 ticks
    /// either side at 120 BPM), with equal power; the takes' own edges keep their own fades.
    func testACutCrossfadesTheTwoTakes() throws {
        var s = try song()
        let group = try XCTUnwrap(s.project.track(s.track)?.takeGroups.first?.id)
        try Command.compTake(track: s.track, group: group, take: s.a.rawValue, start: 0, end: 1_920).apply(to: &s.project)
        let played = try XCTUnwrap(s.project.track(s.track)?.playedRegions(in: s.project))
        XCTAssertEqual(played.count, 2)
        let (outgoing, incoming) = (played[0], played[1])
        XCTAssertEqual(outgoing.media, first.id)
        XCTAssertEqual(outgoing.start, 0)
        XCTAssertEqual(outgoing.offset, 0)
        XCTAssertEqual(outgoing.length, 48_250, "runs on 10 ticks past the cut")
        XCTAssertNil(outgoing.fadeIn, "the take's own start")
        XCTAssertEqual(outgoing.fadeOut, 500)
        XCTAssertEqual(outgoing.fadeOutCurve, .equalPower)
        XCTAssertEqual(incoming.media, second.id)
        XCTAssertEqual(incoming.start, 1_910, "comes in 10 ticks before the cut")
        XCTAssertEqual(incoming.offset, 47_750, "in time with where it was recorded")
        XCTAssertEqual(incoming.length, 48_250)
        XCTAssertEqual(incoming.fadeIn, 500)
        XCTAssertEqual(incoming.fadeInCurve, .equalPower)
        XCTAssertNil(incoming.fadeOut)
    }

    func testAStretchThatMeetsSilenceFadesInsideItself() throws {
        var s = try song()
        let group = try XCTUnwrap(s.project.track(s.track)?.takeGroups.first?.id)
        try Command.removeTakeGroup(track: s.track, group).apply(to: &s.project)
        let custom = TakeGroupID()
        // A folder whose comp leaves the first half silent.
        var track = try XCTUnwrap(s.project.track(s.track))
        track.takeGroups = [TakeGroup(id: custom, takes: [s.a.rawValue, s.b.rawValue],
                                      comp: [CompSegment(start: 1_920, end: 3_840, take: s.a.rawValue)])]
        let played = track.playedRegions(in: s.project)
        XCTAssertEqual(played.count, 1)
        XCTAssertEqual(played[0].start, 1_920)
        XCTAssertEqual(played[0].offset, 48_000)
        XCTAssertEqual(played[0].fadeIn, 500, "rises over one crossfade's length out of silence")
    }

    func testAFolderCutDownToOneTakePlaysItWhole() throws {
        let s = try song()
        var track = try XCTUnwrap(s.project.track(s.track))
        track.regions.removeAll { $0.id == s.a }
        XCTAssertEqual(track.playedRegions(in: s.project), track.regions, "a bake's song of one region plays it whole")
    }

    func testATapChoosesItsBarAndASwipeItsStretchOnTheGrid() {
        let meter = MeterMap(signature: .common)
        let span: Range<Tick> = 960..<9_000
        XCTAssertEqual(TakeComp.stretch(tappedAt: 5_000, in: span, meter: meter), 3_840..<7_680)
        XCTAssertEqual(TakeComp.stretch(tappedAt: 100, in: span, meter: meter), 960..<3_840, "held to the take")
        XCTAssertNil(TakeComp.stretch(tappedAt: 12_000, in: span, meter: meter), "a bar the take does not reach")
        XCTAssertEqual(TakeComp.stretch(swipedFrom: 2_100, to: 1_000, in: span, snap: .beat, meter: meter), 960..<1_920,
                       "either direction, both ends on the grid")
        XCTAssertEqual(TakeComp.stretch(swipedFrom: 1_000, to: 99_000, in: span, snap: .bar, meter: meter), 960..<9_000)
        XCTAssertNil(TakeComp.stretch(swipedFrom: 1_000, to: 1_100, in: span, snap: .bar, meter: meter))
        let a = UUID(), b = UUID()
        XCTAssertEqual(TakeComp.chosen(a, in: [CompSegment(start: 0, end: 10, take: a), CompSegment(start: 10, end: 20, take: b),
                                               CompSegment(start: 30, end: 40, take: a)]), [0..<10, 30..<40])
    }

    // MARK: - MIDI takes

    func testAnInstrumentTracksCompPlaysOnlyTheChosenTakesNotes() throws {
        var p = Project(tempo: 120)
        let track = TrackID(), one = ClipID(), two = ClipID(), a = PlacementID(), b = PlacementID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &p)
        for (clip, pitch) in [(one, 60), (two, 72)] {
            try Command.createClip(track: track, id: clip, name: "Take", length: 3_840).apply(to: &p)
            let bends: [Note.PitchBend] = [.init(offset: 120, value: 0xC000_0123), .init(offset: 600, value: 0)]
            try Command.addNotes(clip, [Note(pitch: pitch, start: 0, length: 900),
                                        Note(pitch: pitch + 1, start: 1_920, length: 1_200, pitchBends: bends)])
                .apply(to: &p)
        }
        try Command.placeClip(track: track, id: a, clip: one, start: 0).apply(to: &p)
        try Command.placeClip(track: track, id: b, clip: two, start: 0).apply(to: &p)
        try Command.foldTake(track: track, take: b.rawValue, group: TakeGroupID()).apply(to: &p)
        var plan = PlaybackPlan(compiling: p)
        XCTAssertEqual(Set(plan.tracks[0].events.map(\.pitch)), [72, 73], "the newest take sounds")
        let group = try XCTUnwrap(p.track(track)?.takeGroups.first?.id)
        try Command.compTake(track: track, group: group, take: a.rawValue, start: 1_920, end: 2_400).apply(to: &p)
        plan = PlaybackPlan(compiling: p)
        let ons = plan.tracks[0].events.filter { if case .noteOn = $0.kind { true } else { false } }
        XCTAssertEqual(ons.map(\.pitch), [72, 61])
        let off = plan.tracks[0].events.first { $0.pitch == 61 && $0.kind == .noteOff }
        XCTAssertEqual(off?.tick, 2_400, "a note is ended where its stretch ends")
        let bends = plan.tracks[0].events.filter { if case .notePitchBend = $0.kind { true } else { false } }
        XCTAssertEqual(bends.map(\.tick), [2_040], "neither the superseded take nor the truncated tail changes pitch")
        XCTAssertEqual(bends.map(\.pitch), [61])
        XCTAssertNotEqual(PlaybackPlan.Source(p), PlaybackPlan.Source(try {
            var q = p
            try Command.compTake(track: track, group: group, take: b.rawValue, start: 1_920, end: 2_400).apply(to: &q)
            return q
        }()), "a comp change compiles again")
    }

    // MARK: - Store and file

    func testEveryCompChangeIsOneUndoStep() async throws {
        let s = try song()
        try await MainActor.run {
            let store = ProjectStore(project: s.project)
            let group = try XCTUnwrap(store.project.track(s.track)?.takeGroups.first?.id)
            try store.perform(.compTake(track: s.track, group: group, take: s.a.rawValue, start: 0, end: 960))
            try store.perform(.compTake(track: s.track, group: group, take: s.a.rawValue, start: 2_880, end: 3_840))
            XCTAssertEqual(store.project.track(s.track)?.takeGroups.first?.comp.count, 3)
            store.undo()
            XCTAssertEqual(store.project.track(s.track)?.takeGroups.first?.comp,
                           [CompSegment(start: 0, end: 960, take: s.a.rawValue), CompSegment(start: 960, end: 3_840, take: s.b.rawValue)])
            store.undo()
            XCTAssertEqual(store.project, s.project)
        }
    }

    func testAFolderSurvivesTheFileAndADamagedOneRefusesIt() throws {
        var s = try song()
        let group = try XCTUnwrap(s.project.track(s.track)?.takeGroups.first?.id)
        try Command.compTake(track: s.track, group: group, take: s.a.rawValue, start: 0, end: 960).apply(to: &s.project)
        let data = try ProjectCodec.encode(s.project)
        XCTAssertEqual(try ProjectCodec.decode(data), s.project)
        var broken = s.project
        broken.tracks[0].takeGroups[0].comp.append(CompSegment(start: 3_000, end: 3_500, take: s.a.rawValue))
        XCTAssertThrowsError(try ProjectCodec.decode(ProjectCodec.encode(broken)), "overlapping stretches")
        var stranger = s.project
        stranger.tracks[0].takeGroups[0].takes[0] = UUID()
        XCTAssertThrowsError(try ProjectCodec.decode(ProjectCodec.encode(stranger)), "a take that names nothing")
    }

    func testOutOfSpanSelectionDoesNotEraseAnotherChoice() throws {
        let group = TakeGroupID()
        var s = try song(foldAs: group)
        try Command.trimRegion(track: s.track, s.a, offset: 0, length: 48_000).apply(to: &s.project)
        try Command.moveRegion(track: s.track, s.a, start: 960).apply(to: &s.project)
        let before = s.project
        for span in [0..<1920, 1920..<3840, 0..<3840] {
            var copy = before
            XCTAssertThrowsError(try Command.compTake(track: s.track, group: group, take: s.a.rawValue,
                                                        start: Tick(span.lowerBound), end: Tick(span.upperBound)).apply(to: &copy))
            XCTAssertEqual(copy.track(s.track)?.takeGroups, before.track(s.track)?.takeGroups)
        }
        try Command.compTake(track: s.track, group: group, take: s.a.rawValue, start: 960, end: 2880).apply(to: &s.project)
        XCTAssertEqual(s.project.track(s.track)?.takeGroups.first?.comp.count, 3)
    }

    func testMovingAnAudioTakeCarriesItsChoiceButTrimmingLeavesTheCutInSongTime() throws {
        var s = try song()
        try Command.moveRegion(track: s.track, s.b, start: 3840).apply(to: &s.project)
        let track = try XCTUnwrap(s.project.track(s.track))
        XCTAssertEqual(track.takeGroups.first?.comp, [CompSegment(start: 3840, end: 7680, take: s.b.rawValue)])
        XCTAssertEqual(track.playedRegions(in: s.project).map(\.start), [3840])
        let region = try XCTUnwrap(track.regions.first { $0.id == s.b })
        let trim = try XCTUnwrap(Arranging.trimmed(region, edge: .start, byTicks: 960, in: track, project: s.project))
        for edit in trim { try edit.apply(to: &s.project) }
        let after = try XCTUnwrap(s.project.track(s.track))
        XCTAssertEqual(after.takeGroups, track.takeGroups)
        XCTAssertEqual(after.playedRegions(in: s.project).map(\.start), [4800])
        XCTAssertEqual(after.playedRegions(in: s.project).map(\.offset), [24000])
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(s.project)), s.project)
    }

    func testMoveCannotOverwriteAnotherTakeOrLeaveTheSong() throws {
        let group = TakeGroupID()
        var s = try song(foldAs: group)
        try Command.compTake(track: s.track, group: group, take: s.a.rawValue, start: 960, end: 1920).apply(to: &s.project)
        let before = s.project
        for start: Tick in [960, MusicalTime.maximumTick - 1] {
            var copy = before
            XCTAssertThrowsError(try Command.moveRegion(track: s.track, s.a, start: start).apply(to: &copy))
            XCTAssertEqual(copy.track(s.track)?.takeGroups, before.track(s.track)?.takeGroups)
            XCTAssertEqual(copy.track(s.track)?.regions, before.track(s.track)?.regions)
        }
    }

    func testMidiTakeMoveTrimAndUndoKeepThePlayedNoteAndBend() async throws {
        try await MainActor.run {
            var p = Project(tempo: 120)
            let track = TrackID(), a = PlacementID(), b = PlacementID()
            try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &p)
            for (placement, pitch) in [(a, 60), (b, 72)] {
                let clip = ClipID()
                try Command.createClip(track: track, id: clip, name: "Take", length: 3840).apply(to: &p)
                let note = Note(pitch: pitch, start: 1920, length: 900, pitchBends: [.init(offset: 120, value: 123)])
                try Command.addNotes(clip, [note]).apply(to: &p)
                try Command.placeClip(track: track, id: placement, clip: clip, start: 0).apply(to: &p)
            }
            try Command.foldTake(track: track, take: b.rawValue, group: TakeGroupID()).apply(to: &p)
            let store = ProjectStore(project: p)
            try store.perform(.movePlacement(track: track, b, start: 3840))
            let moved = store.project
            let lane = try XCTUnwrap(moved.track(track))
            let placement = try XCTUnwrap(lane.placements.first { $0.id == b })
            var trimmed = moved
            let trim = try XCTUnwrap(Arranging.trimmed(placement, edge: .start, byTicks: 960, in: lane, project: moved, snap: .beat))
            for edit in trim { try edit.apply(to: &trimmed) }
            XCTAssertEqual(trimmed.track(track)?.takeGroups, lane.takeGroups)
            for version in [moved, trimmed, try ProjectCodec.decode(ProjectCodec.encode(trimmed))] {
                let events = PlaybackPlan(compiling: version).tracks[0].events
                XCTAssertEqual(events.filter { if case .noteOn = $0.kind { true } else { false } }.map(\.tick), [5760])
                XCTAssertEqual(events.filter { if case .notePitchBend = $0.kind { true } else { false } }.map(\.tick), [5880])
            }
            store.undo()
            XCTAssertEqual(store.project, p)
        }
    }

    func testATakeOverTwoFoldersIsHeardAloneOverBoth() throws {
        var p = Project(tempo: 120)
        let track = TrackID()
        let run = MediaFile(name: "Run", path: "Media/run.wav", frameCount: 192_000, sampleRate: 48_000)
        try Command.addTrack(id: track, name: "Vocal", kind: .audio, index: nil).apply(to: &p)
        for file in [first, second, run] { try Command.addMedia(file).apply(to: &p) }
        func record(_ file: MediaFile, at start: Tick) throws {
            let region = RegionID()
            try Command.placeAudio(track: track, id: region, media: file.id, start: start).apply(to: &p)
            try Command.foldTake(track: track, take: region.rawValue, group: TakeGroupID()).apply(to: &p)
        }
        // Two takes of bar 1 and two takes of bar 2: two folders. Then one run over both bars.
        for start: Tick in [0, 3_840] { try record(first, at: start); try record(second, at: start) }
        XCTAssertEqual(p.track(track)?.takeGroups.count, 2)
        try record(run, at: 0)
        XCTAssertEqual(try XCTUnwrap(p.track(track)).playedRegions(in: p).map(\.media), [run.id])
        XCTAssertEqual(p.track(track)?.takeGroups.map(\.takes.count), [3, 2], "no take is lost")
    }

    /// Two folders can lie over one place: a run recorded over two folders joins the first, and a
    /// long loop take goes on in a further folder when one is full. A take chosen in one of them
    /// sounds alone over its stretch. What the other folder chose there falls silent, as it does
    /// under a new take, and sounds again when it is chosen again.
    func testATakeChosenInOneFolderIsHeardAloneOverItsStretch() throws {
        var p = Project(tempo: 120)
        let track = TrackID()
        let run = MediaFile(name: "Run", path: "Media/run.wav", frameCount: 192_000, sampleRate: 48_000)
        try Command.addTrack(id: track, name: "Vocal", kind: .audio, index: nil).apply(to: &p)
        for file in [first, second, run] { try Command.addMedia(file).apply(to: &p) }
        var takes: [RegionID] = []
        for (file, start) in [(first, 0), (second, 0), (first, 3_840), (second, 3_840), (run, 0)] as [(MediaFile, Tick)] {
            let region = RegionID()
            takes.append(region)
            try Command.placeAudio(track: track, id: region, media: file.id, start: start).apply(to: &p)
            try Command.foldTake(track: track, take: region.rawValue, group: TakeGroupID()).apply(to: &p)
        }
        let folders = try XCTUnwrap(p.track(track)).takeGroups
        XCTAssertEqual(folders.map(\.takes.count), [3, 2])
        /// The files heard at `tick`, by the regions the track plays.
        func heard(at tick: Tick) throws -> [MediaID] {
            try XCTUnwrap(p.track(track)).playedRegions(in: p).filter { region in
                region.start <= tick && (Arranging.end(of: region, in: p) ?? region.start) > tick
            }.map(\.media)
        }
        XCTAssertEqual(try heard(at: 5_760), [run.id])
        // Bar 2 from the second folder: its take alone, and the run goes on sounding in bar 1.
        let before = p
        try Command.compTake(track: track, group: folders[1].id, take: takes[3].rawValue, start: 3_840, end: 7_680).apply(to: &p)
        XCTAssertEqual(try heard(at: 5_760), [second.id], "the run is silent under the take chosen in the other folder")
        XCTAssertEqual(try heard(at: 1_920), [run.id], "outside the stretch nothing changes")
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(p)), p)
        // The run chosen again for bar 2: it alone.
        try Command.compTake(track: track, group: folders[0].id, take: takes[4].rawValue, start: 3_840, end: 7_680).apply(to: &p)
        XCTAssertEqual(try heard(at: 5_760), [run.id])
        XCTAssertEqual(try heard(at: 1_920), [run.id])
        XCTAssertEqual(try XCTUnwrap(p.track(track)).playedRegions(in: p).map(\.media), [run.id])
        XCTAssertEqual(p.track(track)?.takeGroups.map(\.takes), before.track(track)?.takeGroups.map(\.takes), "no take is lost")
    }

    /// The same for takes played on an instrument: after a choice in one folder, the notes of
    /// what another folder chose there are not struck.
    func testAnInstrumentTakeChosenInOneFolderIsHeardAloneOverItsStretch() throws {
        var p = Project(tempo: 120)
        let track = TrackID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &p)
        var takes: [PlacementID] = []
        // Two takes of bar 1, two of bar 2, then one run over both bars; each strikes its own key in each bar.
        for (pitch, start, bars) in [(60, 0, 1), (61, 0, 1), (62, 3_840, 1), (63, 3_840, 1), (64, 0, 2)] as [(Int, Tick, Int)] {
            let clip = ClipID(), placement = PlacementID()
            takes.append(placement)
            try Command.createClip(track: track, id: clip, name: "Take", length: Tick(bars) * 3_840).apply(to: &p)
            try Command.addNotes(clip, (0..<bars).map { Note(pitch: pitch, start: Tick($0) * 3_840 + 960, length: 480) }).apply(to: &p)
            try Command.placeClip(track: track, id: placement, clip: clip, start: start).apply(to: &p)
            try Command.foldTake(track: track, take: placement.rawValue, group: TakeGroupID()).apply(to: &p)
        }
        let folders = try XCTUnwrap(p.track(track)).takeGroups
        XCTAssertEqual(folders.map(\.takes.count), [3, 2])
        /// The keys struck, in order.
        func struck() -> [Int] {
            PlaybackPlan(compiling: p).tracks[0].events.filter { if case .noteOn = $0.kind { true } else { false } }.map { Int($0.pitch) }
        }
        XCTAssertEqual(struck(), [64, 64])
        try Command.compTake(track: track, group: folders[1].id, take: takes[3].rawValue, start: 3_840, end: 7_680).apply(to: &p)
        XCTAssertEqual(struck(), [64, 63], "bar 2 strikes the chosen take alone")
        try Command.compTake(track: track, group: folders[0].id, take: takes[4].rawValue, start: 3_840, end: 7_680).apply(to: &p)
        XCTAssertEqual(struck(), [64, 64])
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(p)), p)
    }

    /// However the takes of a track fall, one of them is heard at a place, never two: a new take
    /// alone over its whole span, a chosen one alone over its stretch, and nothing else changes.
    /// Every take that lies over another is in a folder, so it has a lane and can be chosen.
    /// More takes than two folders hold, on both kinds of track: all over one bar, one or two bars
    /// long over three, and up to four bars long over four.
    func testOneTakeIsHeardAtAPlaceHoweverManyAreRecordedOverIt() throws {
        let bar: Tick = 3_840
        for kind in [TrackKind.audio, .instrument] {
            for (round, (bars, longest)) in [(1, 1), (3, 2), (4, 4)].enumerated() {
                var seed = UInt64(20_261_229 + round)
                func next(_ range: ClosedRange<Int>) -> Int {
                    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    return range.lowerBound + Int((seed >> 33) % UInt64(range.count))
                }
                var p = Project(tempo: 120)
                let track = TrackID()
                try Command.addTrack(id: track, name: "Takes", kind: kind, index: nil).apply(to: &p)
                /// Which take is heard in each bar, by its number; two in one bar is the fault.
                func heard() throws -> [[Int]] {
                    let held = try XCTUnwrap(p.track(track))
                    var result = [[Int]](repeating: [], count: bars)
                    if kind == .audio {
                        for region in held.playedRegions(in: p) {
                            let stop = Arranging.end(of: region, in: p) ?? region.start
                            for b in 0..<bars where region.start <= Tick(b) * bar + bar / 2 && stop > Tick(b) * bar + bar / 2 {
                                result[b].append(try XCTUnwrap(Int(try XCTUnwrap(p.mediaFile(region.media)).name)))
                            }
                        }
                    } else {
                        // Each take strikes one key a bar, its own among the 128 before it: two notes on
                        // one key at one time are one, and a second take would go unseen.
                        for event in PlaybackPlan(compiling: p).tracks[0].events {
                            if case let .noteOn(velocity) = event.kind {
                                result[Int(event.tick / bar)].append(Int(event.pitch) + 128 * (Int(velocity) - 1))
                            }
                        }
                    }
                    return result
                }
                var spans: [(id: UUID, bars: Range<Int>)] = []
                var now = try heard()
                for take in 0..<140 {
                    let length = next(1...longest), start = next(0...(bars - length))
                    let id: UUID
                    if kind == .audio {
                        let region = RegionID()
                        id = region.rawValue
                        let file = MediaFile(name: "\(take)", path: "Media/\(take).wav", frameCount: length * 96_000, sampleRate: 48_000)
                        try Command.addMedia(file).apply(to: &p)
                        try Command.placeAudio(track: track, id: region, media: file.id, start: Tick(start) * bar).apply(to: &p)
                    } else {
                        let clip = ClipID(), placement = PlacementID()
                        id = placement.rawValue
                        try Command.createClip(track: track, id: clip, name: "\(take)", length: Tick(length) * bar).apply(to: &p)
                        try Command.addNotes(clip, (0..<length).map {
                            Note(pitch: take % 128, velocity: take / 128 + 1, start: Tick($0) * bar + 960, length: 480)
                        }).apply(to: &p)
                        try Command.placeClip(track: track, id: placement, clip: clip, start: Tick(start) * bar).apply(to: &p)
                    }
                    try Command.foldTake(track: track, take: id, group: TakeGroupID()).apply(to: &p)
                    spans.append((id, start..<(start + length)))
                    var before = now
                    now = try heard()
                    for b in 0..<bars {
                        XCTAssertEqual(now[b], (start..<(start + length)).contains(b) ? [take] : before[b],
                                       "\(kind), round \(round), take \(take) recorded, bar \(b)")
                    }
                    let held = try XCTUnwrap(p.track(track))
                    for (number, one) in spans.enumerated() where held.takeGroup(holding: one.id) == nil {
                        XCTAssertFalse(spans.contains { $0.id != one.id && $0.bars.overlaps(one.bars) },
                                       "\(kind), round \(round): take \(number) lies over another and has no lane, after \(take)")
                    }
                    // Now and then the musician chooses another take, for a stretch of whole bars.
                    guard take % 5 == 4 else { continue }
                    let number = next(0...take), one = spans[number]
                    guard let folder = held.takeGroup(holding: one.id) else { continue }
                    let from = next(one.bars.lowerBound...(one.bars.upperBound - 1)), to = next((from + 1)...one.bars.upperBound)
                    try Command.compTake(track: track, group: folder.id, take: one.id, start: Tick(from) * bar, end: Tick(to) * bar)
                        .apply(to: &p)
                    before = now
                    now = try heard()
                    for b in 0..<bars {
                        XCTAssertEqual(now[b], (from..<to).contains(b) ? [number] : before[b],
                                       "\(kind), round \(round), take \(number) chosen after \(take), bar \(b)")
                    }
                }
                XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(p)), p)
            }
        }
    }

    /// A track whose folder over bar 1 holds as many takes as one can, the last one chosen.
    private func fullFolder() throws -> (project: Project, track: TrackID, last: RegionID) {
        var p = Project(tempo: 120)
        let track = TrackID()
        var last = RegionID()
        try Command.addTrack(id: track, name: "Vocal", kind: .audio, index: nil).apply(to: &p)
        for file in [first, second] { try Command.addMedia(file).apply(to: &p) }
        for _ in 0..<TakeGroup.maximumTakes {
            last = RegionID()
            try Command.placeAudio(track: track, id: last, media: first.id, start: 0).apply(to: &p)
            try Command.foldTake(track: track, take: last.rawValue, group: TakeGroupID()).apply(to: &p)
        }
        XCTAssertEqual(p.track(track)?.takeGroups.map(\.takes.count), [TakeGroup.maximumTakes])
        return (p, track, last)
    }

    func testAFullFolderRefusesASplitSoTheSavedSongOpensAgain() async throws {
        let (project, track, last) = try fullFolder()
        try await MainActor.run {
            let store = ProjectStore(project: project)
            XCTAssertThrowsError(try store.perform(.splitRegion(track: track, last, at: 1_920, newID: RegionID()))) {
                XCTAssertEqual(($0 as? CommandError)?.sentence, "Not done: the take folder is full (64 takes).")
            }
            XCTAssertEqual(store.project, project)
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(store.project)), project)
        }
    }

    /// The folder over bar 1 is full: the next take opens a further one with the take it was
    /// recorded over, so each of them has a lane. The older take goes on where the new one ends.
    func testATakeRecordedOverAFullFolderOpensAFurtherFolderAndSoundsAlone() throws {
        var (p, track, last) = try fullFolder()
        for takes in 1...3 {
            let region = RegionID()
            try Command.placeAudio(track: track, id: region, media: second.id, start: 0).apply(to: &p)
            try Command.trimRegion(track: track, region, offset: 0, length: 48_000).apply(to: &p)
            try Command.foldTake(track: track, take: region.rawValue, group: TakeGroupID()).apply(to: &p)
            let vocal = try XCTUnwrap(p.track(track))
            let played = vocal.playedRegions(in: p)
            // The older take rises over the 10 ms of the cut, so it starts up to 20 ticks before it.
            XCTAssertEqual(played.filter { $0.start < 1_920 - 20 }.map(\.media), [second.id], "over its half bar the new take alone")
            XCTAssertEqual(played.filter { $0.start >= 1_920 - 20 }.map(\.media), [first.id], "then the take before it goes on")
            XCTAssertEqual(vocal.regions.count, TakeGroup.maximumTakes + takes)
            XCTAssertEqual(vocal.takeGroups.map(\.takes.count), [63, 1 + takes])
            XCTAssertEqual(vocal.takeGroups.last?.takes.first, last.rawValue)
            XCTAssertEqual(vocal.takeGroups.last?.takes.last, region.rawValue)
            XCTAssertEqual(Set(vocal.takeGroups.flatMap(\.takes)), Set(vocal.regions.map(\.id.rawValue)), "every take has its lane")
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(p)), p)
        }
    }

    /// A folder with one place left and two loose parts over the same bar: the new take cannot
    /// join it with both, so all three share a further folder and the new take is heard alone.
    func testClipsTakenBesideANearlyFullFolderNeverOverfillIt() throws {
        var (p, track, last) = try fullFolder()
        try Command.removeRegion(track: track, last).apply(to: &p)
        let loose = [RegionID(), RegionID()]
        for part in loose { // two plain parts over the same bar, placed by hand
            try Command.placeAudio(track: track, id: part, media: first.id, start: 0).apply(to: &p)
        }
        let new = RegionID()
        try Command.placeAudio(track: track, id: new, media: second.id, start: 0).apply(to: &p)
        try Command.foldTake(track: track, take: new.rawValue, group: TakeGroupID()).apply(to: &p)
        let vocal = try XCTUnwrap(p.track(track))
        XCTAssertEqual(vocal.takeGroups.map(\.takes.count), [TakeGroup.maximumTakes - 1, 3])
        XCTAssertEqual(vocal.takeGroup(holding: new.rawValue)?.takes, (loose + [new]).map(\.rawValue))
        XCTAssertEqual(vocal.playedRegions(in: p).map(\.id), [new], "heard alone")
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(p)), p)
    }

    func testConsolidateIsOfferedOnlyWhereEveryTakeOfTheRunIsHeardWhole() throws {
        var p = Project(tempo: 120)
        let track = TrackID(), one = ClipID(), two = ClipID(), a = PlacementID(), b = PlacementID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &p)
        for (clip, pitch) in [(one, 60), (two, 72)] {
            try Command.createClip(track: track, id: clip, name: "Take", length: 3_840).apply(to: &p)
            try Command.addNotes(clip, [Note(pitch: pitch, start: 0, length: 900)]).apply(to: &p)
        }
        try Command.placeClip(track: track, id: a, clip: one, start: 0).apply(to: &p)
        try Command.placeClip(track: track, id: b, clip: two, start: 0).apply(to: &p)
        try Command.foldTake(track: track, take: b.rawValue, group: TakeGroupID()).apply(to: &p)
        func offered(_ id: PlacementID) throws -> Command? {
            let keys = try XCTUnwrap(p.track(track))
            return Arranging.consolidated(try XCTUnwrap(keys.placements.first { $0.id == id }), in: keys)
        }
        XCTAssertNil(try offered(a), "the rejected take would sound again")
        XCTAssertNil(try offered(b))
        // Cut in two and alone in the folder, the newest take sounds whole: its halves join again.
        let tail = PlacementID()
        try Command.splitPlacement(track: track, b, at: 1_920, head: ClipID(), tail: ClipID(), placement: tail).apply(to: &p)
        try Command.removePlacement(track: track, a).apply(to: &p)
        XCTAssertEqual(p.track(track)?.takeGroups.first?.takes, [b.rawValue, tail.rawValue])
        try XCTUnwrap(offered(tail)).apply(to: &p)
        XCTAssertEqual(p.track(track)?.placements.map(\.id), [b])
        XCTAssertEqual(PlaybackPlan(compiling: p).tracks[0].events.map(\.pitch), [72, 72])
    }

    /// The folder's comp cut into as many stretches as one may have: takes `one` and `two` in turns.
    private func alternate(_ one: UUID, _ two: UUID, on track: TrackID, in p: inout Project, stretches: Int) throws {
        let t = try p.requireTrack(track)
        p.tracks[t].takeGroups[0].comp = (0..<stretches).map {
            CompSegment(start: Tick($0) * 2, end: Tick($0) * 2 + 2, take: $0 % 2 == 0 ? one : two)
        }
        try Project.validateTakeGroups(of: p.tracks[t])
    }

    /// A refused command throws, leaves the song it was given byte for byte as it was, and that song opens again.
    private func assertRefused(_ command: Command, _ p: Project, _ reason: String, line: UInt = #line) throws {
        var touched = p
        XCTAssertThrowsError(try command.apply(to: &touched), line: line) {
            XCTAssertEqual(($0 as? CommandError)?.sentence, "Not done: \(reason).", line: line)
        }
        XCTAssertEqual(touched, p, "the refused command changed the song", line: line)
        XCTAssertEqual(try ProjectCodec.encode(touched), try ProjectCodec.encode(p), line: line)
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(touched)), p, "the song opens again", line: line)
    }

    /// Splits a take of a folder of `takes`, on an audio or an instrument track, by `Command.apply` alone.
    private func folder(of takes: Int, midi: Bool) throws -> (project: Project, track: TrackID, ids: [UUID], split: (UUID) -> Command) {
        var p = Project(tempo: 120)
        let track = TrackID()
        var ids: [UUID] = []
        try Command.addTrack(id: track, name: "Takes", kind: midi ? .instrument : .audio, index: nil).apply(to: &p)
        if !midi { try Command.addMedia(first).apply(to: &p) }
        for _ in 0..<takes {
            let id = UUID()
            if midi {
                let clip = ClipID()
                try Command.createClip(track: track, id: clip, name: "Take", length: 15_360).apply(to: &p)
                try Command.placeClip(track: track, id: PlacementID(id), clip: clip, start: 0).apply(to: &p)
            } else {
                try Command.placeAudio(track: track, id: RegionID(id), media: first.id, start: 0).apply(to: &p)
            }
            try Command.foldTake(track: track, take: id, group: TakeGroupID()).apply(to: &p)
            ids.append(id)
        }
        XCTAssertEqual(p.track(track)?.takeGroups.map(\.takes.count), [takes])
        return (p, track, ids, { take in
            midi ? .splitPlacement(track: track, PlacementID(take), at: 1_921, head: ClipID(), tail: ClipID(), placement: PlacementID())
                 : .splitRegion(track: track, RegionID(take), at: 1_921, newID: RegionID())
        })
    }

    func testASplitRefusedByTheFolderLeavesTheSongAsItWasWithoutAStore() throws {
        for midi in [false, true] {
            let full = try folder(of: TakeGroup.maximumTakes, midi: midi)
            for take in [full.ids[0], full.ids[63]] {
                try assertRefused(full.split(take), full.project, "the take folder is full (64 takes)")
            }
            // The cut at 1 921 falls inside a stretch of the take cut: one stretch more than a comp may have.
            var pair = try folder(of: 2, midi: midi)
            try alternate(pair.ids[0], pair.ids[1], on: pair.track, in: &pair.project, stretches: TakeGroup.maximumSegments)
            XCTAssertEqual(pair.project.track(pair.track)?.takeGroups[0].comp.first { $0.end > 1_921 }?.take, pair.ids[0])
            try assertRefused(pair.split(pair.ids[0]), pair.project, "a comp has more than 4096 stretches")
        }
    }

    func testASplitThatJustFitsIsDoneAndOpensAgain() throws {
        for midi in [false, true] {
            var nearly = try folder(of: TakeGroup.maximumTakes - 1, midi: midi)
            let before = try XCTUnwrap(nearly.project.track(nearly.track)).takeGroups[0]
            try nearly.split(nearly.ids[62]).apply(to: &nearly.project)
            let after = try XCTUnwrap(nearly.project.track(nearly.track)).takeGroups[0]
            XCTAssertEqual(after.takes.count, TakeGroup.maximumTakes)
            XCTAssertEqual(Array(after.takes.prefix(63)), before.takes)
            XCTAssertEqual(after.comp.map(\.take), [nearly.ids[62], after.takes[63]], "both halves sound where the take did")
            XCTAssertEqual(after.comp.map(\.start), [0, 1_921])
            XCTAssertEqual(after.comp.last?.end, before.comp.last?.end)
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(nearly.project)), nearly.project)

            var pair = try folder(of: 2, midi: midi)
            try alternate(pair.ids[0], pair.ids[1], on: pair.track, in: &pair.project, stretches: TakeGroup.maximumSegments - 1)
            try pair.split(pair.ids[0]).apply(to: &pair.project)
            XCTAssertEqual(pair.project.track(pair.track)?.takeGroups[0].comp.count, TakeGroup.maximumSegments)
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(pair.project)), pair.project)
        }
    }
}

extension TakeCompTests {
    func testOnlyAudibleBendsAndPedalsResetAtEachCompCutBeforeIncomingControls() throws {
        var song = Project(tempo: 120)
        let track = TrackID(), a = PlacementID(), b = PlacementID(), one = ClipID(), two = ClipID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &song)
        for (placement, clip) in [(a, one), (b, two)] {
            try Command.createClip(track: track, id: clip, name: "Take", length: 3_840).apply(to: &song)
            try Command.addNotes(clip, [Note(pitch: 60, start: 0, length: 480)]).apply(to: &song)
            try Command.placeClip(track: track, id: placement, clip: clip, start: 960).apply(to: &song)
        }
        try Command.setControls(one, [
            ControlChange(kind: .pitchBend, start: 120, value: 10_000),
            ControlChange(kind: .pitchBend, start: 240, value: 10_001),
            ControlChange(kind: .controller(number: 64), start: 480, value: 127),
            ControlChange(kind: .pitchBend, start: 960, value: 0),
            ControlChange(kind: .controller(number: 64), start: 2_040, value: 90)
        ]).apply(to: &song)
        try Command.foldTake(track: track, take: b.rawValue, group: TakeGroupID()).apply(to: &song)
        let silent = PlaybackPlan(compiling: song).tracks[0].events
        XCTAssertEqual(silent.count, 2, "a hidden take sends neither gestures nor resets")
        let group = try XCTUnwrap(song.track(track)?.takeGroups.first?.id)
        try Command.setControls(two, [ControlChange(kind: .pitchBend, start: 960, value: 12_345)]).apply(to: &song)
        for start: Tick in [960, 2_880] {
            try Command.compTake(track: track, group: group, take: a.rawValue,
                                 start: start, end: start + 960).apply(to: &song)
        }
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(song))
        let events = PlaybackPlan(compiling: reopened).tracks[0].events
        let bends = events.filter { if case .pitchBend = $0.kind { true } else { false } }
        let pedals = events.filter { if case .control = $0.kind { true } else { false } }
        XCTAssertEqual(bends.map(\.tick), [1_080, 1_200, 1_920, 1_920, 2_880])
        XCTAssertEqual(bends.map(\.kind), [.pitchBend(10_000), .pitchBend(10_001), .pitchBend(8_192),
                                          .pitchBend(12_345), .pitchBend(8_192)])
        XCTAssertEqual(pedals.map(\.tick), [1_440, 1_920, 3_000, 3_840])
        XCTAssertEqual(pedals.map(\.kind), [.control(number: 64, value: 127), .control(number: 64, value: 0),
                                           .control(number: 64, value: 90), .control(number: 64, value: 0)])
    }
}
