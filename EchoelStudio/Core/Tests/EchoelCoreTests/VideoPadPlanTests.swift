import XCTest
@testable import EchoelCore

final class VideoPadPlanTests: XCTestCase {
    private func song() throws -> (Project, MediaFile, MediaFile) {
        var song = Project(tempo: 150)
        let video = MediaFile(name: "Guitar", path: "Media/Take.mov", frameCount: 96_000,
                              sampleRate: 48_000, kind: .video)
        try Command.addMedia(video).apply(to: &song)
        let id = MediaID()
        let audio = MediaFile(id: id, name: "Guitar", path: VideoPadPlan.path(source: video.id, audio: id),
                              frameCount: 96_000, sampleRate: 48_000)
        return (song, video, audio)
    }

    private func starts(_ mode: VideoPadPlan.Mode, count: Int = 16, frames: Int = 96_000,
                        rate: Double = 48_000, bpm: Double = 150,
                        hits: [Double] = [], cuts: [Double] = []) -> [Int] {
        VideoPadPlan.slices(mode: mode, count: count, frameCount: frames, sampleRate: rate,
                            bpm: bpm, onsets: hits, cuts: cuts).map(\.start)
    }

    func testHitsAndPictureCutsAreSeparateAndRetainTheOriginalTiming() {
        let hits: [Double] = [1.01, .nan, 0.02, .infinity, -1, 0.51, 0.51, 0.5, 1.99, .greatestFiniteMagnitude]
        let cuts = [0.125, 0.375]
        XCTAssertEqual(starts(.hits, hits: hits, cuts: cuts), [0, 24_000, 48_480])
        XCTAssertEqual(starts(.cuts, hits: hits, cuts: cuts), [0, 6_000, 18_000])
        XCTAssertEqual(starts(.cuts, count: 4, hits: hits), [0, 24_000, 48_000, 72_000])
        let dense = (1..<32).map { Double($0) / 16 }
        XCTAssertEqual(starts(.hits, count: 4, hits: dense), [0, 24_000, 48_000, 72_000])
    }

    func testBeatsUseAbsoluteSourceTimeWithoutAccumulatingRoundingError() {
        XCTAssertEqual(starts(.beat), [0, 19_200, 38_400, 57_600, 76_800])
        XCTAssertEqual(starts(.beat, count: 3), [0, 19_200, 38_400])
        let last = starts(.beat, frames: 480_000, bpm: 137).last
        XCTAssertEqual(last, Int((15.0 * 60 * 48_000 / 137).rounded()))
        XCTAssertTrue(starts(.beat, bpm: .nan).isEmpty)
        XCTAssertTrue(starts(.beat, bpm: 0).isEmpty)
    }

    func testTinyMediaAndInvalidNumbersNeverProduceDuplicateOrOutOfRangeStarts() {
        XCTAssertEqual(starts(.grid, count: .max, frames: 7), [0, 2, 4])
        XCTAssertEqual(starts(.beat, frames: 19_201), [0], "no one-frame tail")
        XCTAssertEqual(starts(.grid, count: .max).count, SampleSlice.maximumCount)
        for mode in VideoPadPlan.Mode.allCases {
            XCTAssertTrue(starts(mode, count: .min).isEmpty)
            XCTAssertTrue(starts(mode, frames: .max).isEmpty)
            XCTAssertTrue(starts(mode, frames: 0).isEmpty)
            XCTAssertTrue(starts(mode, rate: .infinity).isEmpty)
            XCTAssertEqual(starts(mode, frames: 2), [0])
            XCTAssertTrue(starts(mode, frames: 1).isEmpty)
        }
    }

    func testSamplerAndAudioAreOneUndoStepAndSurviveReopen() async throws {
        let (original, video, audio) = try song()
        let pending = try XCTUnwrap(VideoPadPlan.Pending(source: video, track: nil, in: original, documentGeneration: 0))
        let pads = [SampleSlice(start: 0), SampleSlice(start: 48_000, tune: 3, reverse: true)]
        let batch = try XCTUnwrap(pending.commands(in: original, documentGeneration: 0, audio: audio, slices: pads))
        try await MainActor.run {
            let store = ProjectStore(project: original)
            try store.perform(batch, title: "Video Pads")
            XCTAssertEqual(store.undoStack.count, 1)
            let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            XCTAssertEqual(reopened.formatVersion, original.formatVersion)
            let track = try XCTUnwrap(reopened.track(pending.trackID))
            XCTAssertEqual(track.instrument.device, .sampler)
            XCTAssertEqual(track.instrument.sample, audio.id)
            XCTAssertEqual(track.instrument.slices, pads)
            XCTAssertEqual(VideoPadPlan.source(for: track, in: reopened), video)
            XCTAssertEqual(reopened.audibleMedia, [audio.id])
            store.undo()
            XCTAssertEqual(store.project, original)
            store.redo()
            XCTAssertEqual(store.project, reopened)
        }
    }

