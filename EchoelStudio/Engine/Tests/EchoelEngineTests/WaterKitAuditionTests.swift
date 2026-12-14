import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation
import XCTest

final class WaterKitAuditionTests: XCTestCase {
    private let rate = 8_000.0
    private let size = 2_400
    private let generation = 7

    func testNativePreviewRendersExactlyThePreparedPadBeforeMonitorGain() throws {
        let (song, input, proposal) = try fixture()
        let before = try ProjectCodec.encode(song)
        let preview = try WaterKitAudition(source: proposal, documentGeneration: generation,
                                         left: input, right: input.map { -$0 / 2 }, decodedSampleRate: rate)
        let kit = try XCTUnwrap(preview.prepared(in: song, documentGeneration: generation))
        let player = PreviewPlayer()
        let fadeFrames = Int(rate * PreviewPlayer.fadeSeconds)
        for pad in kit.pads {
            let buffer = try XCTUnwrap(preview.buffer(for: pad.role, in: song, documentGeneration: generation))
            XCTAssertEqual(buffer.frameCount, pad.left.count)
            XCTAssertEqual(buffer.sampleRate, kit.sampleRate)
            XCTAssertEqual(buffer.channelCount, 2)
            XCTAssertEqual(Int(buffer.rootPitch), pad.role.midiNote)
            let interleaved = buffer.copyFrames()
            XCTAssertEqual(Array(stride(from: 0, to: interleaved.count, by: 2)).map { interleaved[$0] }, pad.left)
            XCTAssertEqual(Array(stride(from: 1, to: interleaved.count, by: 2)).map { interleaved[$0] }, pad.right)
            let take = player.play(buffer)
            var left = [Float](repeating: 0, count: buffer.frameCount + 32)
            var right = left
            let count = left.count
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    player.render(left: l.baseAddress!, right: r.baseAddress!, frames: count, outputRate: rate)
                }
            }
            XCTAssertFalse(player.isPlaying(take))
            for i in fadeFrames..<(buffer.frameCount - fadeFrames) {
                XCTAssertEqual(left[i], pad.left[i] * PreviewPlayer.level, accuracy: 1e-6)
                XCTAssertEqual(right[i], pad.right[i] * PreviewPlayer.level, accuracy: 1e-6)
            }
            XCTAssertGreaterThan(left.reduce(Float.zero) { max($0, abs($1)) }, 0.0001)
            XCTAssertTrue(left.suffix(32).allSatisfy { $0 == 0 })
            XCTAssertTrue(right.suffix(32).allSatisfy { $0 == 0 })
        }
        XCTAssertEqual(try ProjectCodec.encode(song), before)
    }

    func testNewSongOrChangedSamplerInvalidatesPlaybackAndPreparedPayload() throws {
        let (original, input, proposal) = try fixture()
        var song = original
        let made = try WaterKitAudition(source: proposal, documentGeneration: generation,
                                       left: input, decodedSampleRate: rate)
        XCTAssertNotNil(made.prepared(in: original, documentGeneration: generation))
        XCTAssertNil(made.buffer(for: .kick, in: original, documentGeneration: generation + 1))
        XCTAssertNil(made.prepared(in: original, documentGeneration: generation + 1))
        try Command.addTrack(id: TrackID(), name: "Other", kind: .audio, index: nil).apply(to: &song)
        XCTAssertTrue(made.matches(song, documentGeneration: generation))
        XCTAssertNotNil(made.buffer(for: .hat, in: song, documentGeneration: generation))
        try Command.setSamplerSlices(proposal.track, [SampleSlice(start: 0), SampleSlice(start: 320)])
            .apply(to: &song)
        XCTAssertNil(made.buffer(for: .snare, in: song, documentGeneration: generation))
        XCTAssertNil(made.prepared(in: song, documentGeneration: generation))

        song = original
        let replacement = MediaFile(name: "Other", path: "Media/other.wav", frameCount: input.count, sampleRate: rate)
        try Command.addMedia(replacement).apply(to: &song)
        try Command.setInstrumentSample(proposal.track, replacement.id).apply(to: &song)
        XCTAssertFalse(made.matches(song, documentGeneration: generation))
    }

    func testMismatchedSourceDecodeNeverBuildsAProposal() throws {
        let (_, input, proposal) = try fixture()
        XCTAssertThrowsError(try WaterKitAudition(source: proposal, documentGeneration: generation,
                                                left: input, decodedSampleRate: 16_000)) {
            XCTAssertEqual($0 as? WaterKitAudition.Failure, .wrongSourceShape)
        }
        XCTAssertThrowsError(try WaterKitAudition(source: proposal, documentGeneration: generation,
                                                left: Array(input.dropLast()), decodedSampleRate: rate))
        XCTAssertThrowsError(try WaterKitAudition(source: proposal, documentGeneration: generation,
                                                left: input, right: [0], decodedSampleRate: rate))
    }

    @MainActor
    func testPrivateMonitorCannotFeedTheProgramOrExport() async throws {
        let (song, input, proposal) = try fixture()
        let prepared = try WaterKitAudition(source: proposal, documentGeneration: generation,
                                           left: input, right: input.map { -$0 / 2 }, decodedSampleRate: rate)
        let local = try XCTUnwrap(WaterKitLocalMonitor(sampleRate: rate, channelCount: 2))
        XCTAssertNil(WaterKitLocalMonitor(sampleRate: rate, channelCount: 1))
        XCTAssertNil(WaterKitLocalMonitor(sampleRate: rate, channelCount: 4))
        XCTAssertNil(WaterKitLocalMonitor(sampleRate: .nan, channelCount: 2))
        let program = PreviewPlayer()
        let baseline = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 0.125, count: 2_400),
                                                  sampleRate: rate))
        program.play(baseline)
        let clean = OfflineRender.render(song, sampleRate: rate, tailSeconds: 0.01)
        XCTAssertNotNil(local.play(prepared, role: .kick, in: song, documentGeneration: generation))
        var broadcast = [Float](repeating: 0, count: 512)
        var broadcastRight = broadcast
        broadcast.withUnsafeMutableBufferPointer { left in
            broadcastRight.withUnsafeMutableBufferPointer { right in
                program.render(left: left.baseAddress!, right: right.baseAddress!, frames: left.count, outputRate: rate)
            }
        }
        let sides = monitorBlock(local)
        XCTAssertGreaterThan(sides.left.reduce(Float.zero) { max($0, abs($1)) }, 0.0001)
        XCTAssertEqual(broadcast[256], 0.125 * PreviewPlayer.level, accuracy: 1e-6)
        XCTAssertEqual(broadcastRight[256], broadcast[256])
        let during = OfflineRender.render(song, sampleRate: rate, tailSeconds: 0.01)
        XCTAssertEqual(during.left, clean.left)
        XCTAssertEqual(during.right, clean.right)
    }

    @MainActor
    func testStaleOrReplacedLocalRouteCannotReplayPendingAudio() async throws {
        let (song, input, proposal) = try fixture()
        let prepared = try WaterKitAudition(source: proposal, documentGeneration: generation,
                                           left: input, decodedSampleRate: rate)
        let old = try XCTUnwrap(WaterKitLocalMonitor(sampleRate: rate, channelCount: 2))
        XCTAssertNil(old.play(prepared, role: .snare, in: song, documentGeneration: generation + 1))
        XCTAssertNotNil(old.play(prepared, role: .snare, in: song, documentGeneration: generation))
        XCTAssertTrue(monitorBlock(old, reportedRate: 16_000).left.allSatisfy { $0 == 0 })
        XCTAssertTrue(monitorBlock(old).left.allSatisfy { $0 == 0 })
        XCTAssertNil(old.play(prepared, role: .snare, in: song, documentGeneration: generation))
        let fresh = try XCTUnwrap(WaterKitLocalMonitor(sampleRate: rate, channelCount: 2))
        XCTAssertTrue(monitorBlock(fresh).left.allSatisfy { $0 == 0 })
        XCTAssertNotNil(fresh.play(prepared, role: .snare, in: song, documentGeneration: generation))
        fresh.invalidate()
        XCTAssertTrue(monitorBlock(fresh).left.allSatisfy { $0 == 0 })
        XCTAssertNil(fresh.play(prepared, role: .snare, in: song, documentGeneration: generation))
    }

    private func monitorBlock(_ local: WaterKitLocalMonitor, reportedRate: Double? = nil)
        -> (left: [Float], right: [Float]) {
        var left = [Float](repeating: 1, count: 512)
        var right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                local.render(left: l.baseAddress!, right: r.baseAddress!, frames: l.count,
                             routeSampleRate: reportedRate ?? rate)
            }
        }
        return (left, right)
    }

    private func fixture() throws -> (Project, [Float], BreakSlicing.Draft) {
        let input: [Float] = (0..<(size * 4)).map { i in
            let t = Double(i % size) / rate
            switch i / size {
            case 0: return Float(0.7 * sin(2 * .pi * 70 * t) * exp(-t * 20))
            case 1: return Float(0.5 * sin(2 * .pi * 900 * t) * exp(-t * 25))
            case 2: return Float((i.isMultiple(of: 2) ? 0.3 : -0.3) * exp(-t * 45))
            default: return Float(0.25 * sin(2 * .pi * 350 * t))
            }
        }
        var song = Project(tempo: 120)
        let track = TrackID()
        let source = MediaFile(name: "Synthetic fixture", path: "Media/fixture.wav",
                               frameCount: input.count, sampleRate: rate)
        try Command.addTrack(id: track, name: "Sampler", kind: .instrument, index: nil).apply(to: &song)
        try Command.setInstrumentDevice(track, .sampler).apply(to: &song)
        try Command.addMedia(source).apply(to: &song)
        try Command.setInstrumentSample(track, source.id).apply(to: &song)
        let lane = try XCTUnwrap(song.track(track))
        let proposal = try XCTUnwrap(BreakSlicing.Draft(track: lane, file: source,
                                                      starts: (0..<4).map { $0 * size }, bpm: nil))
        return (song, input, proposal)
    }
}
