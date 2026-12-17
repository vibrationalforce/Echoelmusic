import EchoelDSP
import EchoelEngine
import XCTest

final class StreamPreviewFenceTests: XCTestCase {
    private func render(_ p: PreviewPlayer, at host: UInt64, offset: Int = 0) -> [Float] {
        var left = [Float](repeating: 0.125, count: 512)
        var right = left
        p.render(left: &left, right: &right, frames: 512, outputRate: 48_000, hostTime: host, offset: offset)
        XCTAssertEqual(left, right)
        return left
    }

    func testBlocksInFlightAndSuppressesPrivateAudioUntilTheStreamEnds() throws {
        let preview = PreviewPlayer()
        let sample = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 1, count: 8192), sampleRate: 48_000))
        let take = preview.play(sample)
        XCTAssertTrue(render(preview, at: 100).contains { $0 > 0.25 })
        let token = preview.reserveForProgram(true)
        XCTAssertFalse(preview.isPlaying(take))
        XCTAssertEqual(preview.play(sample), 0)
        XCTAssertFalse(preview.permitsProgramBuffer(token: token, hostTime: 500))
        let program = [Float](repeating: 0.125, count: 512)
        XCTAssertEqual(render(preview, at: 100, offset: 512), program)
        XCTAssertFalse(preview.permitsProgramBuffer(token: token, hostTime: 500), "a partial render is not proof")
        XCTAssertEqual(render(preview, at: 0), program)
        XCTAssertFalse(preview.permitsProgramBuffer(token: token, hostTime: 500), "no valid clock")
        XCTAssertEqual(render(preview, at: 200), program)
        XCTAssertFalse(preview.permitsProgramBuffer(token: token, hostTime: 199))
        XCTAssertTrue(preview.permitsProgramBuffer(token: token, hostTime: 200))
        XCTAssertFalse(preview.permitsProgramBuffer(token: token, hostTime: 0))
        preview.reserveForProgram(false)
        XCTAssertFalse(preview.permitsProgramBuffer(token: token, hostTime: 900))
        XCTAssertEqual(render(preview, at: 300), program, "do not resume a discarded audition")
        XCTAssertNotEqual(preview.play(sample), 0)
        XCTAssertTrue(render(preview, at: 400).contains { $0 > 0.25 })
    }

    func testCancelledReservationDiscardsPendingAudioAndOldProofCannotAuthorizeANewStream() throws {
        let preview = PreviewPlayer()
        let sample = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 1, count: 4096), sampleRate: 48_000))
        _ = preview.play(sample)
        let oldToken = preview.reserveForProgram(true)
        preview.reserveForProgram(false)
        XCTAssertEqual(render(preview, at: 100), [Float](repeating: 0.125, count: 512))
        let token = preview.reserveForProgram(true)
        XCTAssertFalse(preview.permitsProgramBuffer(token: token, hostTime: 500))
        _ = render(preview, at: 200)
        XCTAssertFalse(preview.permitsProgramBuffer(token: oldToken, hostTime: 500))
        XCTAssertTrue(preview.permitsProgramBuffer(token: token, hostTime: 500))
    }
}
