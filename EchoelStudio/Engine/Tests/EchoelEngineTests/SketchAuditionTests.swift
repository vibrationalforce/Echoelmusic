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
}
