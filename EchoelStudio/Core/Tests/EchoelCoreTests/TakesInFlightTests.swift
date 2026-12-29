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
        takes.landed(voice, line: nil)
        XCTAssertTrue(takes.needTime, "the film is still on its way")
        XCTAssertEqual(takes.ids, [film])
        takes.landed(film, line: nil)
        XCTAssertFalse(takes.needTime)
        XCTAssertTrue(takes.isEmpty)
    }

    /// An audio take that ends while the camera films on needs its own time and no more.
    func testATakeStillCapturedAsksForNoTime() {
        var takes = TakesInFlight()
        takes.began(film)
        takes.began(voice)
        takes.captureEnded(voice)
        takes.landed(voice, line: nil)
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
        takes.landed(film, line: nil)
        XCTAssertFalse(takes.needTime)
        takes.captureEnded(film)
        XCTAssertFalse(takes.needTime, "it has landed")
        takes.captureEnded(voice)
        XCTAssertFalse(takes.needTime, "no such take")
        takes.began(voice)
        takes.landed(voice, line: nil)
        XCTAssertTrue(takes.isEmpty, "given up before it began")
    }

    /// Every edit the song takes clears the status strip, and a take's landing is one. The film
    /// that lands a second after the audio take beside it took away why that one is silent.
    func testWhatATakeSaidOutlastsTheLandingOfTheNext() {
        let silent = "Take 2 is in the song but not loaded, so silent."
        var takes = TakesInFlight()
        takes.began(film)
        takes.began(voice)
        takes.captureEnded(film)
        takes.captureEnded(voice)
        XCTAssertNil(takes.staying(of: "Shared without Kick."), "no take has said anything")
        takes.landed(voice, line: silent)
        XCTAssertEqual(takes.staying(of: silent), silent, "the film's landing leaves it standing")
        takes.landed(film, line: silent)
        XCTAssertNil(takes.staying(of: silent), "the next edit clears the strip, as always")
    }

    /// Two inputs land as one recording, and say one line.
    func testARecordingOfTwoTracksSaysItsLineOnce() {
        let second = MediaID(), both = "Take 1 and Take 2 are in the song but not loaded, so silent."
        var takes = TakesInFlight()
        for id in [film, voice, second] {
            takes.began(id)
            takes.captureEnded(id)
        }
        takes.landed(voice, line: both)
        takes.landed(second, line: both)
        XCTAssertEqual(takes.staying(of: both), both)
    }

    /// What has gone from the strip meanwhile, or gave way to something newer, does not come back.
    func testALineThatIsGoneStaysGone() {
        var takes = TakesInFlight()
        takes.began(film)
        takes.began(voice)
        takes.captureEnded(film)
        takes.captureEnded(voice)
        takes.landed(voice, line: "Take 2 is silent.")
        XCTAssertNil(takes.staying(of: nil))
        XCTAssertNil(takes.staying(of: "Could not rename the song."))
        XCTAssertEqual(takes.staying(of: "Take 2 is silent. Could not rename the song."), "Take 2 is silent.")
    }

    /// Only a take on its way right now holds a line: the next one, still being recorded, lands
    /// when the musician stops it, long after this line was news.
    func testATakeStillRecordedHoldsNoLine() {
        var takes = TakesInFlight()
        takes.began(film)
        takes.began(voice)
        takes.captureEnded(voice)
        takes.landed(voice, line: "Take 2 is silent.")
        XCTAssertNil(takes.staying(of: "Take 2 is silent."))
    }
}
