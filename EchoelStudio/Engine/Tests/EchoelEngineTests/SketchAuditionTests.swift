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
