import XCTest
import EchoelCore
import EchoelKernels
@testable import EchoelEngine

final class SketchAuditionTests: XCTestCase {
    func testBuiltInSketchActuallyRendersAndIsBounded() async throws {
        let song = try await MainActor.run {
            let store = ProjectStore()
            let proposal = try CreativeSketch.preview(in: store, bars: 2, seed: 3, feel: .balanced, fallback: .major)
            return proposal.isolatedSong
        }
        let sample = try XCTUnwrap(SketchAudition.render(song))
        XCTAssertGreaterThan(sample.frameCount, 0)
        XCTAssertLessThanOrEqual(sample.frameCount, SketchAudition.maximumFrames)
        XCTAssertEqual(sample.sampleRate, 48_000)
        let values = sample.copyFrames()
        XCTAssertTrue(values.allSatisfy(\.isFinite))
        XCTAssertTrue(values.contains { abs($0) > 0.0001 })
        XCTAssertLessThanOrEqual(values.map { abs($0) }.max() ?? 0, 0.850001)
        XCTAssertNil(SketchAudition.render(Project()))
    }
}

extension SketchAuditionTests {
    func testFieldSketchPreviewRendersStoredStandardDelayState() async throws {
        let song = try await MainActor.run {
            let store = ProjectStore()
            return try CreativeFieldSketch.preview(in: store, bars: 2, seed: 3, feel: .balanced,
                fallback: .major, interferencePulse: false, distance: 30, targetSeconds: 0.0731,
                targetInterval: 5).isolatedSong
        }
        let sample = try XCTUnwrap(SketchAudition.render(song))
        XCTAssertGreaterThan(sample.frameCount, 0)
        XCTAssertLessThanOrEqual(sample.frameCount, SketchAudition.maximumFrames)
        let values = sample.copyFrames()
        XCTAssertTrue(values.allSatisfy(\.isFinite))
        XCTAssertTrue(values.contains { abs($0) > 0.0001 })
        XCTAssertLessThanOrEqual(values.map(abs).max() ?? 1, 0.850001)
    }

    /// A NaN sample never reaches the preview: the render's peak drops a NaN level, so the gate
    /// checks every sample (audio-thread review of the convergence candidate, 2026-12-09).
    func testANaNSampleIsNeverHandedToThePreview() {
        let clean = OfflineRender.Result(left: [0.5, -0.25], right: [0.25, 0.5], sampleRate: 48_000, peak: 0.5)
        XCTAssertNotNil(SketchAudition.listenable(clean))
        for side in 0..<2 {
            var left = clean.left, right = clean.right
            if side == 0 { left[1] = .nan } else { right[0] = .infinity }
            let poisoned = OfflineRender.Result(left: left, right: right, sampleRate: 48_000, peak: 0.5)
            XCTAssertNil(SketchAudition.listenable(poisoned))
        }
    }

    func testALoudSketchIsOnlyAttenuated() throws {
        let loud = OfflineRender.Result(left: [1.7], right: [-1.7], sampleRate: 48_000, peak: 1.7)
        let buffer = try XCTUnwrap(SketchAudition.listenable(loud))
        XCTAssertEqual(buffer.copyFrames()[0], 0.85, accuracy: 1e-6)
        let quiet = OfflineRender.Result(left: [0.1], right: [0.1], sampleRate: 48_000, peak: 0.1)
        XCTAssertEqual(try XCTUnwrap(SketchAudition.listenable(quiet)).copyFrames()[0], 0.1, accuracy: 1e-7)
    }
}

