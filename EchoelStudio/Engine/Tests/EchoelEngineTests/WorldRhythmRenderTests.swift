import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation
import XCTest

final class WorldRhythmRenderTests: XCTestCase {
    func testRealKitIsWrittenInPadOrderAndPlaysAgainAfterCodecRoundTrip() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let kit = try WorldRhythmRender(tone: -0.5)
        try kit.write(in: temp)
        let url = try XCTUnwrap(kit.file.url(in: temp))
        let wave = try Data(contentsOf: url)
        XCTAssertEqual(wave.count, 58 + kit.buffer.frameCount * 4)
        XCTAssertEqual(wave[22], 1)
        XCTAssertEqual(wave[20], 3)
        let restored: [Float] = wave.dropFirst(58).withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            (0..<kit.buffer.frameCount).map { bytes.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) }
        }
        XCTAssertEqual(restored, kit.buffer.copyFrames())
        XCTAssertEqual(restored, WorldKit.voices.flatMap { WorldPercussion.bakeSample(note: $0, tone: -0.5) })
        let clip = WorldRhythm.defaultRhythm.clip(part: .variation, seed: 777)
        let track = TrackID()
        var project = Project(tempo: 150)
        for command in try kit.commands(clip: clip, at: 0, track: track, body: true, spatial: true, expression: true) {
            try command.apply(to: &project)
        }
        let song = try ProjectCodec.decode(ProjectCodec.encode(project))
        XCTAssertEqual(song, project)
        let sample = try XCTUnwrap(SampleBuffer(samples: restored, sampleRate: kit.file.sampleRate))
        let reference = OfflineRender.render(song, samples: [kit.file.id: sample], frameCount: 67_200, headphoneSpatial: true)
        XCTAssertTrue(reference.left.allSatisfy(\.isFinite))
        XCTAssertTrue(reference.right.allSatisfy(\.isFinite))
        XCTAssertGreaterThan(reference.peak, 0.01)
        XCTAssertLessThan(reference.peak, 1)
        XCTAssertNotEqual(reference.left, reference.right)
        let dry = OfflineRender.render(song, samples: [kit.file.id: sample], frameCount: 67_200)
        XCTAssertNotEqual(dry.left, reference.left)
        let preview = try kit.audition(clip: clip, bpm: 150, spatial: true, expression: true)
        let frames = preview.copyFrames()
        XCTAssertGreaterThanOrEqual(preview.frameCount, 67_200)
        XCTAssertTrue(frames.allSatisfy { $0.isFinite && abs($0) <= 0.851 })
        XCTAssertEqual(preview.channelCount, 2)
        for index in stride(from: 0, to: 67_200, by: 127) {
            XCTAssertEqual(frames[index * 2], reference.left[index], accuracy: 1e-5)
            XCTAssertEqual(frames[index * 2 + 1], reference.right[index], accuracy: 1e-5)
        }
    }

    func testAuditionRejectsInvalidTempoAndLimitsVerySlowPhrases() throws {
        let kit = try WorldRhythmRender(tone: 0)
        let clip = WorldRhythm.defaultRhythm.clip(part: .phrase)
        XCTAssertThrowsError(try kit.audition(clip: clip, bpm: .nan, spatial: false, expression: false))
        let result = try kit.audition(clip: clip, bpm: 30, spatial: false, expression: false)
        XCTAssertEqual(result.frameCount, SketchAudition.maximumFrames)
    }
}
