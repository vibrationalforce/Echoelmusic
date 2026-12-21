import EchoelCore
import EchoelDSP
import EchoelKernels
import XCTest
@testable import EchoelEngine

final class VoiceAuditionTests: XCTestCase {
    func testHumMakesFiniteAudiblePreviewAndRejectsRoutedSong() async throws {
        let dry = try await MainActor.run {
            let take = [VoiceTone(pitch: 64, velocity: 96, start: 0, duration: 0.4)]
            let proposal = try VoiceCue().preview(in: ProjectStore(), selected: nil, bar: 3, tones: take, snap: false)
            return try XCTUnwrap(proposal.audition)
        }
        let output = await SketchAudition.worker.renderVoice(dry)
        let sample = try XCTUnwrap(output)
        XCTAssertTrue(sample.copyFrames().allSatisfy { $0.isFinite && abs($0) < 0.851 })
        XCTAssertTrue(sample.copyFrames().contains { abs($0) > 0.0001 })
        var routed = dry
        routed.tracks[0].output = 2
        let rejected = await SketchAudition.worker.renderVoice(routed)
        XCTAssertNil(rejected)
    }
}
