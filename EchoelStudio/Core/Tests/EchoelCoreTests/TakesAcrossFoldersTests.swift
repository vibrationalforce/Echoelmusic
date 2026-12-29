import Foundation
import XCTest
@testable import EchoelCore

/// One take is heard at a place, whichever folders the takes of a track lie in. Two folders lie
/// over one place after a run over both, or after a loop take of more passes than one folder
/// holds. `TakeCompTests` holds choosing and recording to that; here are the edits that leave a
/// take alone, move it, or bring back what a trim had hidden.
final class TakesAcrossFoldersTests: XCTestCase {
    /// One track whose takes are told apart by number, recorded as the app records them. Every
    /// test runs on an audio and on an instrument track.
    private struct Takes {
        static let bar: Tick = 3_840
        static let frames = 96_000
        var project = Project(tempo: 120)
        let track = TrackID()
        let kind: TrackKind
        private(set) var ids: [UUID] = []
        /// The take each part was cut from; its own number for one that was recorded.
        private var roots: [Int] = []

        init(_ kind: TrackKind) throws {
            self.kind = kind
            try Command.addTrack(id: track, name: "Takes", kind: kind, index: nil).apply(to: &project)
        }

        /// A take over `bars`, counted from 0, and its number. Not folded, it is a part laid there by hand.
        @discardableResult
        mutating func record(_ bars: Range<Int>, folded: Bool = true) throws -> Int {
            let number = ids.count, id = UUID(), start = Tick(bars.lowerBound) * Self.bar
            if kind == .audio {
                let file = MediaFile(name: "\(number)", path: "Media/\(number).wav", frameCount: bars.count * Self.frames, sampleRate: 48_000)
                try Command.addMedia(file).apply(to: &project)
                try Command.placeAudio(track: track, id: RegionID(id), media: file.id, start: start).apply(to: &project)
            } else {
                // One key a bar, and each take its own key: two notes on one key at one time are one.
                let clip = ClipID()
                try Command.createClip(track: track, id: clip, name: "\(number)", length: Tick(bars.count) * Self.bar).apply(to: &project)
                try Command.addNotes(clip, bars.indices.map {
                    Note(pitch: number, start: Tick($0 - bars.lowerBound) * Self.bar + 960, length: 480)
                }).apply(to: &project)
                try Command.placeClip(track: track, id: PlacementID(id), clip: clip, start: start).apply(to: &project)
            }
            ids.append(id)
            roots.append(number)
            if folded { try Command.foldTake(track: track, take: id, group: TakeGroupID()).apply(to: &project) }
            return number
        }

        func held() throws -> Track { try XCTUnwrap(project.track(track)) }

        func root(_ part: Int) -> Int { roots[part] }

        /// The folders, their takes by number, in lane order.
        func folders() throws -> [[Int]] {
            try held().takeGroups.map { group in try group.takes.map { try XCTUnwrap(ids.firstIndex(of: $0)) } }
        }

        mutating func choose(_ take: Int, _ bars: Range<Int>) throws {
            let folder = try XCTUnwrap(try held().takeGroup(holding: ids[take]), "take \(take) has no lane")
            try Command.compTake(track: track, group: folder.id, take: ids[take], start: Tick(bars.lowerBound) * Self.bar,
                                 end: Tick(bars.upperBound) * Self.bar).apply(to: &project)
        }

        mutating func remove(_ take: Int) throws {
            let command = kind == .audio ? Command.removeRegion(track: track, RegionID(ids[take]))
                                         : Command.removePlacement(track: track, PlacementID(ids[take]))
            try command.apply(to: &project)
        }

        mutating func move(_ take: Int, toBar bar: Int) throws {
            let start = Tick(bar) * Self.bar
            let command = kind == .audio ? Command.moveRegion(track: track, RegionID(ids[take]), start: start)
                                         : Command.movePlacement(track: track, PlacementID(ids[take]), start: start)
            try command.apply(to: &project)
        }

        /// The take's end trimmed, or drawn out again, to `bars` bars from its start: no further
        /// than it was recorded, where a file ends and a clip would only be empty.
        mutating func setLength(_ take: Int, bars: Int) throws {
            let track = try held(), recorded: Tick, command: Command
            if kind == .audio {
                let part = try XCTUnwrap(track.regions.first { $0.id.rawValue == ids[take] })
                recorded = Tick((try XCTUnwrap(project.mediaFile(part.media)).frameCount - part.offset) / Self.frames) * Self.bar
                command = .trimRegion(track: self.track, part.id, offset: part.offset, length: bars * Self.frames)
            } else {
                let part = try XCTUnwrap(track.placements.first { $0.id.rawValue == ids[take] })
                let clip = try XCTUnwrap(track.clips.first { $0.id == part.clip })
                recorded = Swift.max(clip.length, clip.retainedTail?.sourceLength ?? 0)
                command = .setClipLength(clip.id, length: Tick(bars) * Self.bar)
            }
            guard Tick(bars) * Self.bar <= recorded else { throw CommandError.invalidValue(parameter: "length", reason: "nothing was recorded there") }
            try command.apply(to: &project)
        }

        /// The take's start trimmed, or drawn out again, to bar line `bar`, as its edge is dragged in Arrange.
        mutating func trimStart(_ take: Int, toBar bar: Int) throws {
            let track = try held(), to = Tick(bar) * Self.bar
            let steps: [Command]?
            if kind == .audio {
                let part = try XCTUnwrap(track.regions.first { $0.id.rawValue == ids[take] })
                steps = Arranging.trimmed(part, edge: .start, byTicks: to - part.start, in: track, project: project, snap: .off)
            } else {
                let part = try XCTUnwrap(track.placements.first { $0.id.rawValue == ids[take] })
                steps = Arranging.trimmed(part, edge: .start, byTicks: to - part.start, in: track, project: project, snap: .off)
            }
            guard let steps else { throw CommandError.invalidValue(parameter: "start", reason: "nothing to trim") }
            for step in steps { try step.apply(to: &project) }
            // A clip begins with empty time where its start was drawn out; here it gets its key there.
            guard kind == .instrument, let part = try held().placements.first(where: { $0.id.rawValue == ids[take] }),
                  let clip = try held().clips.first(where: { $0.id == part.clip }) else { return }
            let keyless = (0..<Int(clip.length / Self.bar)).filter { bar in !clip.notes.contains { $0.start / Self.bar == Tick(bar) } }
            guard !keyless.isEmpty else { return }
            try Command.addNotes(clip.id, keyless.map { Note(pitch: roots[take], start: Tick($0) * Self.bar + 960, length: 480) }).apply(to: &project)
        }

        /// Take `take` cut in two at bar line `bar`, as Split at Playhead cuts it. The part after the cut is a take of its own.
        @discardableResult
        mutating func split(_ take: Int, atBar bar: Int) throws -> Int {
            let tail = UUID()
            if kind == .audio {
                try Command.splitRegion(track: track, RegionID(ids[take]), at: Tick(bar) * Self.bar, newID: RegionID(tail)).apply(to: &project)
            } else {
                try Command.splitPlacement(track: track, PlacementID(ids[take]), at: Tick(bar) * Self.bar, head: ClipID(), tail: ClipID(),
                                           placement: PlacementID(tail)).apply(to: &project)
            }
            ids.append(tail)
            roots.append(roots[take])
            return ids.count - 1
        }

        /// Parts `one` and `two` joined, whatever lies over them.
        mutating func join(_ one: Int, _ two: Int) throws {
            let command = kind == .audio ? Command.consolidateRegions(track: track, [RegionID(ids[one]), RegionID(ids[two])])
                                         : Command.consolidatePlacements(track: track, [PlacementID(ids[one]), PlacementID(ids[two])], clip: ClipID())
            try command.apply(to: &project)
        }

