import Foundation
import XCTest
@testable import EchoelCore

final class VideoPadPerformanceTests: XCTestCase {
    private func song(notes: [Note], controls: [ControlChange] = [], oneShot: Bool = false,
                      first: SampleSlice = SampleSlice(start: 0)) -> (Project, TrackID) {
        let video = MediaFile(name: "Take", path: "Media/take.mov", frameCount: 96_000,
                              sampleRate: 48_000, kind: .video)
        let sample = MediaID()
        let audio = MediaFile(id: sample, name: "Take", path: VideoPadPlan.path(source: video.id, audio: sample),
                              frameCount: 96_000, sampleRate: 48_000)
        let clip = Clip(name: "Hits", length: 3_840, notes: notes, controls: controls)
        var instrument = InstrumentSettings(device: .sampler, sample: sample)
        instrument.slices = [first, SampleSlice(start: 48_000)]
        if oneShot { instrument.values[SynthParameter.samplerMode.key.rawValue] = 1 }
        let track = Track(name: "Video pads", kind: .instrument, clips: [clip],
                          placements: [Placement(clip: clip.id, start: 0)], instrument: instrument)
        return (Project(tempo: 150, tracks: [track], media: [video, audio]), track.id)
    }

    func testSixteenthAt150CreatesAnEditableFilmOverTheBedAndUndoesAsOne() async throws {
        let (source, id) = song(notes: [Note(pitch: 37, start: 240, length: 240), Note(pitch: 36, start: 480, length: 240)])
        let bed = MediaFile(name: "Bed", path: "Media/bed.mov", frameCount: 96_000, sampleRate: 48_000, kind: .video)
        let plan = try VideoPadPerformance(track: id, in: source)
        XCTAssertEqual(plan.cutCount, 2)
        XCTAssertNil(plan.fileSeconds(atSongSeconds: .nan))
        XCTAssertNil(plan.fileSeconds(atSongSeconds: 0.05))
        XCTAssertEqual(try XCTUnwrap(plan.fileSeconds(atSongSeconds: 0.15)), 1.05, accuracy: 1e-8)
        try await MainActor.run {
            var original = source
            original.media.append(bed)
            original.tracks.append(Track(name: "Bed", kind: .video, regions: [
                AudioRegion(media: bed.id, start: 0, length: bed.frameCount)
            ]))
            let store = ProjectStore(project: original)
            try store.perform(VideoPadPerformance.commands(for: id, in: original), title: "Pad Film")
            XCTAssertEqual(store.undoStack.count, 1)
            let result = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            XCTAssertEqual(result.track(id), original.track(id))
            XCTAssertEqual(result.media, original.media)
            XCTAssertEqual(VideoPlan.shot(in: result, atSeconds: 0.09)?.media, bed.id)
            XCTAssertEqual(VideoPlan.shot(in: result, atSeconds: 0.31)?.media, bed.id)
            let regions = try XCTUnwrap(result.tracks.first { $0.kind == .video }).regions
            XCTAssertEqual(regions.map(\.start), [240, 480])
            XCTAssertEqual(regions.map(\.length), [4_800, 4_800])
            XCTAssertEqual(regions.map(\.offset), [48_000, 0])
            let program = VideoExportPlan.program(of: result, from: 0.12, to: 0.28)
            XCTAssertEqual(program.count, 2)
            for segment in program {
                let t = segment.songSeconds + 0.12 + segment.duration / 2
                let shot = try XCTUnwrap(VideoPlan.shot(in: result, atSeconds: t))
                XCTAssertEqual(shot.media, plan.media)
                XCTAssertEqual(shot.fileSeconds, try XCTUnwrap(plan.fileSeconds(atSongSeconds: t)), accuracy: 1e-8)
                XCTAssertEqual(shot.fileSeconds, segment.fileSeconds + segment.duration / 2, accuracy: 1e-8)
            }
            store.undo()
            XCTAssertEqual(store.project, original)
        }
    }

