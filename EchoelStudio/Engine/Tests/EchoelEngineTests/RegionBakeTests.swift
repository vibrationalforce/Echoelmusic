import EchoelCore
import EchoelDSP
import EchoelKernels
import XCTest
@testable import EchoelEngine

/// A gain on both channels, in pure Swift.
private final class Gain: HostedProcessor, @unchecked Sendable {
    let sampleRate: Double
    let isBypassed = false
    let insert: InsertID? = nil
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    private let factor: Float

    init(_ factor: Float, sampleRate: Double) {
        self.factor = factor
        self.sampleRate = sampleRate
    }

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}

    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        for i in 0..<frames {
            left[i] *= factor
            right[i] *= factor
        }
    }
}

/// Different gains on the two sides: a wide effect, in pure Swift.
private final class Spread: HostedProcessor, @unchecked Sendable {
    let sampleRate: Double
    let isBypassed = false
    let insert: InsertID? = nil
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
    }

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}

    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        for i in 0..<frames {
            left[i] *= 0.8
            right[i] *= -0.3
        }
    }
}

final class RegionBakeTests: XCTestCase {

    func testPlacementRefusesMutedAndSoloedSourcesButKeepsPlainBaking() throws {
        let (original, track, region, _) = try song()
        XCTAssertNil(RegionBake.placementIssue(in: original, track: track, region: region))
        for command in [Command.setMute(track, true), Command.setSolo(track, true)] {
            var changed = original
            try command.apply(to: &changed)
            XCTAssertNotNil(RegionBake.placementIssue(in: changed, track: track, region: region))
        }
    }

    func testPlacementProtectsAKeySignalUsedByAnotherTrack() throws {
        var (project, track, region, _) = try song()
        let other = try XCTUnwrap(project.tracks.last?.id)
        let insert = InsertID()
        try Command.addInsert(track: other, id: insert, plugin: StandardEffect.compressor.component,
                              index: nil).apply(to: &project)
        try Command.setInsertKeyInput(track: other, insert, key: other).apply(to: &project)
        XCTAssertNil(RegionBake.placementIssue(in: project, track: track, region: region))
        try Command.setInsertKeyInput(track: other, insert, key: track).apply(to: &project)
        XCTAssertFalse(RegionBake.hearsAnotherTrack(project, track: track))
        XCTAssertNotNil(RegionBake.placementIssue(in: project, track: track, region: region))
        try Command.setInsertBypass(track: other, insert, true).apply(to: &project)
        XCTAssertNotNil(RegionBake.placementIssue(in: project, track: track, region: region))
        try Command.setInsertKeyInput(track: other, insert, key: nil).apply(to: &project)
        XCTAssertNil(RegionBake.placementIssue(in: project, track: track, region: region))
    }

    func testPlacementRefusesEnabledModulationOnlyOnTheSourceTrack() throws {
        var (project, track, region, _) = try song()
        let other = try XCTUnwrap(project.tracks.last?.id)
        let unrelated = ModulationRoute(source: .lfo1, target: .pan(other), depth: 0.5)
        try Command.setModRoute(unrelated).apply(to: &project)
        XCTAssertNil(RegionBake.placementIssue(in: project, track: track, region: region))
        var route = ModulationRoute(source: .lfo1, target: .volume(track), depth: 0.5)
        try Command.setModRoute(route).apply(to: &project)
        XCTAssertNotNil(RegionBake.placementIssue(in: project, track: track, region: region))
        route.enabled = false
        try Command.setModRoute(route).apply(to: &project)
        XCTAssertNil(RegionBake.placementIssue(in: project, track: track, region: region))
    }

    func testMovingTheWinningTakeCannotExposeItsHiddenSibling() throws {
        var (project, track, region, _) = try song()
        let first = try XCTUnwrap(project.track(track)?.regions.first)
        let next = RegionID()
        try Command.placeAudio(track: track, id: next, media: first.media, start: first.start).apply(to: &project)
        try Command.foldTake(track: track, take: next.rawValue, group: TakeGroupID()).apply(to: &project)
        let before = project
        for member in [region, next] {
            XCTAssertNotNil(RegionBake.placementIssue(in: project, track: track, region: member))
        }
        XCTAssertEqual(before, project)
    }

    private let rate = 48_000.0
    private let file: [Float] = (0..<6_000).map { (index: Int) -> Float in
        Float(0.5 * sin(2 * Double.pi * 330 * Double(index) / 48_000))
    }