        /// What Consolidate does to take `take` in Arrange, or nil where it is not offered.
        func joining(_ take: Int) throws -> Command? {
            let track = try held()
            if kind == .audio {
                let part = try XCTUnwrap(track.regions.first { $0.id.rawValue == ids[take] })
                return Arranging.consolidated(part, in: track, project: project)
            }
            return Arranging.consolidated(try XCTUnwrap(track.placements.first { $0.id.rawValue == ids[take] }), in: track)
        }

        /// The takes heard in the middle of each of the first `count` bars, read from what plays
        /// (`playedRegions`, `PlaybackPlan`), never from the folders.
        func heard(_ count: Int) throws -> [[Int]] {
            var result = [[Int]](repeating: [], count: count)
            if kind == .audio {
                for region in try held().playedRegions(in: project) {
                    let stop = Arranging.end(of: region, in: project) ?? region.start
                    for b in 0..<count where region.start <= Tick(b) * Self.bar + 960 && stop > Tick(b) * Self.bar + 960 {
                        result[b].append(try XCTUnwrap(Int(try XCTUnwrap(project.mediaFile(region.media)).name)))
                    }
                }
            } else {
                for event in PlaybackPlan(compiling: project).tracks[0].events {
                    if case .noteOn = event.kind, Int(event.tick / Self.bar) < count {
                        result[Int(event.tick / Self.bar)].append(Int(event.pitch))
                    }
                }
            }
            return result.map { $0.sorted() }
        }
    }

    private static let kinds: [TrackKind] = [.audio, .instrument]

    /// Two takes of bar 1 (0, 1), two of bar 2 (2, 3) and a run over both bars (4): two folders,
    /// and the run, in the first of them, sounds over both.
    private func twoFoldersAndARun(_ kind: TrackKind) throws -> Takes {
        var s = try Takes(kind)
        for bars in [0..<1, 0..<1, 1..<2, 1..<2, 0..<2] { try s.record(bars) }
        XCTAssertEqual(try s.folders(), [[0, 1, 4], [2, 3]])
        XCTAssertEqual(try s.heard(2), [[4], [4]])
        return s
    }

    func testATakeLeftAloneInItsFolderNeverSoundsAgainstAnotherFoldersChoice() throws {
        for kind in Self.kinds {
            var s = try twoFoldersAndARun(kind)
            try s.remove(3)
            XCTAssertEqual(try s.heard(2), [[4], [4]], "\(kind): the run alone, as before")
            XCTAssertEqual(try s.folders(), [[0, 1, 4, 2]], "\(kind): the take left over keeps its lane")
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(s.project)), s.project)
            try s.choose(2, 1..<2)
            XCTAssertEqual(try s.heard(2), [[4], [2]], "\(kind): and can be chosen")

            // Where nothing else is chosen it sounds, as the last take of any folder does.
            s = try twoFoldersAndARun(kind)
            try s.choose(3, 1..<2)
            try s.remove(3)
            XCTAssertEqual(try s.heard(2), [[4], [2]], "\(kind)")