    func testChordLatestAttackAndOutOfBankNotesFollowTheSampler() throws {
        let notes = [Note(pitch: 36, start: 0, length: 480), Note(pitch: 37, start: 0, length: 120),
                     Note(pitch: 80, start: 240, length: 120), Note(pitch: 36, start: 720, length: 240)]
        let (songA, id) = song(notes: notes)
        let gate = try VideoPadPerformance(track: id, in: songA)
        XCTAssertEqual(try XCTUnwrap(gate.fileSeconds(atSongSeconds: 0.02)), 1.02, accuracy: 1e-8)
        XCTAssertNil(gate.fileSeconds(atSongSeconds: 0.1))
        let (songB, key) = song(notes: notes, oneShot: true)
        let all = try VideoPadPerformance(track: key, in: songB)
        XCTAssertEqual(try XCTUnwrap(all.fileSeconds(atSongSeconds: 0.2)), 1.2, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(all.fileSeconds(atSongSeconds: 0.4)), 0.1, accuracy: 1e-8)
        XCTAssertNil(all.fileSeconds(atSongSeconds: 1.31))
    }

    func testModeAutomationIsHeldAtReleaseAndDetachedShotKeepsItsSpeed() throws {
        let notes = [Note(pitch: 36, start: 0, length: 120), Note(pitch: 37, start: 960, length: 240)]
        let wheel = [ControlChange(kind: .pitchBend, start: 240, value: 16_383),
                     ControlChange(kind: .pitchBend, start: 960, value: 8_192)]
        var (project, id) = song(notes: notes, controls: wheel)
        let mode = ParameterAddress(.track(id), SynthParameter.samplerMode.key)
        project.automation = [AutomationLane(target: mode, points: [
            AutomationPoint(tick: 0, value: 0), AutomationPoint(tick: 120, value: 1),
            AutomationPoint(tick: 1_200, value: 0)
        ])]
        let plan = try VideoPadPerformance(track: id, in: project)
        XCTAssertEqual(try XCTUnwrap(plan.fileSeconds(atSongSeconds: 0.3)), 0.3, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(plan.fileSeconds(atSongSeconds: 0.45)), 1.05, accuracy: 1e-8)
        XCTAssertNil(plan.fileSeconds(atSongSeconds: 0.51))
    }

    func testFractionalSampleBoundariesNeverExposeSliversOfTheUnderlyingVideo() throws {
        let notes = (0..<8).map { Note(pitch: 36 + $0 % 2, start: Tick($0 * 240), length: 240) }
        var (project, id) = song(notes: notes)
        project.tempo = 137
        let bed = MediaFile(name: "Bed", path: "Media/bed.mov", frameCount: 96_000, sampleRate: 48_000, kind: .video)
        project.media.append(bed)
        project.tracks.append(Track(name: "Bed", kind: .video, regions: [
            AudioRegion(media: bed.id, start: 0, length: bed.frameCount)
        ]))
        let plan = try VideoPadPerformance(track: id, in: project)
        for command in try VideoPadPerformance.commands(for: id, in: project) {
            try command.apply(to: &project)
        }
        let stop = project.tempoMap.seconds(at: 1_920)
        let program = VideoExportPlan.program(of: project, from: 0, to: stop)
        XCTAssertEqual(program.count, 8)
        XCTAssertTrue(program.allSatisfy { $0.media == plan.media })
        XCTAssertEqual(program.reduce(0.0) { $0 + $1.duration }, stop, accuracy: 1e-9)
        for i in 1..<8 {
            let at = project.tempoMap.seconds(at: Tick(i * 240))
            XCTAssertEqual(try XCTUnwrap(plan.fileSeconds(atSongSeconds: at)), Double(i % 2), accuracy: 1e-8)
            XCTAssertEqual(VideoPlan.shot(in: project, atSeconds: at - 1e-9)?.media, plan.media)
        }
    }

    func testRangeIntersectsAnAlreadyPlayingPadWithoutRetriggeringIt() throws {
        let (project, id) = song(notes: [Note(pitch: 36, start: 0, length: 2_400)])
        let plan = try VideoPadPerformance(track: id, in: project, range: 480..<960)
        XCTAssertNil(plan.fileSeconds(atSongSeconds: 0.19))
        XCTAssertEqual(try XCTUnwrap(plan.fileSeconds(atSongSeconds: 0.23)), 0.23, accuracy: 1e-8)
        XCTAssertNil(plan.fileSeconds(atSongSeconds: 0.401))
    }

