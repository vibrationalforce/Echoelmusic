import XCTest
import EchoelCore
@testable import EchoelEngine

final class PairedInputTakeTests: XCTestCase {
    private func write(_ group: PairedInputTake, first: Int, frames: Int, skip: Int = 0, stopWhileWriting: Bool = false) {
        let interleaved = (first..<(first + frames)).flatMap { frame in
            (0..<4).map { input in Float(100 * (input + 1) + frame) }
        }
        XCTAssertTrue(group.beginBlock())
        if stopWhileWriting {
            group.stop()
            XCTAssertFalse(group.isStopped)
        }
        interleaved.withUnsafeBufferPointer { block in
            guard let base = block.baseAddress else { return XCTFail("fixture missing") }
            func lane(_ channel: Int) -> PairedInputTake.Source {
                .init(first: base + channel, stride: 4, frames: frames)
            }
            group.append(lane(2), lane(3), lane(0), lane(1), frames: frames, skipping: skip,
                         positionAfterBlock: Int64(first + frames + 1_000), playedAfterBlock: Int64(first + frames + 2_000))
        }
        group.endBlock()
    }

    private func read(_ group: PairedInputTake, frames: Int) -> [Float] {
        var out = [Float](repeating: 0, count: frames * 4)
        let count = out.withUnsafeMutableBufferPointer { pointer in
            pointer.baseAddress.map { group.read(into: $0, frames: frames) } ?? 0
        }
        return Array(out.prefix(count * 4))
    }

    func testTwoDistinctPairsShareTheDownbeatAndFinishAnAcceptedBlockBeforeStopping() {
        let group = PairedInputTake(capacityFrames: 20)
        group.arm()
        write(group, first: 0, frames: 5, skip: 2)
        write(group, first: 5, frames: 2, stopWhileWriting: true)
        XCTAssertTrue(group.isStopped)
        XCTAssertFalse(group.beginBlock())
        XCTAssertFalse(group.isTruncated)
        XCTAssertEqual(group.startSample, 1_002)
        XCTAssertEqual(group.startPlayed, 2_002)
        XCTAssertEqual(read(group, frames: 20), (2..<7).flatMap { frame in [300, 400, 100, 200].map { input in Float(input + frame) } })
    }

    func testOverflowKeepsTheSameWholeFramePrefixForBothPairsAndRearmStartsFresh() {
        let group = PairedInputTake(capacityFrames: 3)
        group.arm()
        write(group, first: 0, frames: 2)
        XCTAssertEqual(read(group, frames: 1), [300, 400, 100, 200])
        write(group, first: 2, frames: 5)
        XCTAssertTrue(group.isTruncated)
        XCTAssertTrue(group.isStopped)
        XCTAssertFalse(group.beginBlock())
        XCTAssertEqual(read(group, frames: 10), [301,401,101,201,302,402,102,202,303,403,103,203])
        group.arm()
        XCTAssertFalse(group.isTruncated)
        write(group, first: 20, frames: 1)
        group.stop()
        XCTAssertEqual(read(group, frames: 1), [320,420,120,220])
        XCTAssertEqual(group.startSample, 1_020)
    }

    func testMissingFourthInputEndsThePrefixWithoutSubstitutingAnotherChannel() {
        let group = PairedInputTake(capacityFrames: 10)
        group.arm()
        write(group, first: 0, frames: 2)
        XCTAssertTrue(group.beginBlock())
        group.append(nil, nil, nil, nil, frames: 2, skipping: 0, positionAfterBlock: 4, playedAfterBlock: 4)
        group.endBlock()
        XCTAssertTrue(group.isStopped)
        XCTAssertTrue(group.isTruncated)
        XCTAssertEqual(read(group, frames: 8).count, 8)
    }

    func testConsumerSeesTheFinalBlockAfterAStopRequestedOnAnotherThread() {
        let group = PairedInputTake(capacityFrames: 8)
        let accepted = DispatchSemaphore(value: 0), stopping = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        group.arm()
        DispatchQueue.global().async {
            guard group.beginBlock() else { return }
            accepted.signal()
            guard stopping.wait(timeout: .now() + 5) == .success else { return }
            [Float(8)].withUnsafeBufferPointer { value in
                guard let p = value.baseAddress else { return }
                let lane = PairedInputTake.Source(first: p, stride: 1, frames: 1)
                group.append(lane, lane, lane, lane, frames: 1, skipping: 0, positionAfterBlock: 11, playedAfterBlock: 21)
            }
            group.endBlock()
            done.signal()
        }
        XCTAssertEqual(accepted.wait(timeout: .now() + 5), .success)
        group.stop()
        XCTAssertFalse(group.isStopped)
        stopping.signal()
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        XCTAssertTrue(group.isStopped)
        XCTAssertEqual(read(group, frames: 8), [8, 8, 8, 8])
        XCTAssertEqual(group.startSample, 10)
    }