    func testLinkUsesBothIDsAndFailsClosedOnWrongFileOrMissingVideo() throws {
        let (start, video, originalAudio) = try song()
        var project = start
        var audio = originalAudio
        audio.name = "Renamed"
        XCTAssertEqual(VideoPadPlan.sourceID(for: audio), video.id)
        var wrong = audio
        wrong.id = MediaID()
        XCTAssertNil(VideoPadPlan.sourceID(for: wrong))
        for bad in ["Media/\(audio.id).wav", "Media/../\(audio.path)", audio.path + ".bak", audio.path + "/.."] {
            wrong = audio
            wrong.path = bad
            XCTAssertNil(VideoPadPlan.sourceID(for: wrong))
        }
        let pending = try XCTUnwrap(VideoPadPlan.Pending(source: video, track: nil, in: project, documentGeneration: 2))
        let pads = [SampleSlice(start: 0)]
        let batch = try XCTUnwrap(pending.commands(in: project, documentGeneration: 2, audio: audio, slices: pads))
        for command in batch { try command.apply(to: &project) }
        let track = try XCTUnwrap(project.track(pending.trackID))
        XCTAssertEqual(VideoPadPlan.source(for: track, in: project), video)
        try Command.removeMedia(video.id).apply(to: &project)
        XCTAssertNil(VideoPadPlan.source(for: track, in: project))
        XCTAssertEqual(project.audibleMedia, [audio.id])
    }

    func testExistingSamplerRejectsStaleEditsAndPreservesOtherTracks() throws {
        let (start, video, audio) = try song()
        var project = start
        let sampler = TrackID(), other = TrackID()
        try Command.addTrack(id: sampler, name: "Sampler", kind: .instrument, index: nil).apply(to: &project)
        try Command.addTrack(id: other, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        XCTAssertNil(VideoPadPlan.Pending(source: video, track: other, in: project, documentGeneration: 7))
        try Command.setInstrumentDevice(sampler, .sampler).apply(to: &project)
        let pending = try XCTUnwrap(VideoPadPlan.Pending(source: video, track: sampler, in: project, documentGeneration: 7))
        let pads = [SampleSlice(start: 0)]
        XCTAssertNil(pending.commands(in: project, documentGeneration: 8, audio: audio, slices: pads))
        XCTAssertNil(pending.commands(in: project, documentGeneration: 7, audio: audio, slices: []))
        XCTAssertNil(pending.commands(in: project, documentGeneration: 7, audio: audio, slices: pads + pads))
        let tail = pads + [SampleSlice(start: audio.frameCount - 1)]
        XCTAssertNil(pending.commands(in: project, documentGeneration: 7, audio: audio, slices: tail))
        var long = audio
        long.frameCount += 2
        XCTAssertNil(pending.commands(in: project, documentGeneration: 7, audio: long, slices: pads))
        var changed = project
        try Command.setInstrumentDevice(sampler, .synth).apply(to: &changed)
        XCTAssertNil(pending.commands(in: changed, documentGeneration: 7, audio: audio, slices: pads))
        changed = project
        try Command.removeMedia(video.id).apply(to: &changed)
        XCTAssertNil(pending.commands(in: changed, documentGeneration: 7, audio: audio, slices: pads))
        let keys = project.track(other)
        let batch = try XCTUnwrap(pending.commands(in: project, documentGeneration: 7, audio: audio, slices: pads))
        for command in batch { try command.apply(to: &project) }
        XCTAssertEqual(project.track(other), keys)
        XCTAssertEqual(project.tracks.count, 2)
        XCTAssertEqual(project.track(sampler)?.instrument.sample, audio.id)
        XCTAssertNil(pending.commands(in: project, documentGeneration: 7, audio: audio, slices: pads))

        let replacement = try XCTUnwrap(VideoPadPlan.Pending(source: video, track: sampler, in: project, documentGeneration: 7))
        let newID = MediaID()
        var take = audio
        take.id = newID
        take.path = VideoPadPlan.path(source: video.id, audio: newID)
        XCTAssertNotNil(replacement.commands(in: project, documentGeneration: 7, audio: take, slices: pads))
        try Command.setSamplerSlices(sampler, [SampleSlice(start: 240)]).apply(to: &project)
        XCTAssertNil(replacement.commands(in: project, documentGeneration: 7, audio: take, slices: pads))
    }
}
