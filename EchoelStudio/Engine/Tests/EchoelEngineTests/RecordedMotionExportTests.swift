import EchoelCore
import EchoelDSP
import Foundation
import XCTest
@testable import EchoelEngine

final class RecordedMotionExportTests: XCTestCase {
    private static let rate = 48_000.0
    private static let length = 24_000

    private static func fixture() throws -> (Project, TrackID, MediaID) {
        let media = MediaFile(name: "Reference", path: "Media/reference.wav", frameCount: length, sampleRate: rate)
        let track = Track(name: "Reference", kind: .audio, regions: [AudioRegion(media: media.id, start: 0, length: length)])
        var song = Project(tempo: 120, tracks: [track], media: [media])
        try Command.setModRoute(ModulationRoute(source: .motionTiltX, target: .pan(track.id), depth: 1,
                                                polarity: .bipolar)).apply(to: &song)
        return (song, track.id, media.id)
    }

    private static func take(enabled: Bool = true) -> BodyTake {
        BodyTake(source: .motionTiltX, enabled: enabled, runs: [
            .init(points: [.init(tick: 0, value: 0), .init(tick: 160, value: 0)]),
            .init(points: [.init(tick: 320, value: 1), .init(tick: 480, value: 1)])
        ])
    }

    func testCaptureSaveReopenProducesTheSameWAVWithLeftGapAndRight() async throws {
        let (song, _, media) = try Self.fixture()
        let recorded = try await MainActor.run {
            let store = ProjectStore(project: song)
            var capture = PhoneMotionRecording()
            for (tick, reading) in [(0.0, 0.0 as Double?), (160, 0), (161, nil), (320, 1), (480, 1)] {
                capture.record(at: tick) { $0 == .motionTiltX ? reading : nil }
            }
            XCTAssertEqual(try capture.commit(to: store).channels, 1)
            let saved = store.project
            store.undo()
            XCTAssertEqual(store.project, song)
            return saved
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = ProjectLibrary(directory: directory)
        let package = library.newURL(for: "Movement")
        try library.write(recorded, to: package)
        let mediaURL = try XCTUnwrap(recorded.mediaFile(media)?.url(in: package))
        try FileManager.default.createDirectory(at: mediaURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let reference = [Float](repeating: 0.25, count: Self.length)
        let mediaBytes = WAVFile.data(left: reference, right: reference, sampleRate: Self.rate)
        try mediaBytes.write(to: mediaURL, options: .atomic)
        let opened = try library.read(package)
        XCTAssertEqual(opened, recorded)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(opened.mediaFile(media)?.url(in: package))), mediaBytes)
        let sample = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 0.25, count: Self.length), sampleRate: Self.rate))
        let rendered = OfflineRender.render(opened, sampleRate: Self.rate, samples: [media: sample], frameCount: Self.length)
        let first = WAVFile.data(left: rendered.left, right: rendered.right, sampleRate: Self.rate)
        let second = OfflineRender.render(opened, sampleRate: Self.rate, samples: [media: sample], frameCount: Self.length)
        XCTAssertEqual(first, WAVFile.data(left: second.left, right: second.right, sampleRate: Self.rate))
        XCTAssertGreaterThan(rendered.left[2000], 0.1)
        XCTAssertEqual(rendered.right[2000], 0, accuracy: 0.00001)
        XCTAssertGreaterThan(rendered.left[6000], 0.1)
        XCTAssertEqual(rendered.left[6000], rendered.right[6000], accuracy: 0.00001)
        XCTAssertGreaterThan(rendered.right[10000], 0.1)
        XCTAssertEqual(rendered.left[10000], 0, accuracy: 0.00001)
    }

    func testOfflineGainGridUsesAbsoluteSongTimeAcrossBufferSizesAndTempoRamps() throws {
        let sample = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 0.25, count: Self.length), sampleRate: Self.rate))
        for ramp in [false, true] {
            var (song, _, media) = try Self.fixture()
            var take = Self.take()
            if ramp {
                song.tempoChanges = [TempoChange(tick: 720, bpm: 180, curve: .linear)]
                take.runs[0].points[1].value = 0.8
            }
            try Command.setBodyTake(take).apply(to: &song)
            let samples = [media: sample]
            let offline = OfflineRender.render(song, sampleRate: Self.rate, samples: samples, frameCount: Self.length)
            for block in [64, 127, 512, 1024] {
                let input = ModulationInputs()
                input.set(.motionTiltX, 1)
                let core = EngineCore(sampleRate: Self.rate)
                var slots = SlotAssigner(capacity: core.slotCapacity)
                slots.update(for: song)
                core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: song), project: song, slots: slots.slots,
                                            sampleRate: Self.rate, generation: 1, samples: samples, modulation: input, renderRecordedMotion: true))
                core.play()
                var left = [Float](repeating: 0, count: Self.length)
                var right = left
                left.withUnsafeMutableBufferPointer { leftBuffer in
                    right.withUnsafeMutableBufferPointer { rightBuffer in
                        guard let l = leftBuffer.baseAddress, let r = rightBuffer.baseAddress else { return }
                        for offset in stride(from: 0, to: Self.length, by: block) {
                            core.render(frameCount: min(block, Self.length - offset), left: l + offset, right: r + offset)
                        }
                    }
                }
                // Splitting a Float stereo gain ramp at sample 127 can round a sample differently.
                // Its largest allowed error here is a single 24-bit PCM sample unit.
                var error: Float = 0
                for i in left.indices {
                    error = max(error, abs(left[i] - offline.left[i]), abs(right[i] - offline.right[i]))
                }
                XCTAssertLessThanOrEqual(error, ramp ? 1.0 / 8388608 : 0, "ramp=\(ramp) frames=\(block)")
                XCTAssertEqual(left[6000], right[6000], accuracy: 1.0 / 8388608)
                XCTAssertEqual(left[6000], offline.left[6000])
            }
        }
    }

    func testOnlyExplicitOfflineSnapshotsReadRecordedMotionAndDisabledTakesStayNeutral() throws {
        var (song, track, _) = try Self.fixture()
        try Command.setBodyTake(Self.take()).apply(to: &song)
        let inputs = ModulationInputs()
        inputs.set(.motionTiltX, 1)
        let cells = try XCTUnwrap(MixModulation(.pan(track), in: song, inputs: inputs))
        XCTAssertGreaterThan(cells.value(0, at: 0), 0, "live monitoring keeps the current sensor reading")
        XCTAssertNil(MixModulation(.pan(track), in: song, inputs: nil))
        try Command.setBodyTake(Self.take(enabled: false)).apply(to: &song)
        let muted = MixModulation(.pan(track), in: song, inputs: nil, follower: nil, recordings: .init(song))
        XCTAssertNil(muted)
    }
}
