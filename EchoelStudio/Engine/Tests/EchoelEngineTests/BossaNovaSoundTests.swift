import EchoelCore
import EchoelEngine
import XCTest

final class BossaNovaSoundTests: XCTestCase {
    func testSavedFaderAndPanReachTheBassStemAtBothRates() throws {
        let song = try BossaNovaSession.project()
        let bass = try XCTUnwrap(song.tracks.first { $0.name == "Bass" })
        var edited = song
        try Command.setVolume(.track(bass.id), db: bass.mixer.volumeDB - 12).apply(to: &edited)
        try Command.setPan(.track(bass.id), pan: -1).apply(to: &edited)
        let saved = try ProjectCodec.decode(ProjectCodec.encode(edited))
        for rate in [44_100, 48_000] {
            let dry = OfflineRender.render(song, sampleRate: Double(rate), isolating: bass.id, frameCount: rate)
            let mix = OfflineRender.render(saved, sampleRate: Double(rate), isolating: bass.id, frameCount: rate)
            XCTAssertEqual(mix.sampleRate, Double(rate))
            XCTAssertEqual(mix.frameCount, rate)
            XCTAssertGreaterThan(dry.peak, 0.001)
            XCTAssertGreaterThan(mix.peak, dry.peak * 0.30)
            XCTAssertLessThan(mix.peak, dry.peak * 0.40)
            XCTAssertTrue(mix.left.allSatisfy(\.isFinite))
            XCTAssertTrue(mix.right.allSatisfy { abs($0) < 0.000001 })
        }
    }

    func testPlayFromBarOneAndEverySceneHasSoundWithHeadroom() throws {
        let song = try BossaNovaSession.project()
        let rate = 48_000
        let framesPerScene = 8 * rate
        let mix = OfflineRender.render(song, sampleRate: Double(rate), tailSeconds: 0, ringOutSeconds: 0)
        XCTAssertGreaterThan(mix.frameCount, 31 * rate)
        XCTAssertLessThan(mix.peak, 0.9)
        XCTAssertTrue(mix.left.allSatisfy(\.isFinite))
        XCTAssertTrue(mix.right.allSatisfy(\.isFinite))
        for index in 0..<4 {
            let beginning = mix.left.dropFirst(index * framesPerScene).prefix(rate / 4)
            XCTAssertTrue(beginning.contains { abs($0) > 0.001 }, "Scene \(index + 1)")
        }
        for track in song.tracks {
            let stem = OfflineRender.render(song, sampleRate: Double(rate), tailSeconds: 0, ringOutSeconds: 0,
                                            isolating: track.id, frameCount: framesPerScene)
            XCTAssertGreaterThan(stem.peak, 0.001, track.name)
        }
    }
}
