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
            if folded { try Command.foldTake(track: track, take: id, group: TakeGroupID()).apply(to: &project) }
            return number
        }

        func held() throws -> Track { try XCTUnwrap(project.track(track)) }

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

        /// The take's end trimmed, or drawn out again, to `bars` bars from its start.
        mutating func setLength(_ take: Int, bars: Int) throws {
            if kind == .audio {
                try Command.trimRegion(track: track, RegionID(ids[take]), offset: 0, length: bars * Self.frames).apply(to: &project)
            } else {
                let clip = try XCTUnwrap(try held().placements.first { $0.id.rawValue == ids[take] }).clip
                try Command.setClipLength(clip, length: Tick(bars) * Self.bar).apply(to: &project)
            }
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

    /// Record, choose, delete, move, trim, draw out and unfold in any order: no two folders ever
    /// choose one place, so one of their takes at most is heard there; a new take is heard alone
    /// over its whole span; and a deleted one changes nothing where another of them is heard.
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
                    var removed: Int?, recorded = 0..<0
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
                            try s.choose(take, first..<last)
                        case 6, 7:
                            steps.append("remove \(take)")
                            try s.remove(take)
                            alive.removeAll { $0 == take }
                            removed = take
                        case 8:
                            let to = next(0...(bars - 1))
                            steps.append("move \(take) to \(to)")
                            try s.move(take, toBar: to)
                        case 9:
                            let length = next(1...bars)
                            steps.append("\(take) as long as \(length)")
                            try s.setLength(take, bars: length)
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
                    let chosen = track.takeGroups.flatMap(\.comp).sorted { $0.start < $1.start }
                    XCTAssertFalse(zip(chosen, chosen.dropFirst()).contains { $0.end > $1.start }, what)
                    func foldered(_ takes: [Int]) -> [Int] { takes.filter { track.takeGroup(holding: s.ids[$0]) != nil } }
                    let now = try s.heard(bars)
                    for bar in 0..<bars {
                        XCTAssertLessThanOrEqual(foldered(now[bar]).count, 1, "bar \(bar), \(what)")
                        if recorded.contains(bar) { XCTAssertEqual(now[bar], [s.ids.count - 1], "bar \(bar), \(what)") }
                        if let removed, !foldered(was[bar].filter { $0 != removed }).isEmpty {
                            XCTAssertEqual(now[bar], was[bar].filter { $0 != removed }, "bar \(bar), \(what)")
                        }
                    }
                    XCTAssertNoThrow(try s.project.validate(), what)
                }
                XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(s.project)), s.project)
            }
        }
    }
}