    @MainActor
    func testMissingRecordDestinationsRecoverOnSeparateTracksInOneUndoStep() async throws {
        for (count, survivors) in [(1, 0), (2, 1), (2, 0)] {
            var project = Project(name: "Keep both channels", tempo: 120)
            let ids = [TrackID(), TrackID()]
            try Command.addTrack(id: TrackID(), name: TakeRecovery.trackName, kind: .audio, index: nil).apply(to: &project)
            if survivors == 1 {
                try Command.addTrack(id: ids[1], name: "Keep", kind: .audio, index: nil).apply(to: &project)
            }
            let pairs = ids.prefix(count).enumerated().map { n, id in
                (track: id, media: MediaFile(name: "Take \(n+1)", path: "Media/in\(n).caf",
                                             frameCount: 48_000, sampleRate: 48_000))
            }
            let time = TimeConversion(tempoMap: project.tempoMap, sampleRate: 48_000)
            let passes = LoopRecording.audioPasses(frameCount: 48_000, startSample: 48_000, startPlayed: 96_000,
                                                   latency: 240, wraps: [], loop: nil, time: time, meter: project.meterMap)
            let store = ProjectStore(project: project)
            try store.perform(LoopRecording.audioCommands(passes, tracks: pairs, in: project, loop: nil), title: "Record")
            let saved = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            XCTAssertEqual(saved.tracks.count, count + 1)
            XCTAssertEqual(Set(saved.tracks.map(\.name)).count, count + 1)
            XCTAssertTrue(saved.tracks[0].regions.isEmpty)
            XCTAssertNil(saved.track(ids[0]))
            for pair in pairs {
                let lane = try XCTUnwrap(saved.tracks.first { $0.regions.first?.media == pair.media.id })
                if project.track(pair.track) != nil { XCTAssertEqual(lane.id, pair.track) }
                XCTAssertEqual(lane.regions.first?.start, passes.first?.start)
                XCTAssertEqual(lane.regions.first?.length, passes.first?.length)
            }
            store.undo()
            XCTAssertEqual(store.project, project)
            store.redo()
            XCTAssertEqual(store.project, saved)
        }
    }

    @MainActor
    func testTwoFilesLandOnTheirTracksWithTheSamePassesAndOneUndoAfterSaveReopen() async throws {
        var project = Project(name: "Interface", tempo: 120)
        let ids = [TrackID(), TrackID()]
        for (i, id) in ids.enumerated() {
            try Command.addTrack(id: id, name: "Pair \(i+1)", kind: .audio, index: nil).apply(to: &project)
            try Command.setInput(id, channel: 2 * i, stereo: true).apply(to: &project)
        }
        let pairs = ids.enumerated().map { i,id in
            (track: id, media: MediaFile(name: "Take \(i+1)", path: "Media/pair\(i).caf", frameCount: 12_000, sampleRate: 48_000))
        }
        let time = TimeConversion(tempoMap: project.tempoMap, sampleRate: 48_000)
        let passes = LoopRecording.audioPasses(frameCount: 12_000, startSample: 48_000, startPlayed: 96_000, latency: 240,
                                              wraps: [], loop: nil, time: time, meter: project.meterMap)
        let store = ProjectStore(project: project)
        try store.perform(LoopRecording.audioCommands(passes, tracks: pairs, in: project, loop: nil), title: "Record Two Tracks")
        let saved = try ProjectCodec.decode(ProjectCodec.encode(store.project))
        let a = try XCTUnwrap(saved.track(ids[0])?.regions.first)
        let b = try XCTUnwrap(saved.track(ids[1])?.regions.first)
        XCTAssertEqual(saved.tracks.map { $0.input ?? 0 }, [0, 2])
        XCTAssertEqual(saved.tracks.map(\.inputChannels), [2, 2])
        XCTAssertEqual(a.media, pairs[0].media.id)
        XCTAssertEqual(b.media, pairs[1].media.id)
        XCTAssertEqual(a.start, b.start)
        XCTAssertEqual(a.length, passes.first?.length)
        XCTAssertEqual(saved.media.map(\.frameCount), [12_000, 12_000])
        XCTAssertEqual(b.length, a.length)
        store.undo()
        XCTAssertEqual(store.project, project)
        store.redo()
        XCTAssertEqual(store.project, saved)
    }
}