    /// A song with the region to bake (one bar in, the file from frame 100 for 2 000 frames) on a
    /// track turned down and panned hard left, plus a second audio track that plays alongside.
    private func song() throws -> (Project, TrackID, RegionID, [MediaID: SampleBuffer]) {
        var project = Project(tempo: 120)
        let track = TrackID(), other = TrackID(), region = RegionID()
        let media = MediaFile(name: "Voice", path: "Media/voice.wav", frameCount: file.count, sampleRate: rate)
        try Command.addTrack(id: track, name: "Voice", kind: .audio, index: nil).apply(to: &project)
        try Command.addTrack(id: other, name: "Other", kind: .audio, index: nil).apply(to: &project)
        try Command.addMedia(media).apply(to: &project)
        let bar = MusicalTime.ticksPerBar(.common)
        try Command.placeAudio(track: track, id: region, media: media.id, start: bar).apply(to: &project)
        try Command.trimRegion(track: track, region, offset: 100, length: 2_000).apply(to: &project)
        try Command.placeAudio(track: other, id: RegionID(), media: media.id, start: bar).apply(to: &project)
        guard let index = project.tracks.firstIndex(where: { $0.id == track }) else { throw CommandError.unknownTrack(track) }
        project.tracks[index].mixer.volumeDB = -12
        project.tracks[index].mixer.pan = -1
        let buffer = try XCTUnwrap(SampleBuffer(samples: file, sampleRate: rate))
        return (project, track, region, [media.id: buffer])
    }

    func testWithoutEffectsTheBakeIsTheRegionItselfWithoutFaderPanOrOtherTracks() throws {
        let (project, track, region, samples) = try song()
        let baked = try XCTUnwrap(RegionBake.render(project, track: track, region: region, sampleRate: rate,
                                                    samples: samples, effects: []))
        XCTAssertEqual(baked.channelCount, 1, "a mono file bakes mono")
        let frames = baked.left
        XCTAssertGreaterThanOrEqual(frames.count, 2_000)
        XCTAssertLessThan(frames.dropFirst(2_000).map { abs($0) }.max() ?? 0, 1e-6, "nothing after the region")
        // The engine fades a region's first and last 64 frames, in playback and in the bake alike.
        for i in stride(from: 64, to: 2_000 - 64, by: 97) {
            XCTAssertEqual(frames[i], file[100 + i], accuracy: 1e-4, "frame \(i)")
        }
    }

    func testTheInsertsAreBakedInAndTwoBakesAgree() throws {
        let (project, track, region, samples) = try song()
        let first = try XCTUnwrap(RegionBake.render(project, track: track, region: region, sampleRate: rate,
                                                    samples: samples, effects: [Gain(0.5, sampleRate: rate)]))
        let second = try XCTUnwrap(RegionBake.render(project, track: track, region: region, sampleRate: rate,
                                                     samples: samples, effects: [Gain(0.5, sampleRate: rate)]))
        XCTAssertEqual(first, second, "a bake is deterministic")
        XCTAssertEqual(first.channelCount, 1, "an effect that treats both sides alike keeps a mono bake mono")
        for i in stride(from: 64, to: 2_000 - 64, by: 101) {
            XCTAssertEqual(first.left[i], file[100 + i] * 0.5, accuracy: 1e-4, "frame \(i)")
        }
    }

    /// The cut song holds one track, so no insert in it names another; and a track whose insert
    /// hears another one is said to, so the app does not bake a region that would play differently.
    func testABakeHearsNoOtherTrackAndSaysWhenTheTrackDoes() throws {
        var (project, track, region, _) = try song()
        let other = try XCTUnwrap(project.tracks.last?.id)
        let insert = InsertID()
        try Command.addInsert(track: track, id: insert, plugin: StandardEffect.compressor.component, index: nil).apply(to: &project)
        XCTAssertFalse(RegionBake.hearsAnotherTrack(project, track: track))
        try Command.setInsertKeyInput(track: track, insert, key: track).apply(to: &project)
        XCTAssertFalse(RegionBake.hearsAnotherTrack(project, track: track), "its own track is in the cut")
        try Command.setInsertKeyInput(track: track, insert, key: other).apply(to: &project)
        XCTAssertTrue(RegionBake.hearsAnotherTrack(project, track: track))
        let cut = try XCTUnwrap(RegionBake.project(project, track: track, region: region))
        XCTAssertEqual(cut.tracks.first?.inserts.map(\.keyInput), [nil], "the cut is a song of its own")
        XCTAssertNoThrow(try ProjectCodec.decode(ProjectCodec.encode(cut)))
        try Command.setInsertBypass(track: track, insert, true).apply(to: &project)
        XCTAssertFalse(RegionBake.hearsAnotherTrack(project, track: track), "a bypassed insert is not baked")
        XCTAssertFalse(RegionBake.hearsAnotherTrack(project, track: TrackID()))
    }