extension SketchAuditionTests {
    /// Genesis previews hold one to five built-in tracks without inserts; each renders and is bounded.
    func testAGenesisPreviewOfOneToFiveTracksRenders() async throws {
        for parts in [Set([Genesis.Part.bass]), Set(Genesis.Part.allCases)] {
            let song = try await MainActor.run {
                var project = Project()
                project.context = MusicalContext(root: 7, scale: .major)
                return try Genesis.preview(in: ProjectStore(project: project), dna: GenesisDNA(seed: 9, bars: 2),
                                           parts: parts).isolatedSong
            }
            XCTAssertEqual(song.tracks.count, parts.count)
            let sample = try XCTUnwrap(SketchAudition.render(song), "\(parts.count) parts")
            XCTAssertLessThanOrEqual(sample.frameCount, SketchAudition.maximumFrames)
            let values = sample.copyFrames()
            XCTAssertTrue(values.allSatisfy(\.isFinite))
            XCTAssertTrue(values.contains { abs($0) > 0.0001 }, "it sounds")
            XCTAssertLessThanOrEqual(values.map(abs).max() ?? 1, 0.850001)
        }
    }
}


extension SketchAuditionTests {
    func testLayeredGenesisSoundDNAReachesFiniteAudibleOutput() async throws {
        let songs = try await MainActor.run {
            var project = Project()
            project.context = MusicalContext(root: 7, scale: .major)
            let store = ProjectStore(project: project)
            let dna = GenesisDNA(seed: 9, bars: 2)
            return try [UInt64(31), UInt64(32), UInt64(31)].map { seed in
                try Genesis.preview(in: store, dna: dna, parts: Set(Genesis.Part.allCases),
                                    sound: GenesisSoundDNA(seed: seed)).isolatedSong
            }
        }
        let buffers = try songs.map { song -> [Float] in
            XCTAssertEqual(song.tracks.count, 8)
            let sample = try XCTUnwrap(SketchAudition.render(song))
            XCTAssertLessThanOrEqual(sample.frameCount, SketchAudition.maximumFrames)
            let values = sample.copyFrames()
            XCTAssertTrue(values.allSatisfy(\.isFinite))
            XCTAssertTrue(values.contains { abs($0) > 0.0001 })
            XCTAssertLessThanOrEqual(values.map(abs).max() ?? 1, 0.850001)
            return values
        }
        XCTAssertEqual(buffers[0].count, buffers[1].count)
        XCTAssertNotEqual(buffers[0], buffers[1], "the sound seed must affect the real render")
        // The sound settings and notes are deterministic. Do not equate exact audio bytes across
        // independent renders: the engine may use voice-local initialization or other state.
        XCTAssertEqual(songs[0].tracks.map(\.instrument), songs[2].tracks.map(\.instrument))
    }
}

extension SketchAuditionTests {
    func testGenesisPhraseLiftRendersADifferentBoundedTone() async throws {
        let pair = try await MainActor.run {
            let store = ProjectStore()
            let dna = GenesisDNA(seed: 9, bars: 1)
            let sound = GenesisSoundDNA(seed: 31)
            return try [Genesis.PhraseTone.pure, .lift].map { tone in
                try Genesis.preview(in: store, dna: dna, parts: [.arpeggio, .bass], sound: sound,
                                    phraseTone: tone).isolatedSong
            }
        }
        XCTAssertEqual(pair[0].tracks.last?.clips.map(\.length), pair[1].tracks.last?.clips.map(\.length))
        let rendered = try pair.map { song in
            let audio = try XCTUnwrap(SketchAudition.render(song))
            XCTAssertLessThanOrEqual(audio.frameCount, SketchAudition.maximumFrames)
            let samples = audio.copyFrames()
            XCTAssertTrue(samples.allSatisfy(\.isFinite))
            XCTAssertGreaterThan(samples.map(abs).max() ?? 0, 0.001)
            XCTAssertLessThanOrEqual(samples.map(abs).max() ?? 1, 0.850001)
            return samples
        }
        XCTAssertEqual(rendered[0].count, rendered[1].count)
        XCTAssertGreaterThan(zip(rendered[0], rendered[1]).map { abs($0 - $1) }.max() ?? 0, 0.0001)
    }
}
