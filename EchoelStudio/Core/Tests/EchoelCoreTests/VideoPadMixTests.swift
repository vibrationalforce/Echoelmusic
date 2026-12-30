import Foundation
import XCTest
@testable import EchoelCore

final class VideoPadMixTests: XCTestCase {
    private func song(count: Int) -> Project {
        var song = Project(tempo: 150)
        for i in 0..<count {
            let video = MediaFile(name: "Take \(i)", path: "Media/take\(i).mov", frameCount: 96_000,
                                  sampleRate: 48_000, kind: .video)
            let sample = MediaID()
            let audio = MediaFile(id: sample, name: "Chops \(i)", path: VideoPadPlan.path(source: video.id, audio: sample),
                                  frameCount: 96_000, sampleRate: 48_000)
            let clip = Clip(name: "Hits", length: 3_840, notes: [Note(pitch: 36, start: 0, length: 3_840)])
            var instrument = InstrumentSettings(device: .sampler, sample: sample)
            instrument.slices = [SampleSlice(start: 0)]
            song.media += [video, audio]
            song.tracks.append(Track(name: "Pads \(i)", kind: .instrument, clips: [clip],
                                     placements: [Placement(clip: clip.id, start: 0)], instrument: instrument))
        }
        return song
    }

    func testEveryLayerReachableAndBoundedWithOddCountsAndBadControls() throws {
        for count in 2...8 {
            for i in 0..<count {
                let pose = VideoPadBlend.corner(i)
                XCTAssertEqual(pose.weights(count: count)[i], 1)
            }
            for x in [0, 0.1, 0.5, 0.999, 1, -.infinity, .nan] as [Double] {
                let pose = VideoPadBlend(x: x, y: 1 - x, z: x * 0.6)
                let w = pose.weights(count: count)
                XCTAssertTrue(w.allSatisfy { (0...1).contains($0) })
                XCTAssertEqual(w.reduce(0,+), 1, accuracy: 1e-10)
            }
        }
        XCTAssertEqual(VideoPadBlend().weights(count: 8), Array(repeating: 0.125, count: 8))
        XCTAssertEqual(VideoPadBlend().weights(count: Int.max), [])
    }

    func testLayerTakeKeepsContactsAndBuildsANonDestructiveEdit() async throws {
        let project = song(count: 2)
        var take = try VideoPadMixTake(tracks: project.tracks.map(\.id), in: project)
        XCTAssertTrue(take.add(.corner(0), at: 240))
        XCTAssertTrue(take.add(.corner(0), at: 480))
        XCTAssertTrue(take.add(.corner(1), at: 720))
        XCTAssertTrue(take.add(.corner(1), at: 960))
        XCTAssertFalse(take.add(.corner(0), at: 0))
        let commands = try take.commands(in: project, film: true)
        try await MainActor.run {
            let store = ProjectStore(project: project)
            try store.perform(commands, title: "Layer take")
            XCTAssertEqual(store.undoStack.count, 1)
            let result = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            XCTAssertEqual(result.automation.count, 2)
            let a = try XCTUnwrap(result.automation(for: .volume(project.tracks[0].id)))
            XCTAssertEqual(a.value(atPosition: 0), project.tracks[0].mixer.volumeDB)
            XCTAssertEqual(a.value(atPosition: 480), project.tracks[0].mixer.volumeDB)
            XCTAssertEqual(try XCTUnwrap(a.value(atPosition: 600)), project.tracks[0].mixer.volumeDB - 6.0206, accuracy: 0.001)
            XCTAssertEqual(a.value(atPosition: 720), MixerStrip.volumeRange.lowerBound)
            XCTAssertEqual(a.value(atPosition: 1_040), project.tracks[0].mixer.volumeDB)
            XCTAssertNil(VideoPlan.shot(in: result, atSeconds: 0.05))
            XCTAssertEqual(VideoPlan.shot(in: result, atSeconds: 0.15)?.media, project.media[0].id)
            XCTAssertEqual(VideoPlan.shot(in: result, atSeconds: 0.35)?.media, project.media[2].id)
            XCTAssertNil(VideoPlan.shot(in: result, atSeconds: 0.45))
            let film = try XCTUnwrap(result.tracks.first { $0.kind == .video })
            XCTAssertEqual(film.regions.count, 2)
            XCTAssertEqual(film.regions.last?.offset, 12_000)
            store.undo()
            XCTAssertEqual(store.project, project)
        }
    }

    private func withPercussion(_ original: Project, breath: Bool = false) throws -> Project {
        var project = original
        let audio = MediaID()
        let file = MediaFile(id: audio, name: "Break", path: WorldKit.path(audio: audio),
                             frameCount: 48_000, sampleRate: WorldKit.sampleRate)
        let slices = (0..<8).map { SampleSlice(start: $0 * 6_000) }
        let pattern = Clip(name: "Break Beat", length: 3_840, notes: [Note(pitch: 64, start: 0, length: 240)])
        for command in try WorldKit.commands(file: file, slices: slices, clip: pattern, at: 0,
                                             track: TrackID(), body: breath, spatial: true, expression: true) {
            try command.apply(to: &project)
        }
        return project
    }