    func testTheCutSongHoldsOnlyTheRegionOnAPlainTrack() throws {
        let (project, track, region, _) = try song()
        let cut = try XCTUnwrap(RegionBake.project(project, track: track, region: region))
        XCTAssertEqual(cut.tracks.map(\.id), [track])
        XCTAssertEqual(cut.tracks.first?.regions.map(\.id), [region])
        XCTAssertEqual(cut.tracks.first?.mixer, MixerStrip())
        XCTAssertTrue(cut.modRoutes.isEmpty, "the body never reaches a bake")
        XCTAssertNil(RegionBake.project(project, track: track, region: RegionID()))
        XCTAssertNil(RegionBake.project(project, track: TrackID(), region: region))
    }

    // MARK: - Stereo (W17)

    private let long = 60_000

    /// One audio track at −6 dB, panned 0.3, holding one region of a `long`-frame file a bar in.
    private func wideSong(left: [Float], right: [Float]) throws -> (Project, TrackID, RegionID, MediaFile, [MediaID: SampleBuffer]) {
        var project = Project(tempo: 120)
        let track = TrackID(), region = RegionID()
        let media = MediaFile(name: "Pad", path: "Media/pad.wav", frameCount: left.count, sampleRate: rate)
        try Command.addTrack(id: track, name: "Pad", kind: .audio, index: nil).apply(to: &project)
        try Command.addMedia(media).apply(to: &project)
        try Command.placeAudio(track: track, id: region, media: media.id,
                               start: MusicalTime.ticksPerBar(.common)).apply(to: &project)
        try Command.setVolume(.track(track), db: -6).apply(to: &project)
        try Command.setPan(.track(track), pan: 0.3).apply(to: &project)
        let buffer = try XCTUnwrap(SampleBuffer(left: left, right: right, sampleRate: rate))
        return (project, track, region, media, [media.id: buffer])
    }

    private func sine(_ hertz: Double, _ level: Double) -> [Float] {
        (0..<long).map { (index: Int) -> Float in Float(level * sin(2 * Double.pi * hertz * Double(index) / 48_000)) }
    }

    /// The song with the bake swapped in the way the app does it: the baked file on a new track at
    /// the original's fader and pan, without inserts, and the original region gone.
    private func swapped(_ project: Project, track: TrackID, region: RegionID, baked: RegionBake.Baked,
                         samples: [MediaID: SampleBuffer]) throws -> (Project, [MediaID: SampleBuffer]) {
        var song = project
        let original = try XCTUnwrap(project.track(track))
        let start = try XCTUnwrap(original.regions.first { $0.id == region }?.start)
        let media = MediaFile(name: "Pad (baked)", path: "Media/baked.wav", frameCount: baked.frameCount, sampleRate: rate)
        let bakedTrack = TrackID()
        try Command.addTrack(id: bakedTrack, name: "Pad Baked", kind: .audio, index: nil).apply(to: &song)
        try Command.setVolume(.track(bakedTrack), db: original.mixer.volumeDB).apply(to: &song)
        try Command.setPan(.track(bakedTrack), pan: original.mixer.pan).apply(to: &song)
        try Command.addMedia(media).apply(to: &song)
        try Command.placeAudio(track: bakedTrack, id: RegionID(), media: media.id, start: start).apply(to: &song)
        try Command.removeRegion(track: track, region).apply(to: &song)
        let buffer = try XCTUnwrap(SampleBuffer(left: baked.left, right: baked.right ?? baked.left, sampleRate: rate))
        var all = samples
        all[media.id] = buffer
        return (song, all)
    }

