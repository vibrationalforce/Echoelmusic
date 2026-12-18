import Foundation
import XCTest
@testable import EchoelCore

final class LayerReelPlanTests: XCTestCase {
    private let bar: Tick = 3_840

    private func song(at start: Tick = 0, bars: Tick = 8) -> Project {
        let clip = Clip(name: "Pads", length: bars * bar,
                        notes: [Note(pitch: 36, start: 0, length: 240)])
        let track = Track(name: "Pads", kind: .instrument, clips: [clip],
                          placements: [Placement(clip: clip.id, start: start)])
        return Project(tempo: 150, tracks: [track])
    }

    private func video(_ project: inout Project, frames: Int, at start: Tick = 0) {
        let file = MediaFile(name: "Take", path: "Media/take.mp4", frameCount: frames,
                             sampleRate: 48_000, kind: .video)
        let track = Track(name: "Film", kind: .video, regions: [AudioRegion(media: file.id, start: start, length: frames)])
        project.media.append(file)
        project.tracks.append(track)
    }

    func testEightBarsAt150WithNoVideoAreExactly384FramesAndNeverChangeTheSong() throws {
        let project = song(at: 2 * bar)
        let before = try ProjectCodec.encode(project)
        let clip = try LayerReelPlan.clip(in: project, playhead: 2 * bar + 111, picture: .field)
        XCTAssertEqual(clip.range, 2 * bar ... 10 * bar)
        XCTAssertEqual(clip.firstBar, 3)
        XCTAssertEqual(clip.lastBar, 10)
        XCTAssertEqual(clip.shots, 0)
        XCTAssertEqual(clip.seconds * 30, 384, accuracy: 1e-8)
        XCTAssertEqual(clip.seconds * 48_000, 614_400, accuracy: 1e-7)
        XCTAssertEqual(try ProjectCodec.encode(project), before)
    }

    func testChangingMeterAndTempoKeepEightBarsAndWholePhrases() throws {
        var project = song()
        project.timeSignatureChanges = [.init(tick: bar * 4, signature: TimeSignature(3, 4))]
        project.tempoChanges = [.init(tick: bar * 4, bpm: 75)]
        project.subtitles = [.init(start: 0, end: bar * 7, text: "whole")]
        let clip = try LayerReelPlan.clip(in: project, playhead: 0, picture: .field)
        XCTAssertEqual(clip.seconds, 16, accuracy: 1e-8)
        XCTAssertEqual(clip.cues, 1)
        XCTAssertEqual(clip.range.upperBound, 7 * bar)
        project.subtitles = [.init(start: 6 * bar, end: 7 * bar + 1, text: "split")]
        XCTAssertThrowsError(try LayerReelPlan.clip(in: project, playhead: 0, picture: .field))
    }

    func testNoSilentPaddingMutedOrSessionOnlyClip() {
        var p = song()
        XCTAssertThrowsError(try LayerReelPlan.clip(in: p, playhead: bar, picture: .field))
        XCTAssertThrowsError(try LayerReelPlan.clip(in: p, playhead: .max, picture: .field))
        p.tracks[0].mixer.isMuted = true
        XCTAssertThrowsError(try LayerReelPlan.clip(in: p, playhead: 0, picture: .field))
        p.tracks[0].mixer.isMuted = false
        p.tracks[0].placements = []
        XCTAssertThrowsError(try LayerReelPlan.clip(in: p, playhead: 0, picture: .field))
    }

    func testNoImplicitCameraInclusionOrFallback() throws {
        var p = song()
        XCTAssertThrowsError(try LayerReelPlan.clip(in: p, playhead: 0, picture: .arranged))
        video(&p, frames: 614_400)
        XCTAssertEqual(try LayerReelPlan.clip(in: p, playhead: 0, picture: .field).shots, 0)
        XCTAssertEqual(try LayerReelPlan.clip(in: p, playhead: 0, picture: .arranged).shots, 1)
        p.tracks[1].mixer.isMuted = true
        XCTAssertThrowsError(try LayerReelPlan.clip(in: p, playhead: 0, picture: .arranged))
    }

    func testExactRegionAndFractionalTempoUseOneAudioClock() throws {
        let frames = Int((32.0 * 60 / 149.87 * 48_000).rounded())
        let sound = MediaFile(name: "Take", path: "Media/input.wav", frameCount: frames, sampleRate: 48_000)
        let audio = Track(name: "Source", kind: .audio, regions: [AudioRegion(media: sound.id, start: 0, length: frames)])
        let project = Project(tempo: 149.87, tracks: [audio], media: [sound])
        let clip = try LayerReelPlan.clip(in: project, playhead: 0, picture: .field)
        XCTAssertEqual(Int((clip.seconds * 48_000).rounded()), frames)
    }

    @MainActor
    func testResamplingMakesEightVariableLengthVideoPadsInOneUndo() async throws {
        var project = song(at: bar)
        project.tempoChanges = [.init(tick: bar * 5, bpm: 75)]
        let cut = try LayerReelPlan.clip(in: project, playhead: bar, picture: .field)
        let frames = Int((cut.seconds * 48_000).rounded())
        let movie = MediaFile(name: "Reel", path: "Media/reel.mp4", frameCount: frames, sampleRate: 48_000, kind: .video)
        let id = MediaID()
        let audio = MediaFile(id: id, name: "Stereo", path: VideoPadPlan.path(source: movie.id, audio: id),
                              frameCount: frames, sampleRate: 48_000)
        let store = ProjectStore(project: project)
        let (track, commands) = try LayerReelPlan.resample(cut, in: project, generation: 1, movie: movie, audio: audio)
        try store.perform(commands, title: "Reel to pads")
        let installed = try XCTUnwrap(store.project.track(track))
        XCTAssertEqual(installed.instrument.slices?.map(\.start),
                       [0, 76_800, 153_600, 230_400, 307_200, 460_800, 614_400, 768_000])
        XCTAssertEqual(VideoPadPlan.source(for: installed, in: store.project), movie)
        let opened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
        XCTAssertEqual(opened, store.project)
        store.undo()
        XCTAssertEqual(store.project, project)
        XCTAssertThrowsError(try LayerReelPlan.resample(cut, in: song(at: bar), generation: 1, movie: movie, audio: audio))
    }
}