    func testWhatWasPerformedOutlivesTheLiveBlendAroundIt() {
        // Recorded, stopped, waiting for Keep. Control Center, a call, headphones: the blend ends.
        var pass = VideoPadMixPass()
        XCTAssertFalse(pass.clear())
        pass.record()
        XCTAssertTrue(pass.end(canKeep: true))
        XCTAssertTrue(pass.isWaiting)
        XCTAssertTrue(pass.end(canKeep: false), "a finished pass is not judged again")
        XCTAssertTrue(pass.isWaiting)
        pass.record()
        XCTAssertTrue(pass.isWaiting, "a new pass cannot overwrite the one that waits")
        // Another song: gone, and the caller learns that something was lost.
        XCTAssertTrue(pass.clear())
        XCTAssertEqual(pass.phase, .none)

        // Cut off while recording: it waits too, unless there is nothing to keep.
        pass.record()
        XCTAssertTrue(pass.isRecording)
        XCTAssertFalse(pass.end(canKeep: false))
        XCTAssertEqual(pass.phase, .none)
        XCTAssertTrue(pass.end(canKeep: true), "no pass, nothing lost")
        XCTAssertEqual(pass.phase, .none)
    }

    func testPercussionOnlyCornerKeepsMovingPictureAndSeparateSpatialAutomation() async throws {
        let project = try withPercussion(song(count: 2))
        let ids = [project.tracks[0].id, project.tracks[2].id, project.tracks[1].id]
        var pass = try VideoPadMixTake(tracks: ids, in: project)
        XCTAssertTrue(pass.add(.corner(1), at: 0))
        XCTAssertTrue(pass.add(.corner(1), at: 1_920))
        XCTAssertTrue(pass.add(.corner(2), at: 2_880))
        XCTAssertTrue(pass.add(.corner(2), at: 3_840))
        let commands = try pass.commands(in: project, film: true)
        try await MainActor.run {
            let store = ProjectStore(project: project)
            try store.perform(commands, title: "Mixed pads")
            let edited = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            XCTAssertEqual(edited.automation.count, project.automation.count + 3)
            for lane in project.automation { XCTAssertTrue(edited.automation.contains(lane)) }
            let kit = try XCTUnwrap(edited.automation(for: .volume(ids[1])))
            XCTAssertEqual(kit.value(atPosition: 960), project.tracks[2].mixer.volumeDB)
            XCTAssertEqual(kit.value(atPosition: 3_600), MixerStrip.volumeRange.lowerBound)
            XCTAssertEqual(VideoPlan.shot(in: edited, atSeconds: 0.6)?.media, project.media[0].id)
            XCTAssertEqual(VideoPlan.shot(in: edited, atSeconds: 1.4)?.media, project.media[2].id)
            for frame in 0..<48 {
                XCTAssertNotNil(VideoPlan.shot(in: edited, atSeconds: Double(frame) / 30), "frame \(frame)")
            }
            store.undo()
            XCTAssertEqual(store.project, project)
        }
    }

    func testPercussionRequiresAPictureAndProtectsBreathRoutesAndMutedFootage() throws {
        var song = try withPercussion(song(count: 1))
        let twoKits = try withPercussion(song)
        XCTAssertThrowsError(try VideoPadMixTake(tracks: twoKits.tracks.dropFirst().map(\.id), in: twoKits))
        let mapped = try withPercussion(song, breath: true)
        XCTAssertThrowsError(try VideoPadMixTake(tracks: mapped.tracks.map(\.id), in: mapped)) {
            XCTAssertEqual($0 as? VideoPadMixTake.Failure, .protected)
        }
        song.tracks[0].mixer.isMuted = true
        var pass = try VideoPadMixTake(tracks: song.tracks.map(\.id), in: song)
        XCTAssertTrue(pass.add(.corner(1), at: 0))
        XCTAssertTrue(pass.add(.corner(1), at: 960))
        XCTAssertThrowsError(try pass.commands(in: song, film: true)) {
            XCTAssertEqual($0 as? VideoPadMixTake.Failure, .silent)
        }
        XCTAssertEqual(try pass.commands(in: song, film: false).count, 2)
        song.tracks[1].instrument.slices = [SampleSlice(start: 0)]
        XCTAssertThrowsError(try VideoPadMixTake(tracks: song.tracks.map(\.id), in: song))
    }

    func testRejectsDuplicateSourcesAndExistingFaderMoves() throws {
        var project = song(count: 2)
        let a = project.tracks[0].id, b = project.tracks[1].id
        XCTAssertThrowsError(try VideoPadMixTake(tracks: [a, a], in: project))
        var take = try VideoPadMixTake(tracks: [a,b], in: project)
        XCTAssertFalse(take.add(.init(), at: -1))
        XCTAssertTrue(take.add(.corner(0), at: 0))
        XCTAssertThrowsError(try take.commands(in: project, film: false))
        XCTAssertTrue(take.add(.corner(1), at: 960))
        try Command.setAutomation(.volume(a), points: [.init(tick: 0, value: -7)]).apply(to: &project)
        XCTAssertThrowsError(try take.commands(in: project, film: false))
        XCTAssertThrowsError(try VideoPadMixTake(tracks: [a,b], in: project))
    }
}