    private func loudness(_ result: OfflineRender.Result) -> Double {
        var meter = LoudnessMeter(sampleRate: result.sampleRate)
        result.left.withUnsafeBufferPointer { l in
            result.right.withUnsafeBufferPointer { r in
                guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                meter.process(left: lp, right: rp, count: Swift.min(l.count, r.count))
            }
        }
        return meter.integratedLoudness
    }

    /// A wide effect bakes both sides, and the baked region plays as the original did through its
    /// inserts: the two mixes null, side by side, outside the region's edge fades, at the same
    /// loudness.
    func testAWideEffectBakesBothSidesAndTheBakedRegionPlaysAsTheOriginalDid() throws {
        let sound = sine(330, 0.5)
        let (project, track, region, _, samples) = try wideSong(left: sound, right: sound)
        XCTAssertEqual(samples.values.first?.channelCount, 1, "the source is mono")
        let baked = try XCTUnwrap(RegionBake.render(project, track: track, region: region, sampleRate: rate,
                                                    samples: samples, effects: [Spread(sampleRate: rate)]))
        XCTAssertEqual(baked.channelCount, 2, "the effect made it wide, and the bake keeps it wide")
        XCTAssertEqual(baked.frameCount, long)

        let before = OfflineRender.render(project, sampleRate: rate, tailSeconds: 0, ringOutSeconds: 0, samples: samples,
                                          effects: [track: [Spread(sampleRate: rate)]])
        let (song, all) = try swapped(project, track: track, region: region, baked: baked, samples: samples)
        let after = OfflineRender.render(song, sampleRate: rate, tailSeconds: 0, ringOutSeconds: 0, samples: all)
        XCTAssertEqual(after.frameCount, before.frameCount)
        let start = 2 * 48_000   // a bar of 4/4 at 120 BPM
        var apart: Float = 0
        for i in (start + 64)..<(start + long - 64) {
            apart = Swift.max(apart, abs(after.left[i] - before.left[i]), abs(after.right[i] - before.right[i]))
        }
        XCTAssertLessThan(apart, 1e-5, "the baked region nulls against the original, side by side")
        XCTAssertGreaterThan(before.right.map { abs($0) }.max() ?? 0, 0.05, "the right side carries sound")
        XCTAssertEqual(loudness(after), loudness(before), accuracy: 0.01, "the loudness stays")
    }

    /// A stereo file bakes both sides as they are, the centre pan's gain taken back out of each.
    func testAStereoFileBakesBothSidesAsTheyAre() throws {
        let (project, track, region, _, samples) = try wideSong(left: sine(330, 0.5), right: sine(550, 0.25))
        let baked = try XCTUnwrap(RegionBake.render(project, track: track, region: region, sampleRate: rate,
                                                    samples: samples, effects: []))
        XCTAssertEqual(baked.channelCount, 2)
        let right = try XCTUnwrap(baked.right)
        let left = sine(330, 0.5), expected = sine(550, 0.25)
        for i in stride(from: 64, to: long - 64, by: 97) {
            XCTAssertEqual(baked.left[i], left[i], accuracy: 1e-5, "left \(i)")
            XCTAssertEqual(right[i], expected[i], accuracy: 1e-5, "right \(i)")
        }
    }

    func testTheBakedTrackKeepsLevelPanAndPlaceInTheRoom() throws {
        var song = Project()
        let source = TrackID(), baked = TrackID()
        for id in [source, baked] { try Command.addTrack(id: id, name: "Voice", kind: .audio, index: nil).apply(to: &song) }
        try Command.setVolume(.track(source), db: -6).apply(to: &song)
        try Command.setPan(.track(source), pan: 0.25).apply(to: &song)
        let plain = try XCTUnwrap(song.track(source))
        for command in RegionBake.placement(of: plain, on: baked) { try command.apply(to: &song) }
        XCTAssertNil(song.track(baked)?.spatialObject, "a track without a place gets none")
        let place = SpatialPosition(azimuth: 90, elevation: 30, distance: 1)
        try Command.setSpatialPosition(track: source, position: place).apply(to: &song)
        let placed = try XCTUnwrap(song.track(source))
        for command in RegionBake.placement(of: placed, on: baked) { try command.apply(to: &song) }
        XCTAssertEqual(song.track(baked)?.spatialObject?.position, place)
        XCTAssertEqual(song.track(baked)?.mixer.volumeDB, -6)
        XCTAssertEqual(song.track(baked)?.mixer.pan, 0.25)
    }
}
