import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelEngine

/// A constant mono reference makes changes in either channel attributable to the
/// automation alone. At 48 kHz and 120 BPM one sixteenth spans 6,000 frames.
final class StepMotionPlaybackTests: XCTestCase {
    private static let rate = 48_000.0
    private static let frames = 108_000
    private static let bar: Range<Tick> = 0..<3_840

    private static func fixture() async throws -> (Project, Project, [MediaID: SampleBuffer]) {
        let media = MediaFile(name: "Reference", path: "Media/reference.wav", frameCount: frames, sampleRate: rate)
        let region = AudioRegion(media: media.id, start: 0, length: frames)
        let track = Track(name: "Reference", kind: .audio, regions: [region])
        let dry = Project(tempo: 120, tracks: [track], media: [media])
        let fader = try XCTUnwrap(dry.descriptor(for: .volume(track.id)))
        let wet = try await MainActor.run {
            let store = ProjectStore(project: dry)
            let preview = try StepMotion.preview(in: store, track: track.id, range: bar, step: 240, lanes: [
                .init(target: .pan(track.id), values: [0.2, 0.5, 0.8]),
                .init(target: .volume(track.id), values: [fader.normalized(0), fader.normalized(-12)])
            ])
            try preview.apply(to: store)
            return store.project
        }
        let source = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 0.25, count: frames), sampleRate: rate))
        return (dry, try ProjectCodec.decode(ProjectCodec.encode(wet)), [media.id: source])
    }

    func testReopenedThreeStepPanAndTwoStepFaderMeetEverySixStepsAndRelease() async throws {
        let (dry, wet, samples) = try await Self.fixture()
        let reference = OfflineRender.render(dry, sampleRate: Self.rate, samples: samples, frameCount: Self.frames)
        let mix = OfflineRender.render(wet, sampleRate: Self.rate, samples: samples, frameCount: Self.frames)
        guard reference.left.count == Self.frames, reference.right.count == Self.frames,
              mix.left.count == Self.frames, mix.right.count == Self.frames else {
            return XCTFail("Both renders must include the bar and the following two steps.")
        }
        XCTAssertGreaterThan(reference.left[12_000], 0.05)
        XCTAssertEqual(reference.left[12_000], reference.right[12_000], accuracy: 1e-6)
        XCTAssertGreaterThan(mix.right[12_000], 2 * mix.left[12_000])
        XCTAssertGreaterThan(mix.left[18_000], 2 * mix.right[18_000])
        // Halfway through step 3 both parameters cross their midpoint,
        // centered with a -6 dB level, regardless of the fader's nonlinear taper.
        XCTAssertEqual(mix.left[15_000], reference.left[15_000] * 0.501187, accuracy: 0.0001)
        XCTAssertEqual(mix.right[15_000], reference.right[15_000] * 0.501187, accuracy: 0.0001)
        // The pan repeats, while the fader changes by 12 dB on every other cycle.
        // Allow for gain interpolation on the engine's 64-frame grid.
        XCTAssertEqual(mix.left[36_000] / mix.left[18_000], 3.981, accuracy: 0.1)
        XCTAssertEqual(mix.left[36_000], mix.left[72_000], accuracy: 0.003)
        XCTAssertEqual(mix.right[36_000], mix.right[72_000], accuracy: 0.003)
        XCTAssertEqual(mix.left[102_000], reference.left[102_000], accuracy: 1e-6)
        XCTAssertEqual(mix.right[102_000], reference.right[102_000], accuracy: 1e-6)
    }

    func testLiveBuffersMatchExportAndRestartMotionAtTheSongLoop() async throws {
        let (_, wet, samples) = try await Self.fixture()
        let export = OfflineRender.render(wet, sampleRate: Self.rate, samples: samples, frameCount: Self.frames)
        guard export.left.count == Self.frames, export.right.count == Self.frames else {
            return XCTFail("Incomplete export")
        }
        for block in [127, 512] {
            let core = EngineCore(sampleRate: Self.rate)
            var slots = SlotAssigner(capacity: core.slotCapacity)
            slots.update(for: wet)
            core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: wet), project: wet, slots: slots.slots,
                                        sampleRate: Self.rate, generation: 1, samples: samples))
            core.setLoop(Self.bar)
            core.play()
            var left = [Float](repeating: 0, count: Self.frames)
            var right = left
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let a = l.baseAddress, let b = r.baseAddress else { return }
                    for i in stride(from: 0, to: Self.frames, by: block) {
                        core.render(frameCount: min(block, Self.frames - i), left: a + i, right: b + i)
                    }
                }
            }
            XCTAssertEqual(core.wrapCount, 1)
            XCTAssertTrue(left.allSatisfy(\.isFinite) && right.allSatisfy(\.isFinite))
            // Exclude the seam ramps. Step 16 is not a multiple of the pan cycle.
            var error: Float = 0
            for i in 512..<Self.frames where abs(i - 96_000) > 512 {
                let expected = i % 96_000
                error = max(error, abs(left[i] - export.left[expected]), abs(right[i] - export.right[expected]))
            }
            XCTAssertLessThan(error, 0.000_001, "block size \(block)")
            XCTAssertGreaterThan(left[102_000], 0.01)
            XCTAssertLessThan(left[102_000], export.left[102_000] / 2)
        }
    }
}
