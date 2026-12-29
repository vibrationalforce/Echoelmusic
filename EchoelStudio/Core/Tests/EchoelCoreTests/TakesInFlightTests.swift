import XCTest
@testable import EchoelCore

/// What the app owes a take between the end of its capture and its place on the song.
final class TakesInFlightTests: XCTestCase {
    private let film = MediaID(), voice = MediaID()

    /// The camera's Stop ends the film and the audio take recorded along with it. Away from the
    /// screen nothing else keeps the app awake then, so it needs time until both have landed.
    func testTimeIsNeededFromTheEndOfTheCaptureUntilTheLastTakeHasLanded() {
        var takes = TakesInFlight()
        takes.began(film)
        takes.began(voice)
        XCTAssertFalse(takes.needTime, "still captured")
        takes.captureEnded(film)
        XCTAssertTrue(takes.needTime)
        takes.captureEnded(voice)
        takes.landed(voice)
        XCTAssertTrue(takes.needTime, "the film is still on its way")
        XCTAssertEqual(takes.ids, [film])
        takes.landed(film)
        XCTAssertFalse(takes.needTime)
        XCTAssertTrue(takes.isEmpty)
    }

    /// An audio take that ends while the camera films on needs its own time and no more.
    func testATakeStillCapturedAsksForNoTime() {
        var takes = TakesInFlight()
        takes.began(film)
        takes.began(voice)
        takes.captureEnded(voice)
        takes.landed(voice)
        XCTAssertFalse(takes.needTime)
        XCTAssertFalse(takes.isEmpty, "the package stays busy with the film")
    }

    /// The end of a capture is said where the engine or the camera lets go, and again where the
    /// file is read; late or twice, it leaves nothing open that never closes.
    func testAnEndSaidTwiceOrTooLateLeavesNothingOpen() {
        var takes = TakesInFlight()
        takes.began(film)
        takes.captureEnded(film)
        takes.captureEnded(film)
        takes.landed(film)
        XCTAssertFalse(takes.needTime)
        takes.captureEnded(film)
        XCTAssertFalse(takes.needTime, "it has landed")
        takes.captureEnded(voice)
        XCTAssertFalse(takes.needTime, "no such take")
        takes.began(voice)
        takes.landed(voice)
        XCTAssertTrue(takes.isEmpty, "given up before it began")
    }
}