    func testArpeggioSwingAndRampedTempoUsePlaybackPlanTiming() throws {
        var (project, id) = song(notes: [Note(pitch: 36, start: 0, length: 960), Note(pitch: 37, start: 0, length: 960)])
        project.tracks[0].arpeggio = Arpeggio(gate: 0.5)
        project.context.swing = 0.371
        project.tempoChanges = [TempoChange(tick: 960, bpm: 120, curve: .linear)]
        let plan = try VideoPadPerformance(track: id, in: project)
        let engine = PlaybackPlan(compiling: project)
        let events = try XCTUnwrap(engine.tracks.first).events
        XCTAssertEqual(plan.cutCount, 4)
        for event in events {
            guard case .noteOn = event.kind else { continue }
            let t = project.tempoMap.seconds(atPosition: Double(event.tick) + event.nudge) + 0.01
            let expected = Double(Int(event.pitch) - 36) + 0.01
            XCTAssertEqual(try XCTUnwrap(plan.fileSeconds(atSongSeconds: t)), expected, accuracy: 0.0003)
        }
    }

    func testReverseAndTuneStayInsideTheirSliceAndEndAtTheNewSpeed() throws {
        let (project, id) = song(notes: [Note(pitch: 36, start: 0, length: 2_400)],
                                 first: SampleSlice(start: 0, tune: 12, reverse: true))
        let plan = try VideoPadPerformance(track: id, in: project)
        XCTAssertEqual(plan.cutCount, 15)
        for i in 0..<15 {
            let time = (Double(i) + 0.5) / 30
            XCTAssertEqual(try XCTUnwrap(plan.fileSeconds(atSongSeconds: time)), 1 - 2 * time, accuracy: 0.0001)
        }
        XCTAssertNil(plan.fileSeconds(atSongSeconds: 0.501))
    }

    func testPitchCurveAccumulatesDistanceAndCombinesWithWheel() throws {
        let note = Note(pitch: 36, start: 0, length: 2_400, pitchBends: [.init(offset: 600, value: 0xa000_0000)])
        let wheel = ControlChange(kind: .pitchBend, start: 0, value: 12_288)
        let (project, id) = song(notes: [note], controls: [wheel])
        let plan = try VideoPadPerformance(track: id, in: project)
        // +1 semitone until 250 ms, then +13. Both measurements fall on grain centres.
        let rate = exp2(1.0 / 12)
        XCTAssertEqual(try XCTUnwrap(plan.fileSeconds(atSongSeconds: 0.15)), 0.15 * rate, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(plan.fileSeconds(atSongSeconds: 0.45)), 0.65 * rate, accuracy: 0.0001)
        XCTAssertNil(plan.fileSeconds(atSongSeconds: 0.61))
    }

    func testMuteSoloMissingSourceEmptyRangeAndDenseEditsRefuseWithoutTruncation() throws {
        var (project, id) = song(notes: [Note(pitch: 37, start: 0, length: 960)])
        project.tracks[0].mixer.isMuted = true
        XCTAssertThrowsError(try VideoPadPerformance.commands(for: id, in: project))
        project.tracks[0].mixer.isMuted = false
        project.tracks.append(Track(name: "Solo", kind: .audio))
        project.tracks[1].mixer.isSoloed = true
        XCTAssertThrowsError(try VideoPadPerformance.commands(for: id, in: project))
        project.tracks[0].mixer.isSoloed = true
        XCTAssertNoThrow(try VideoPadPerformance.commands(for: id, in: project))
        XCTAssertThrowsError(try VideoPadPerformance.commands(for: id, in: project, range: 960..<960))
        project.media.removeFirst()
        XCTAssertThrowsError(try VideoPadPerformance.commands(for: id, in: project))

        let hits = (0..<961).map { Note(pitch: 36, start: Tick($0 * 3), length: 2) }
        let (busy, key) = song(notes: hits)
        XCTAssertThrowsError(try VideoPadPerformance.commands(for: key, in: busy)) { error in
            XCTAssertEqual(error as? VideoPadPerformance.Failure, .tooManyCuts)
        }
        XCTAssertEqual(try VideoPadPerformance(track: key, in: busy, range: 0..<240).cutCount, 80)
    }
}
