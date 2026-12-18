import EchoelCore
import EchoelDSP
import EchoelEngine
import XCTest

final class VideoPadMixBusTests: XCTestCase {
    /// Identical instruments hard left and right make the actual mixer output a
    /// direct measurement of the layer weights. Both keys stay held throughout.
    private func duet(spatial: Bool = false) throws -> (EngineCore, VideoPadMixBus) {
        var song = Project(tempo: 150)
        let movie = MediaFile(name: "Scene", path: "Media/Scene.mov", frameCount: 48_000,
                              sampleRate: 48_000, kind: .video)
        let audio = MediaID()
        try Command.addMedia(movie).apply(to: &song)
        try Command.addMedia(MediaFile(id: audio, name: "Stereo", path: VideoPadPlan.path(source: movie.id, audio: audio),
                                       frameCount: 48_000, sampleRate: 48_000)).apply(to: &song)
        let ids = [TrackID(), TrackID()]
        for (i, id) in ids.enumerated() {
            try Command.addTrack(id: id, name: "Layer \(i)", kind: .instrument, index: nil).apply(to: &song)
            try Command.setInstrumentDevice(id, .sampler).apply(to: &song)
            try Command.setInstrumentSample(id, audio).apply(to: &song)
            try Command.setSamplerSlices(id, [.init(start: 0), .init(start: 24_000)]).apply(to: &song)
            try Command.setPan(.track(id), pan: i == 0 ? -1 : 1).apply(to: &song)
        }
        let mix = try XCTUnwrap(VideoPadMixBus(tracks: ids, project: song, pose: .corner(0)))
        XCTAssertNil(VideoPadMixBus(tracks: [ids[0], ids[0]], project: song, pose: .corner(0)))
        XCTAssertTrue(mix.matches(song))
        let tone = (0..<48_000).map { (index: Int) -> Float in
            0.125 * Float(sin(Double(index % 64) * Double.pi / 32))
        }
        let buffer = try XCTUnwrap(SampleBuffer(samples: tone, sampleRate: 48_000))
        let engine = EngineCore(sampleRate: 48_000, slotCapacity: 2)
        engine.setClickEnabled(false)
        engine.setHeadphoneSpatial(spatial)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: song), project: song,
                                      slots: [ids[0]: 0, ids[1]: 1], sampleRate: 48_000, generation: 1,
                                      samples: [audio: buffer], videoMix: mix))
        _ = levels(engine)
        for slot in 0...1 { engine.playLive(slot: slot, status: 0x91, 36, 110) }
        return (engine, mix)
    }

    /// The first blocks include the gain ramp and headphone crossfade.
    private func levels(_ engine: EngineCore) -> (Float, Float) {
        var left = [Float](repeating: 0, count: 256)
        var right = left
        for _ in 0..<12 {
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let a = l.baseAddress, let b = r.baseAddress else { return }
                    engine.render(frameCount: 256, left: a, right: b)
                }
            }
            XCTAssertTrue(left.allSatisfy(\.isFinite) && right.allSatisfy(\.isFinite))
        }
        return (left.reduce(0) { $0 + abs($1) }, right.reduce(0) { $0 + abs($1) })
    }

    func testLiveLayerMovementAndCancellationRestoreTheUnweightedMixWithoutRetriggering() throws {
        let (engine, mix) = try duet()
        let first = levels(engine)
        XCTAssertGreaterThan(first.0, 0.1)
        XCTAssertEqual(first.1, 0, accuracy: 0.00001)
        mix.move(.corner(1))
        let other = levels(engine)
        XCTAssertEqual(other.0, 0, accuracy: 0.00001)
        XCTAssertEqual(other.1, first.0, accuracy: 0.0001)
        mix.move(.init(x: 0.25))
        let blend = levels(engine)
        XCTAssertEqual(blend.0, first.0 * 0.75, accuracy: 0.0001)
        XCTAssertEqual(blend.1, first.0 * 0.25, accuracy: 0.0001)
        mix.close()
        mix.move(.corner(0))
        let restored = levels(engine)
        XCTAssertEqual(restored.0, first.0, accuracy: 0.0001)
        XCTAssertEqual(restored.1, first.0, accuracy: 0.0001)
        for slot in 0...1 { XCTAssertEqual(engine.videoPadPosition(slot: slot)?.frame, 12_288) }
    }

    func testHeadphoneMonitorFollowsTheSameLayersWhileTransportRuns() throws {
        let (engine, mix) = try duet(spatial: true)
        engine.play()
        let left = levels(engine)
        XCTAssertGreaterThan(left.0, left.1)
        XCTAssertGreaterThan(left.1, 0)
        mix.move(.corner(1))
        let right = levels(engine)
        XCTAssertGreaterThan(right.1, right.0)
        XCTAssertGreaterThan(right.0, 0)
    }
}