            // The first folder thinned out instead: the run goes over as the upper lane.
            s = try twoFoldersAndARun(kind)
            try s.choose(3, 1..<2)
            try s.remove(0)
            try s.remove(1)
            XCTAssertEqual(try s.folders(), [[4, 2, 3]], "\(kind)")
            XCTAssertEqual(try s.heard(2), [[4], [3]], "\(kind)")
        }
    }

    /// A loop take of one pass more than a folder holds goes on in a second one. Its newest pass
    /// deleted, the pass left there stays silent under the chosen one, and stays a lane: also when
    /// the first folder has been filled up again, by a cut through one of its takes.
    func testDeletingAPassOfALongLoopTakeLeavesTheChosenPassAlone() throws {
        for kind in Self.kinds {
            for full in [false, true] {
                var s = try Takes(kind)
                for _ in 0...TakeGroup.maximumTakes { try s.record(0..<1) }
                if full {
                    let cut = kind == .audio
                        ? Command.splitRegion(track: s.track, RegionID(s.ids[0]), at: 1_920, newID: RegionID())
                        : Command.splitPlacement(track: s.track, PlacementID(s.ids[0]), at: 1_920, head: ClipID(), tail: ClipID(), placement: PlacementID())
                    try cut.apply(to: &s.project)
                }
                XCTAssertEqual(try s.held().takeGroups.map(\.takes.count), [full ? 64 : 63, 2])
                try s.choose(9, 0..<1)
                XCTAssertEqual(try s.heard(1), [[9]])
                try s.remove(64)
                XCTAssertEqual(try s.heard(1), [[9]], "\(kind), full \(full): the chosen pass alone")
                XCTAssertEqual(try s.held().takeGroups.map(\.takes.count), full ? [63, 2] : [64], "\(kind)")
                XCTAssertNotNil(try s.held().takeGroup(holding: s.ids[63]), "\(kind), full \(full): the pass left over keeps its lane")
                try s.choose(63, 0..<1)
                XCTAssertEqual(try s.heard(1), [[63]], "\(kind), full \(full)")
                XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(s.project)), s.project)
            }
        }
    }

    /// Three folders over one bar: the pass left alone in the last goes to the one before it, so
    /// the lanes keep their order.
    func testAPassLeftAloneJoinsTheNearestFolder() throws {
        var s = try Takes(.audio)
        for _ in 0..<(2 * TakeGroup.maximumTakes) { try s.record(0..<1) }
        XCTAssertEqual(try s.held().takeGroups.map(\.takes.count), [63, 63, 2])
        try s.choose(9, 0..<1)
        try s.remove(127)
        XCTAssertEqual(try s.folders().flatMap { $0 }, Array(0..<127))
        XCTAssertEqual(try s.held().takeGroups.map(\.takes.count), [63, 64])
        XCTAssertEqual(try s.heard(1), [[9]])
    }

    /// A folder whose comp has as many stretches as one may have takes the lane and no stretch
    /// more: a song with one too many would not open again.
    func testATakeLeftAloneNeverGivesACompTooManyStretches() throws {
        for kind in Self.kinds {
            var s = try twoFoldersAndARun(kind)
            // Every other tick of the run, from bar 1 into bar 3 of a run made longer.
            try s.setLength(4, bars: 2)
            let full = (0..<Tick(TakeGroup.maximumSegments)).map {
                CompSegment(start: Takes.bar - 512 + $0 * 2, end: Takes.bar - 512 + $0 * 2 + 1, take: s.ids[4])
            }
            s.project.tracks[0].takeGroups[0].comp = full
            XCTAssertNoThrow(try s.project.validate())
            try s.remove(3)
            XCTAssertEqual(try s.folders(), [[0, 1, 4, 2]], "\(kind)")
            XCTAssertEqual(try s.held().takeGroups[0].comp, full, "\(kind)")
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(s.project)), s.project, "\(kind): the saved song opens again")
        }
    }

    /// Unfolded, the takes of a full folder all lie loose and all sound. The next take recorded
    /// over them gives every one of them a lane again, however many there are, and is heard alone.
    func testATakeRecordedOverMoreLooseTakesThanAFolderHoldsIsHeardAlone() throws {
        for kind in Self.kinds {
            for loose in [63, 64, 70, 127] {
                var s = try Takes(kind)
                for _ in 0..<loose { try s.record(0..<1) }
                for folder in try s.held().takeGroups { try Command.removeTakeGroup(track: s.track, folder.id).apply(to: &s.project) }
                XCTAssertEqual(try s.heard(1), [Array(0..<loose)])
                let new = try s.record(0..<1)
                XCTAssertEqual(try s.heard(1), [[new]], "\(kind), \(loose) loose")
                XCTAssertEqual(try s.folders().flatMap { $0 }, Array(0...new), "\(kind), \(loose) loose: a lane for each, oldest first")
                try s.choose(5, 0..<1)
                XCTAssertEqual(try s.heard(1), [[5]], "\(kind), \(loose) loose")
                XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(s.project)), s.project)
            }
        }
    }

    /// The lanes under a track: every take once, oldest first, numbered from 1 through all its
    /// folders. "Take 7" is one take, for the eye and for VoiceOver.
    func testTheLanesOfAllFoldersAreNumberedThrough() throws {
        for kind in Self.kinds {
            var s = try Takes(kind)
            XCTAssertEqual(try s.held().takeLanes, [])
            try s.record(0..<1)
            XCTAssertEqual(try s.held().takeLanes, [], "a single part is no take yet")
            for _ in 1..<70 { try s.record(0..<1) }
            XCTAssertEqual(try s.folders().count, 2, "more takes than one folder holds")
            var lanes = try s.held().takeLanes
            XCTAssertEqual(lanes.map(\.number), Array(1...70), "\(kind)")
            XCTAssertEqual(lanes.map(\.take), s.ids, "\(kind)")
            for lane in lanes { XCTAssertEqual(try s.held().takeGroup(holding: lane.take)?.id, lane.group) }

            try s.remove(3)
            lanes = try s.held().takeLanes
            XCTAssertEqual(lanes.map(\.number), Array(1...69), "\(kind): no gap where one was removed")
            XCTAssertEqual(lanes.map(\.take), s.ids.enumerated().filter { $0.offset != 3 }.map(\.element), "\(kind)")
        }
    }

    /// One command can thin out two folders at once: a file deleted takes every take cut from it
    /// along. The two takes left over lie over one another, so they are one folder.
    func testTwoTakesLeftAloneOverOnePlaceShareAFolder() throws {
        var p = Project(tempo: 120)
        let track = TrackID()
        let gone = MediaFile(name: "Gone", path: "Media/gone.wav", frameCount: 96_000, sampleRate: 48_000)
        let run = MediaFile(name: "Run", path: "Media/run.wav", frameCount: 192_000, sampleRate: 48_000)
        let last = MediaFile(name: "Last", path: "Media/last.wav", frameCount: 96_000, sampleRate: 48_000)
        try Command.addTrack(id: track, name: "Vocal", kind: .audio, index: nil).apply(to: &p)
        for file in [gone, run, last] { try Command.addMedia(file).apply(to: &p) }
        for (file, start) in [(gone, 0), (gone, 0), (gone, 3_840), (last, 3_840), (run, 0)] as [(MediaFile, Tick)] {
            let region = RegionID()
            try Command.placeAudio(track: track, id: region, media: file.id, start: start).apply(to: &p)
            try Command.foldTake(track: track, take: region.rawValue, group: TakeGroupID()).apply(to: &p)
        }
        XCTAssertEqual(p.track(track)?.takeGroups.map(\.takes.count), [3, 2])
        try Command.removeMedia(gone.id).apply(to: &p)
        let vocal = try XCTUnwrap(p.track(track))
        XCTAssertEqual(vocal.takeGroups.map(\.takes.count), [2])
        XCTAssertEqual(vocal.playedRegions(in: p).map(\.media), [run.id], "the run alone, as before")
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(p)), p)
    }

    func testATakeIsNotMovedOntoAStretchChosenInAnotherFolder() throws {
        for kind in Self.kinds {
            var s = try twoFoldersAndARun(kind)
            try s.choose(3, 1..<2)
            XCTAssertEqual(try s.heard(3), [[4], [3], []])
            let before = s.project
            XCTAssertThrowsError(try s.move(3, toBar: 0), "\(kind): the run is chosen in bar 1") {
                XCTAssertEqual(($0 as? CommandError)?.sentence,
                               "Not done: another take is selected there. Choose a free stretch or unfold the takes first.")
            }
            XCTAssertEqual(s.project, before)
            try s.move(3, toBar: 2)
            XCTAssertEqual(try s.heard(3), [[4], [], [3]], "\(kind): a free place takes it")
            XCTAssertEqual(try s.folders(), [[0, 1, 4], [2, 3]])
        }
    }

    /// A part laid over the takes by hand sounds along until a take is recorded over it. Then it is
    /// a take like the others: heard only where no folder has chosen one, not only not its own.
    func testAPartThatBecomesATakeLeavesWhatAnotherFolderChose() throws {
        for kind in Self.kinds {
            var s = try Takes(kind)
            for bars in [0..<2, 0..<2, 2..<4, 2..<4] { try s.record(bars) }
            try s.record(0..<3, folded: false)
            XCTAssertEqual(try s.heard(4), [[1, 4], [1, 4], [3, 4], [3]])
            try s.record(2..<3)
            XCTAssertEqual(try s.folders(), [[0, 1], [2, 3, 4, 5]], "\(kind)")
            XCTAssertEqual(try s.heard(4), [[1], [1], [5], [3]], "\(kind)")
        }
    }

    /// Trimmed, a take keeps its choice past its new end for the day it is drawn out again. A take
    /// chosen there in the meantime, in whichever folder, goes on sounding alone.
    func testATakeDrawnOutAgainStaysSilentUnderATakeChosenThereSince() throws {
        for kind in Self.kinds {
            var s = try Takes(kind)
            try s.record(0..<4)
            try s.record(0..<2)
            try s.choose(0, 0..<2)
            XCTAssertEqual(try s.heard(4), [[0], [0], [0], [0]])
            try s.setLength(0, bars: 2)
            XCTAssertEqual(try s.heard(4), [[0], [0], [], []])
            try s.record(2..<4)
            try s.record(2..<4)
            XCTAssertEqual(try s.folders(), [[0, 1], [2, 3]], "\(kind)")
            try s.setLength(0, bars: 4)
            XCTAssertEqual(try s.heard(4), [[0], [0], [3], [3]], "\(kind)")

            // Chosen by nobody else meanwhile, it sounds there again: also when it was left alone
            // in its folder and went over to another.
            s = try Takes(kind)
            for bars in [0..<1, 0..<1, 1..<4, 1..<2] { try s.record(bars) }
            try s.choose(2, 1..<4)
            try s.setLength(2, bars: 1)
            try s.record(0..<2)
            try s.remove(3)
            XCTAssertEqual(try s.folders(), [[0, 1, 4, 2]], "\(kind)")
            try s.setLength(2, bars: 3)
            XCTAssertEqual(try s.heard(4), [[4], [4], [2], [2]], "\(kind)")
        }
    }

    /// What a trim has hidden is not heard, so it takes no place: a take that joins the folder
    /// goes on sounding there.
    func testAHiddenChoiceDoesNotSilenceATakeThatJoinsTheFolder() throws {
        for kind in Self.kinds {
            var s = try Takes(kind)
            try s.record(0..<8)
            try s.record(0..<4)
            try s.choose(0, 0..<4)
            try s.setLength(0, bars: 4)
            try s.record(4..<8)
            XCTAssertEqual(try s.heard(8), [[0], [0], [0], [0], [2], [2], [2], [2]])
            // Recorded across the seam, the new take brings the loose one into the folder of the trimmed one.
            try s.record(3..<5)
            XCTAssertEqual(try s.folders(), [[0, 1, 2, 3]])
            XCTAssertEqual(try s.heard(8), [[0], [0], [0], [3], [3], [2], [2], [2]], "\(kind)")
            try s.setLength(0, bars: 8)
            XCTAssertEqual(try s.heard(8), [[0], [0], [0], [3], [3], [2], [2], [2]], "\(kind): drawn out again, it takes nothing back")
        }
    }

    /// Nor does it stand in the way of a move, on either side: a take goes where nothing is heard,
    /// and what a trim has hidden of the moved one yields to a take chosen where it would come to lie.
    func testAHiddenChoiceDoesNotRefuseAMove() throws {
        for kind in Self.kinds {
            var s = try Takes(kind)
            try s.record(0..<4)
            try s.record(0..<2)
            try s.setLength(0, bars: 2)
            XCTAssertEqual(try s.heard(4), [[1], [1], [], []])
            try s.move(1, toBar: 2)
            XCTAssertEqual(try s.heard(4), [[], [], [1], [1]], "\(kind)")
            try s.setLength(0, bars: 4)
            XCTAssertEqual(try s.heard(4), [[], [], [1], [1]], "\(kind): drawn out again, it stays silent under the moved take")

            s = try Takes(kind)
            for bars in [0..<4, 0..<2, 4..<6, 4..<6] { try s.record(bars) }
            try s.choose(0, 0..<2)
            try s.setLength(0, bars: 2)
            try s.move(0, toBar: 2)
            XCTAssertEqual(try s.heard(6), [[], [], [0], [0], [3], [3]], "\(kind)")
            try s.setLength(0, bars: 4)
            XCTAssertEqual(try s.heard(6), [[], [], [0], [0], [3], [3]], "\(kind)")
        }
    }

    /// What a trim has hidden of a take moves with it, and sounds when it is drawn out again there.
    func testAHiddenChoiceMovesWithItsTake() throws {
        for kind in Self.kinds {
            var s = try Takes(kind)
            for bars in [0..<1, 0..<3] { try s.record(bars) }
            try s.setLength(1, bars: 1)
            try s.move(1, toBar: 2)
            XCTAssertEqual(try s.heard(5), [[], [], [1], [], []], "\(kind)")
            try s.setLength(1, bars: 3)
            XCTAssertEqual(try s.heard(5), [[], [], [1], [1], [1]], "\(kind)")
        }
    }

    /// A new take joins the folder heard where it was recorded, not one that only has a hidden
    /// choice there.
    func testATakeJoinsTheFolderHeardWhereItWasRecorded() throws {
        for kind in Self.kinds {
            var s = try Takes(kind)
            for bars in [0..<2, 0..<2] { try s.record(bars) }
            try s.setLength(1, bars: 1)
            for bars in [2..<3, 2..<3] { try s.record(bars) }
            XCTAssertEqual(try s.heard(3), [[1], [], [3]])
            try s.record(1..<3)
            XCTAssertEqual(try s.folders(), [[0, 1], [2, 3, 4]], "\(kind)")
            XCTAssertEqual(try s.heard(3), [[1], [4], [4]], "\(kind)")
        }
    }

    /// The folder a take lies in is a matter of its lane, not of its sound: the same choices play
    /// the same pieces, with the same crossfades, whether one folder holds the takes or two; and
    /// the exports carry them the same way.
    func testTheSameChoicesSoundTheSameFromOneFolderOrTwo() throws {
        var seed: UInt64 = 29_122_026
        func next(_ range: ClosedRange<Int>) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + Int((seed >> 33) % UInt64(range.count))
        }
        var cuts = 0
        for round in 0..<60 {
            var s = try Takes(.audio)
            for _ in 0..<4 { try s.record(0..<4, folded: false) }
            // One take trimmed: what is chosen of it past its end is a gap in both songs.
            try s.setLength(3, bars: next(2...4))
            var whole: [CompSegment] = [], parts: [[CompSegment]] = [[], []], at: Tick = 0
            while at < 4 * Takes.bar {
                let end = Swift.min(at + Tick(next(1...16)) * 240, 4 * Takes.bar), take = next(0...4)
                if take < 4 {
                    let segment = CompSegment(start: at, end: end, take: s.ids[take])
                    if let last = whole.last, last.end == at, last.take != segment.take, (last.take == s.ids[0] || last.take == s.ids[1]) != (take < 2) { cuts += 1 }
                    whole.append(segment)
                    parts[take / 2].append(segment)
                }
                at = end
            }
            var one = s.project, two = s.project
            one.tracks[0].takeGroups = [TakeGroup(takes: s.ids, comp: TakeComp.merged(whole))]
            two.tracks[0].takeGroups = [TakeGroup(takes: Array(s.ids[..<2]), comp: TakeComp.merged(parts[0])),
                                        TakeGroup(takes: Array(s.ids[2...]), comp: TakeComp.merged(parts[1]))]
            for song in [one, two] { XCTAssertNoThrow(try song.validate()) }
            XCTAssertEqual(two.tracks[0].playedRegions(in: two), one.tracks[0].playedRegions(in: one), "round \(round)")
            for rate in [OTIOExport.FrameRate.fps25, .fps60] {
                XCTAssertEqual(OTIOExport.lanes(for: two, rate: rate), OTIOExport.lanes(for: one, rate: rate), "round \(round), \(rate)")
            }
        }
        XCTAssertGreaterThan(cuts, 60, "enough cuts between the two folders to tell")
    }

    /// Two halves of one recording side by side run on, also from two folders: nothing fades there.
    func testARecordingRunsOnFromOneFolderIntoTheNext() throws {
        var s = try Takes(.audio)
        for _ in 0..<2 { try s.record(0..<2) }
        let half = RegionID()
        try Command.splitRegion(track: s.track, RegionID(s.ids[1]), at: Takes.bar, newID: half).apply(to: &s.project)
        let track = try s.held()
        XCTAssertEqual(track.takeGroups.map(\.takes), [[s.ids[0], s.ids[1], half.rawValue]])
        let played = track.playedRegions(in: s.project)
        XCTAssertEqual(played.map(\.id.rawValue), [s.ids[1], half.rawValue])
        XCTAssertTrue(played.allSatisfy { $0.fadeIn == nil && $0.fadeOut == nil })
        var apart = s.project
        let other = MediaFile(name: "x", path: "Media/x.wav", frameCount: Takes.frames, sampleRate: 48_000)
        try Command.addMedia(other).apply(to: &apart)
        let spare = RegionID()
        try Command.placeAudio(track: s.track, id: spare, media: other.id, start: Takes.bar).apply(to: &apart)
        apart.tracks[0].takeGroups = [TakeGroup(takes: [s.ids[0], s.ids[1]], comp: [CompSegment(start: 0, end: Takes.bar, take: s.ids[1])]),
                                      TakeGroup(takes: [spare.rawValue, half.rawValue],
                                                comp: [CompSegment(start: Takes.bar, end: 2 * Takes.bar, take: half.rawValue)])]
        XCTAssertNoThrow(try apart.validate())
        XCTAssertEqual(apart.tracks[0].playedRegions(in: apart), played)

        // A song saved with two folders that both sound at the cut: the recording still runs on.
        var both = apart
        both.tracks[0].takeGroups = [TakeGroup(takes: [s.ids[0], spare.rawValue],
                                               comp: [CompSegment(start: 0, end: Takes.bar, take: s.ids[0]),
                                                      CompSegment(start: Takes.bar, end: 2 * Takes.bar, take: spare.rawValue)]),
                                     TakeGroup(takes: [s.ids[1], half.rawValue],
                                               comp: [CompSegment(start: 0, end: Takes.bar, take: s.ids[1]),
                                                      CompSegment(start: Takes.bar, end: 2 * Takes.bar, take: half.rawValue)])]
        XCTAssertNoThrow(try both.validate())
        XCTAssertEqual(both.tracks[0].playedRegions(in: both).filter { [s.ids[1], half.rawValue].contains($0.id.rawValue) }, played)
    }

    /// A lane shows a take as used where it is heard: a choice a trim has hidden is not shown.
    func testALaneShowsWhatIsHeardOfATake() throws {
        let take = UUID(), other = UUID()
        let comp = [CompSegment(start: 0, end: 100, take: take), CompSegment(start: 100, end: 200, take: other),
                    CompSegment(start: 200, end: 300, take: take), CompSegment(start: 300, end: 400, take: take)]
        XCTAssertEqual(TakeComp.chosen(take, in: comp, within: 50..<250), [50..<100, 200..<250])
        XCTAssertEqual(TakeComp.chosen(take, in: comp, within: 100..<200), [])
        XCTAssertEqual(TakeComp.chosen(other, in: comp, within: 0..<400), [100..<200])
    }

    /// A take whose start was trimmed goes back toward the start of the song: what the trim has
    /// hidden before it does not refuse the move, and is gone where it would lie before bar 1.
    func testATrimmedTakeMovesBackToTheStartOfTheSong() throws {
        for kind in Self.kinds {
            var s = try Takes(kind)
            for bars in [2..<3, 2..<3, 0..<4] { try s.record(bars) }
            XCTAssertEqual(try s.folders(), [[0, 1, 2]])
            try s.trimStart(2, toBar: 2)
            XCTAssertEqual(try s.heard(4), [[], [], [2], [2]], "\(kind)")
            try s.move(2, toBar: 0)
            XCTAssertEqual(try s.heard(4), [[2], [2], [], []], "\(kind): heard whole at bar 1")
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(s.project)), s.project)
            // The part before the trim is there again when the start is drawn out, as far as the song goes.
            try s.move(2, toBar: 1)
            try s.trimStart(2, toBar: 0)
            XCTAssertEqual(try s.heard(4), [[2], [2], [2], []], "\(kind)")
        }
    }

    /// A take heard to its end is heard to its new end when it is made longer, and to its new start
    /// when that is drawn earlier: drawn, and not silent. Where another take is heard, that one stays.
    func testATakeMadeLongerIsHeardToItsNewEdge() throws {
        for kind in Self.kinds {
            var s = try Takes(kind)
            for bars in [0..<2, 0..<4] { try s.record(bars) }
            try s.setLength(1, bars: 2)
            try s.choose(0, 0..<2)
            try s.choose(1, 0..<2)
            // Its choice ends with the two bars it had; the hidden one was taken by nobody, but was
            // cleared here to be sure the edge is what counts.
            var track = try s.held()
            track.takeGroups[0].comp = [CompSegment(start: 0, end: 2 * Takes.bar, take: s.ids[1])]
            s.project.tracks[0] = track
            try s.setLength(1, bars: 4)
            XCTAssertEqual(try s.heard(4), [[1], [1], [1], [1]], "\(kind): drawn out, it sounds to its end")

            // Not chosen at its end, it stays silent past it.
            s = try Takes(kind)
            for bars in [0..<4, 0..<2] { try s.record(bars) }
            try s.setLength(0, bars: 2)
            track = try s.held()
            track.takeGroups[0].comp = [CompSegment(start: 0, end: Takes.bar, take: s.ids[0]),
                                        CompSegment(start: Takes.bar, end: 2 * Takes.bar, take: s.ids[1])]
            s.project.tracks[0] = track
            try s.setLength(0, bars: 4)
            XCTAssertEqual(try s.heard(4), [[0], [1], [], []], "\(kind): the other take was heard at its end")

            // The start, drawn earlier; and what is heard there already stays heard.
            s = try Takes(kind)
            for bars in [2..<4, 0..<4] { try s.record(bars) }
            try s.trimStart(1, toBar: 2)
            track = try s.held()
            track.takeGroups[0].comp = [CompSegment(start: 2 * Takes.bar, end: 4 * Takes.bar, take: s.ids[1])]
            s.project.tracks[0] = track
            let apart = s
            try s.trimStart(1, toBar: 0)
            XCTAssertEqual(try s.heard(4), [[1], [1], [1], [1]], "\(kind): its start drawn out, it sounds from there")
            if kind == .audio {
                XCTAssertEqual(try s.held().takeGroups[0].comp, [CompSegment(start: 0, end: 4 * Takes.bar, take: s.ids[1])],
                               "and nothing is chosen past its end")
            }
            s = apart
            for bars in [0..<1, 0..<1] { try s.record(bars) }
            try s.trimStart(1, toBar: 0)
            XCTAssertEqual(try s.heard(4), [[3], [1], [1], [1]], "\(kind): beside the take heard in bar 1")
        }
    }

    /// Repeat the Clip on a folded take: every repeat sounds.
    func testARepeatedTakeSoundsInEveryBar() throws {
        var s = try Takes(.instrument)
        for bars in [0..<2, 0..<2] { try s.record(bars) }
        let clip = try XCTUnwrap(try s.held().placements.first { $0.id.rawValue == s.ids[1] }).clip
        let steps = try ClipLength.commands(for: clip, bars: 8, repeating: true, in: s.project).get()
        for step in steps { try step.apply(to: &s.project) }
        XCTAssertEqual(try s.heard(8), [[Int]](repeating: [1], count: 8))
    }

    /// One clip placed twice grows in both places: where the first copy reaches the second, the second
    /// is heard and goes on.
    func testTwoCopiesOfOneClipGrowBesideEachOther() throws {
        var s = try Takes(.instrument)
        for bars in [0..<1, 0..<1, 2..<3, 2..<3] { try s.record(bars) }
        let clip = try XCTUnwrap(try s.held().placements.first { $0.id.rawValue == s.ids[1] }).clip
        var track = try s.held()
        let copy = try XCTUnwrap(track.placements.firstIndex { $0.id.rawValue == s.ids[3] })
        track.placements[copy].clip = clip
        s.project.tracks[0] = track
        XCTAssertEqual(try s.heard(6), [[1], [], [1], [], [], []])
        // The clip editor stops at the next clip; a command does not.
        try Command.setClipLength(clip, length: 4 * Takes.bar).apply(to: &s.project)
        try Command.addNotes(clip, (1...3).map { Note(pitch: 1, start: Tick($0) * Takes.bar + 960, length: 480) }).apply(to: &s.project)
        XCTAssertEqual(try s.heard(7), [[1], [1], [1], [1], [1], [1], []])
        XCTAssertEqual(try s.held().takeGroups.map(\.comp), [[CompSegment(start: 0, end: 2 * Takes.bar, take: s.ids[1])],
                                                             [CompSegment(start: 2 * Takes.bar, end: 6 * Takes.bar, take: s.ids[3])]])
    }

    /// A recording at its own speed gets longer in bars at a faster tempo: heard to its end, it is
    /// heard to its end at every tempo, and the cuts between takes stay on their bars.
    func testATakeIsHeardToItsEndAtEveryTempo() throws {
        func ends(_ p: Project, _ track: TrackID) throws -> [Double] {
            let held = try XCTUnwrap(p.track(track))
            return held.playedRegions(in: p).map { Double($0.offset + $0.length) / 48_000 }
        }
        var s = try Takes(.audio)
        for bars in [0..<4, 0..<4] { try s.record(bars) }
        try s.choose(0, 0..<2)
        let edits: [(String, Command)] = [
            ("faster", .setTempo(bpm: 150)), ("slower", .setTempo(bpm: 90)), ("much faster", .setTempo(bpm: 180)),
            ("a change under it", .setTempoChange(at: Takes.bar, bpm: 200)), ("a ramp to it", .setTempoCurve(at: Takes.bar, curve: .linear)),
            ("without the change", .removeTempoChange(at: Takes.bar)), ("as recorded", .setTempo(bpm: 120)),
        ]
        for (name, edit) in edits {
            try edit.apply(to: &s.project)
            let played = try s.held().playedRegions(in: s.project)
            XCTAssertEqual(played.count, 2, name)
            XCTAssertEqual(try XCTUnwrap(ends(s.project, s.track).last), 8, accuracy: 0.001, "\(name): the end of the recording")
            let cut = try XCTUnwrap(s.held().takeGroups.first).comp.map(\.end).first
            XCTAssertEqual(cut, 2 * Takes.bar, "\(name): the cut stays on its bar")
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(s.project)), s.project, name)
        }
        // As a followed clock or Flow plays it: as if that tempo had been set, and the song untouched.
        for bpm in [90.0, 150, 240] {
            var played = s.project, set = s.project
            played.tempo = bpm
            try Command.setTempo(bpm: bpm).apply(to: &set)
            XCTAssertEqual(played.keepingTakeEnds(of: s.project), set, "\(bpm)")
        }
        XCTAssertEqual(s.project.keepingTakeEnds(of: s.project), s.project)
        // Set to follow the tempo at half its speed, the last take fills twice the bars.
        try Command.setRegionWarp(track: s.track, RegionID(s.ids[1]), nativeBPM: 240, followsTempo: true).apply(to: &s.project)
        let last = try XCTUnwrap(try s.held().playedRegions(in: s.project).last)
        XCTAssertEqual(try XCTUnwrap(Arranging.end(of: last, in: s.project)), 8 * Takes.bar)
    }

    /// A faster tempo lets a take sound on, up to the next one. It never comes back behind that one.
    func testAtAFasterTempoATakeEndsWhereTheNextOneIsHeard() throws {
        var s = try Takes(.audio)
        for bars in [0..<2, 1..<3] { try s.record(bars) }
        try s.choose(0, 0..<2)
        XCTAssertEqual(try s.heard(3), [[0], [0], [1]])
        try Command.setRegionWarp(track: s.track, RegionID(s.ids[1]), nativeBPM: 120, followsTempo: true).apply(to: &s.project)
        try Command.setTempo(bpm: 240).apply(to: &s.project)
        let span = try XCTUnwrap(s.project.takeSpan(s.ids[0], on: try s.held()))
        XCTAssertEqual(span, 0..<(4 * Takes.bar), "the first lasts four bars now")
        XCTAssertEqual(try s.heard(5), [[0], [0], [1], [], []])
        // Drawn out by hand it is wanted there, and is heard on both sides of the other take.
        try Command.setRegionWarp(track: s.track, RegionID(s.ids[0]), nativeBPM: 60, followsTempo: true).apply(to: &s.project)
        try Command.setRegionWarp(track: s.track, RegionID(s.ids[0]), nativeBPM: 120, followsTempo: true).apply(to: &s.project)
        XCTAssertEqual(try s.held().takeGroups.first?.comp.count, 2)
    }

    /// A take moved to where the song is faster lasts more bars there, and is heard to its end.
    func testATakeMovedIntoAFasterPartIsHeardToItsEnd() throws {
        var s = try Takes(.audio)
        for bars in [0..<2, 0..<2] { try s.record(bars) }
        try Command.setTempoChange(at: 4 * Takes.bar, bpm: 240).apply(to: &s.project)
        try s.move(1, toBar: 4)
        XCTAssertEqual(try s.heard(9), [[], [], [], [], [1], [1], [1], [1], []])
        try s.move(1, toBar: 0)
        XCTAssertEqual(try s.heard(9), [[1], [1], [], [], [], [], [], [], []])
    }

    /// A folder whose comp has as many stretches as one may have takes no more for a take that got
    /// longer: with one too many the song would not open again.
    func testALongerTakeNeverGivesACompTooManyStretches() throws {
        for kind in Self.kinds {
            var s = try Takes(kind)
            for bars in [0..<4, 0..<2] { try s.record(bars) }
            try s.setLength(1, bars: 1)
            let full = [CompSegment(start: 0, end: Takes.bar, take: s.ids[1])] + (1..<Tick(TakeGroup.maximumSegments)).map {
                CompSegment(start: Takes.bar + $0 * 2, end: Takes.bar + $0 * 2 + 1, take: s.ids[0])
            }
            s.project.tracks[0].takeGroups[0].comp = full
            XCTAssertNoThrow(try s.project.validate())
            try s.setLength(1, bars: 2)
            XCTAssertEqual(try s.held().takeGroups[0].comp, full, "\(kind)")
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(s.project)), s.project, "\(kind): the saved song opens again")
        }
    }

    /// A take cut in two and joined again is heard as before, also while its folder goes on: moved
    /// away from the takes it was recorded with, with an ordinary part beside it, or half of it chosen.
    func testJoiningTheHalvesOfATakeChangesNothingThatIsHeard() throws {
        for kind in Self.kinds {
            var s = try Takes(kind)
            for bars in [0..<2, 0..<2, 0..<2] { try s.record(bars) }
            try s.move(2, toBar: 4)
            try s.choose(1, 0..<1)
            let before = try s.heard(6)
            XCTAssertEqual(before, [[1], [], [], [], [2], [2]], "\(kind)")
            let tail = try s.split(2, atBar: 5)
            for half in [2, tail] {
                var joined = s
                try XCTUnwrap(joined.joining(half), "\(kind): offered").apply(to: &joined.project)
                XCTAssertEqual(try joined.heard(6), before, "\(kind)")
                XCTAssertEqual(try joined.folders(), [[0, 1, 2]], "\(kind): one lane again")
                XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(joined.project)), joined.project)
            }
        }
    }

    /// An ordinary clip joined with a take that lies beside it: one take, heard whole, in the folder
    /// the take was in, whichever of the two comes first, and no rejected take sounds again.
    func testAnOrdinaryClipJoinsATakeInItsFolder() throws {
        for (first, second) in [(true, false), (false, true)] {
            var s = try Takes(.instrument)
            for bars in [0..<1, 0..<1] { try s.record(bars) }
            try s.move(1, toBar: 4)
            XCTAssertEqual(try s.heard(6), [[], [], [], [], [1], []])
            if first { try s.record(3..<4, folded: false) }
            if second { try s.record(5..<6, folded: false) }
            let before = try s.heard(6)
            try XCTUnwrap(s.joining(1)).apply(to: &s.project)
            XCTAssertEqual(try s.heard(6), before)
            let track = try s.held()
            XCTAssertEqual(track.takeGroups.map(\.takes.count), [2], "the rejected take keeps its lane")
            XCTAssertEqual(track.placements.count, 2)
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(s.project)), s.project)
        }
    }

    /// Consolidate is offered by what is heard: a choice a trim has hidden does not stand in its way.
    func testConsolidateIsOfferedByWhatIsHeard() throws {
        for kind in Self.kinds {
            var s = try Takes(kind)
            for bars in [0..<4, 0..<1] { try s.record(bars) }
            try s.choose(0, 0..<1)
            try s.move(1, toBar: 6)
            if kind == .audio {
                try s.setLength(0, bars: 3)
            } else {
                // Drawn out by an empty bar and back again: no note is hidden, a choice is.
                let clip = try XCTUnwrap(try s.held().placements.first { $0.id.rawValue == s.ids[0] }).clip
                for length in [5, 4] { try Command.setClipLength(clip, length: Tick(length) * Takes.bar).apply(to: &s.project) }
            }
            let before = try s.heard(8), track = try s.held()
            let span = try XCTUnwrap(s.project.takeSpan(s.ids[0], on: track))
            XCTAssertGreaterThan(try XCTUnwrap(track.takeGroups.first?.comp.first { $0.take == s.ids[0] }).end, span.upperBound, "a hidden choice")
            try s.split(0, atBar: 1)
            try XCTUnwrap(s.joining(0), "\(kind)").apply(to: &s.project)
            XCTAssertEqual(try s.heard(8), before, "\(kind)")
        }
    }

    /// The halves of a recording join again where they are heard only in part, as long as their
    /// folder goes on: what was chosen of either half stays chosen.
    func testHalvesHeardInPartJoinInAFolderThatGoesOn() throws {
        var s = try Takes(.audio)
        for bars in [0..<4, 0..<4] { try s.record(bars) }
        try s.choose(0, 1..<3)
        let before = try s.heard(4)
        XCTAssertEqual(before, [[1], [0], [0], [1]])
        try s.join(1, s.split(1, atBar: 2))
        XCTAssertEqual(try s.heard(4), before)
        XCTAssertEqual(try s.folders(), [[0, 1]])
        // With the other take moved away Consolidate offers it, for a recording. The notes of two
        // clips would be one list, with the rejected ones in it: not offered there.
        for kind in Self.kinds {
            s = try Takes(kind)
            for bars in [0..<4, 0..<4] { try s.record(bars) }
            try s.move(1, toBar: 8)
            try s.choose(0, 1..<3)
            try s.split(0, atBar: 2)
            let before = try s.heard(12), offered = try s.joining(0)
            XCTAssertEqual(offered != nil, kind == .audio, "\(kind)")
            try offered?.apply(to: &s.project)
            XCTAssertEqual(try s.heard(12), before, "\(kind)")
        }
    }

    /// A recording cut anywhere and joined again plays every frame it played, also at a tempo at
    /// which the end of a part rounds a tick short of the cut, or short of where the whole ends.
    func testACutRecordingJoinsWithoutAGapAtAnyTempo() throws {
        var short = 0, moved = 0
        for (round, tempo) in [97.3, 113.0, 133.7, 171.1].enumerated() {
            var s = try Takes(.audio)
            for bars in [0..<4, 0..<4] { try s.record(bars) }
            try Command.setTempo(bpm: tempo).apply(to: &s.project)
            try s.move(0, toBar: 16)
            let whole = try s.held().playedRegions(in: s.project)
            XCTAssertEqual(whole.map(\.length), [4 * Takes.frames])
            let end = try XCTUnwrap(whole.first.flatMap { Arranging.end(of: $0, in: s.project) })
            for step in 1...60 {
                let at = Tick(step) * end / 61 + Tick(round)
                var cut = s
                let tail = RegionID()
                try Command.splitRegion(track: s.track, RegionID(s.ids[1]), at: at, newID: tail).apply(to: &cut.project)
                let halves = try cut.held().regions.filter { $0.id.rawValue == s.ids[1] || $0.id == tail }
                let ends = halves.map { Arranging.end(of: $0, in: cut.project) }
                if ends.first != at { short += 1 }
                if ends.last != end { moved += 1 }
                try XCTUnwrap(cut.joining(1), "\(tempo) BPM, tick \(at)").apply(to: &cut.project)
                XCTAssertEqual(try cut.held().playedRegions(in: cut.project), whole, "\(tempo) BPM, tick \(at)")
            }
        }
        XCTAssertGreaterThan(short, 0, "no cut rounded")
        XCTAssertGreaterThan(moved, 0, "no end moved")
    }

    /// Joined, a rejected take would sound again. Consolidate is not offered then, and the command
    /// says why and leaves the song as it was.
    func testJoiningIsRefusedWhereARejectedTakeWouldSoundAgain() throws {
        func refused(_ s: Takes, _ parts: [Int], _ reason: String, line: UInt = #line) throws {
            for part in parts { XCTAssertNil(try s.joining(part), line: line) }
            var copy = s.project
            let command = s.kind == .audio ? Command.consolidateRegions(track: s.track, parts.map { RegionID(s.ids[$0]) })
                                           : Command.consolidatePlacements(track: s.track, parts.map { PlacementID(s.ids[$0]) }, clip: ClipID())
            XCTAssertThrowsError(try command.apply(to: &copy), line: line) { error in
                XCTAssertTrue("\(error)".contains(reason), "\(error)", line: line)
            }
            XCTAssertEqual(copy, s.project, line: line)
        }
        for kind in Self.kinds {
            // The other take deleted: the two halves are a folder of their own, and one is rejected.
            var s = try Takes(kind)
            for bars in [0..<2, 0..<2] { try s.record(bars) }
            let tail = try s.split(1, atBar: 1)
            try s.choose(0, 1..<2)
            try s.remove(0)
            XCTAssertEqual(try s.heard(2), [[1], []], "\(kind)")
            try refused(s, [1, tail], "not heard whole")
        }
        // A take heard in part beside an ordinary clip, while its folder goes on: one list of notes.
        var s = try Takes(.instrument)
        for bars in [0..<1, 2..<4, 2..<4] { try s.record(bars) }
        try s.choose(1, 3..<4)
        try refused(s, [0, 2], "not heard whole")
        // Takes of two folders that both go on: the joined clip could stay in one of them only.
        s = try Takes(.instrument)
        for bars in [0..<1, 0..<1, 4..<5, 4..<5] { try s.record(bars) }
        try s.move(1, toBar: 8)
        try s.move(3, toBar: 9)
        XCTAssertEqual(try s.heard(10), [[], [], [], [], [], [], [], [], [1], [3]])
        try refused(s, [1, 3], "two folders")
    }

    /// The lane asks once which of its parts can be joined, and gets for each what each is offered.
    func testTheLaneKnowsWhichPartsJoin() throws {
        for kind in Self.kinds {
            var s = try Takes(kind)
            for bars in [0..<2, 0..<2, 4..<6, 7..<8] { try s.record(bars) }
            try s.split(2, atBar: 5)
            try s.split(1, atBar: 1)
            try s.choose(0, 0..<1)
            let track = try s.held()
            let joinable = kind == .audio ? Set(Arranging.joinable(in: track, project: s.project).map(\.rawValue))
                                          : Set(Arranging.joinable(in: track).map(\.rawValue))
            for take in s.ids.indices { XCTAssertEqual(joinable.contains(s.ids[take]), try s.joining(take) != nil, "\(kind), \(take)") }
            XCTAssertTrue(joinable.isSuperset(of: [s.ids[2], s.ids[4]]), "\(kind): the halves of a plain part")
            XCTAssertFalse(joinable.contains(s.ids[3]), "\(kind): alone")
        }
    }

    /// Record, choose, delete, move, trim, draw out and unfold in any order: no two folders ever
    /// choose one place, so one of their takes at most is heard there; a new take is heard alone
    /// over its whole span; and no edit silences a take it does not touch, or lets one sound.
    func testNoOrderOfEditsMakesTwoFoldersChooseOnePlace() throws {
        for kind in Self.kinds {
            for round in 0..<24 {
                var seed = UInt64(20_261_229 + round) &* 2_654_435_761
                func next(_ range: ClosedRange<Int>) -> Int {
                    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    return range.lowerBound + Int((seed >> 33) % UInt64(range.count))
                }
                let bars = [2, 3, 5][round % 3]
                var s = try Takes(kind)
                var alive: [Int] = [], steps: [String] = []
                for _ in 0..<40 {
                    let before = s, was = try s.heard(bars)
                    let roll = alive.count < 2 ? 0 : next(0...10)
                    let take = alive.isEmpty ? 0 : alive[next(0...(alive.count - 1))]
                    var removed: Int?, touched: Int?, recorded = 0..<0, chosen = 0..<0
                    do {
                        switch roll {
                        case 0...3:
                            let length = next(1...bars), start = next(0...(bars - length))
                            steps.append("record \(s.ids.count) over \(start)..<\(start + length)")
                            recorded = start..<(start + length)
                            alive.append(try s.record(recorded))
                        case 4, 5:
                            guard try s.held().takeGroup(holding: s.ids[take]) != nil,
                                  let span = s.project.takeSpan(s.ids[take], on: try s.held()) else { continue }
                            let from = Int(span.lowerBound / Takes.bar), to = Int(span.upperBound / Takes.bar)
                            let first = next(from...(to - 1)), last = next((first + 1)...to)
                            steps.append("choose \(take) over \(first)..<\(last)")
                            chosen = first..<last
                            try s.choose(take, chosen)
                        case 6, 7:
                            steps.append("remove \(take)")
                            try s.remove(take)
                            alive.removeAll { $0 == take }
                            removed = take
                        case 8:
                            let to = next(0...(bars - 1))
                            steps.append("move \(take) to \(to)")
                            try s.move(take, toBar: to)
                            touched = take
                        case 9:
                            let length = next(1...bars)
                            steps.append("\(take) as long as \(length)")
                            try s.setLength(take, bars: length)
                            touched = take
                        default:
                            guard let folder = try s.held().takeGroup(holding: s.ids[take]), next(0...3) == 0 else { continue }
                            steps.append("unfold the folder of \(take)")
                            try Command.removeTakeGroup(track: s.track, folder.id).apply(to: &s.project)
                        }
                    } catch {
                        s = before
                        steps.removeLast()
                        continue
                    }
                    let what = "\(kind), round \(round): " + steps.suffix(12).joined(separator: "; ")
                    let track = try s.held()
                    let comps = track.takeGroups.flatMap(\.comp).sorted { $0.start < $1.start }
                    XCTAssertFalse(zip(comps, comps.dropFirst()).contains { $0.end > $1.start }, what)
                    func foldered(_ takes: [Int]) -> [Int] { takes.filter { track.takeGroup(holding: s.ids[$0]) != nil } }
                    let now = try s.heard(bars)
                    for bar in 0..<bars {
                        let here = "bar \(bar), \(what)", (then, now) = (was[bar], now[bar])
                        XCTAssertLessThanOrEqual(foldered(now).count, 1, here)
                        if !recorded.isEmpty {
                            if recorded.contains(bar) {
                                XCTAssertEqual(now, [s.ids.count - 1], here)
                            } else if then.count < 2 {
                                XCTAssertEqual(now, then, here)
                            }
                        } else if !chosen.isEmpty {
                            XCTAssertEqual(chosen.contains(bar) ? foldered(now) : now, chosen.contains(bar) ? [take] : then, here)
                        } else if let removed {
                            let left = then.filter { $0 != removed }
                            XCTAssertEqual(foldered(left).isEmpty ? now.filter(left.contains) : now, left, here)
                        } else if let touched {
                            XCTAssertEqual(now.filter { $0 != touched }, then.filter { $0 != touched }, here)
                        }
                    }
                    XCTAssertNoThrow(try s.project.validate(), what)
                }
                XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(s.project)), s.project)
            }
        }
    }

    /// Cut, join, trim and draw out takes and their halves in any order: a cut and a join change
    /// nothing that is heard, and a part drawn out from an edge it is heard at is heard there,
    /// beside the takes chosen there and never over them.
    func testCutsJoinsAndLongerTakesKeepWhatIsHeard() throws {
        var cuts = 0, joins = 0, gains = 0
        for kind in Self.kinds {
            for round in 0..<32 {
                var seed = UInt64(20_261_230 + round) &* 2_654_435_761
                func next(_ range: ClosedRange<Int>) -> Int {
                    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    return range.lowerBound + Int((seed >> 33) % UInt64(range.count))
                }
                let bars = 8
                var s = try Takes(kind)
                for _ in 0...next(2...5) {
                    let length = next(1...5), start = next(0...(bars - length))
                    try s.record(start..<(start + length), folded: next(0...3) > 0)
                }
                var alive = Array(s.ids.indices), steps: [String] = []
                for _ in 0..<40 {
                    let before = s, was = try s.heard(bars), part = alive[next(0...(alive.count - 1))]
                    guard let old = s.project.takeSpan(s.ids[part], on: try s.held()) else { return XCTFail("a part without a span") }
                    let from = Int(old.lowerBound / Takes.bar), to = Int(old.upperBound / Takes.bar)
                    let track = try s.held(), folder = track.takeGroup(holding: s.ids[part])
                    let stored = folder.map { TakeComp.chosen(s.ids[part], in: $0.comp) } ?? [old]
                    let others = s.project.heardComps(of: track.takeGroups, on: track).joined().filter { $0.take != s.ids[part] }
                    var expected = was
                    do {
                        switch next(0...4) {
                        case 0:
                            guard to - from > 1 else { continue }
                            let bar = next((from + 1)...(to - 1))
                            steps.append("cut \(part) at \(bar)")
                            alive.append(try s.split(part, atBar: bar))
                            cuts += 1
                        case 1:
                            // With the part of the same recording that goes on after it: as offered, or named.
                            guard let on = alive.first(where: { other in
                                s.root(other) == s.root(part) && (try? s.held()).flatMap { s.project.takeSpan(s.ids[other], on: $0) }?.lowerBound == old.upperBound
                            }) else { continue }
                            steps.append("join \(part) and \(on)")
                            try s.join(part, on)
                            joins += 1
                        case 2:
                            guard let folder, to > from else { continue }
                            let first = next(from...(to - 1)), last = next((first + 1)...to)
                            steps.append("choose \(part) over \(first)..<\(last)")
                            try s.choose(part, first..<last)
                            expected = try s.heard(bars)
                            for bar in 0..<bars where bar < first || bar >= last { XCTAssertEqual(expected[bar], was[bar], "\(folder.id)") }
                        default:
                            let atEnd = next(0...1) == 0, line = atEnd ? next((from + 1)...bars) : next(0...(to - 1))
                            steps.append("\(atEnd ? "end" : "start") of \(part) to \(line)")
                            if atEnd { try s.setLength(part, bars: line - from) } else { try s.trimStart(part, toBar: line) }
                            guard let span = s.project.takeSpan(s.ids[part], on: try s.held()) else { return XCTFail("a part without a span") }
                            for bar in 0..<bars {
                                let middle = Tick(bar) * Takes.bar + 960, root = s.root(part)
                                let isGained = span.contains(middle) && !old.contains(middle), isLost = old.contains(middle) && !span.contains(middle)
                                let edge = atEnd ? old.upperBound - 1 : old.lowerBound
                                let sounds = folder == nil || (stored.contains { $0.contains(edge) || $0.contains(middle) }
                                                               && !others.contains { $0.range.contains(middle) })
                                if isGained, sounds { expected[bar] = (expected[bar] + [root]).sorted(); gains += 1 }
                                if isLost, stored.contains(where: { $0.contains(middle) }), let at = expected[bar].firstIndex(of: root) { expected[bar].remove(at: at) }
                            }
                        }
                    } catch {
                        s = before
                        steps.removeLast()
                        continue
                    }
                    let what = "\(kind), round \(round): " + steps.suffix(12).joined(separator: "; ")
                    let sounding = try s.heard(bars)
                    XCTAssertEqual(sounding, expected, what)
                    guard sounding == expected else { break }
                    let now = try s.held(), comps = now.takeGroups.flatMap(\.comp).sorted { $0.start < $1.start }
                    XCTAssertFalse(zip(comps, comps.dropFirst()).contains { $0.end > $1.start }, what)
                    let left = Set(now.regions.map(\.id.rawValue) + now.placements.map(\.id.rawValue))
                    alive.removeAll { !left.contains(s.ids[$0]) }
                }
                XCTAssertNoThrow(try s.project.validate())
                XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(s.project)), s.project)
            }
        }
        // Enough of each to mean something.
        XCTAssertGreaterThan(cuts, 150)
        XCTAssertGreaterThan(joins, 50)
        XCTAssertGreaterThan(gains, 50)
    }
}
