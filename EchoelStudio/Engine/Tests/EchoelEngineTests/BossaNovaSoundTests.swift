import EchoelCore
import EchoelEngine
import XCTest

final class BossaNovaSoundTests: XCTestCase {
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
