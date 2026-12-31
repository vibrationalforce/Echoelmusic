import EchoelCore
import XCTest
@testable import EchoelEngine

/// The sentence a plugin's page shows when its settings did not reach the song.
final class PluginSaveProblemTests: XCTestCase {
    func testSettingsThatWereReadClearAnEarlierSentence() {
        XCTAssertEqual(PluginSaveProblem.verdict(for: .changed(Data([1])), name: "Ripple", isLoaded: true), .clear)
        XCTAssertEqual(PluginSaveProblem.verdict(for: .unchanged, name: "Ripple", isLoaded: true), .clear)
    }

    func testAUnitThatIsNotLoadedChangesNothingOnThePage() {
        XCTAssertEqual(PluginSaveProblem.verdict(for: .unavailable, name: "Ripple", isLoaded: false), .keep)
    }

    func testEachFailureNamesThePluginItsCauseAndWhatTheSongKeeps() {
        let cases: [(PluginStateCapture, String)] = [
            (.unavailable, "gave no settings to save"),
            (.notSerializable, "settings a song cannot hold"),
            (.tooLarge(byteCount: 9 * 1_048_576), "too large to save (9.0 MB, the limit is 8.0 MB)"),
        ]
        for (capture, cause) in cases {
            guard case .problem(let text) = PluginSaveProblem.verdict(for: capture, name: "Ripple", isLoaded: true) else {
                XCTFail("\(capture) said nothing")
                continue
            }
            XCTAssertTrue(text.hasPrefix("Ripple"), text)
            XCTAssertTrue(text.contains(cause), text)
            XCTAssertTrue(text.hasSuffix("The song keeps the settings saved before."), text)
        }
    }

    func testASongThatRefusesTheSettingsSaysWhyAndWhatItKeeps() {
        let text = PluginSaveProblem.refused(name: "Ripple", reason: "the track has no plugin")
        XCTAssertEqual(text, "The song did not take Ripple's settings (the track has no plugin). It keeps the settings saved before.")
    }

    /// Taking a unit out: read and stored loses nothing. Not readable, too large or refused by the song
    /// is told apart from "nothing changed", which it was until 2026-12-31.
    func testOnlySettingsTheSongHoldsAreNoLoss() {
        func loss(_ capture: PluginStateCapture?, stored: Bool = true, isLoaded: Bool = true) -> String? {
            PluginSaveProblem.loss(after: capture, stored: stored, name: "Ripple", isLoaded: isLoaded)
        }
        XCTAssertNil(loss(.unchanged))
        XCTAssertNil(loss(.changed(Data([1]))))
        XCTAssertEqual(loss(.changed(Data([1])), stored: false), "Ripple", "the song refused them")
        for failed in [PluginStateCapture.unavailable, .notSerializable, .tooLarge(byteCount: 9)] {
            XCTAssertEqual(loss(failed), "Ripple", "\(failed)")
        }
        XCTAssertEqual(loss(nil), "Ripple", "never asked is not saved")
        XCTAssertNil(loss(.unavailable, isLoaded: false), "a unit that is not loaded plays nothing")
        XCTAssertTrue(PluginSaveProblem.question(losing: ["Ripple", "Glow", "Fold"]).contains("Ripple, Glow and Fold"))
        XCTAssertTrue(PluginSaveProblem.staysOpen(for: ["Ripple"]).contains("of Ripple could"))
    }

    func testLeavingASongAsksOnceAndNeverLocks() {
        var consent = PluginLossConsent()
        let start = ContinuousClock.now
        XCTAssertTrue(consent.mayLeave(losing: [], now: start))
        XCTAssertFalse(consent.mayLeave(losing: ["Ripple"], now: start))
        XCTAssertFalse(consent.mayLeave(losing: ["Ripple", "Glow"], now: start + .seconds(1)), "another loss is another question")
        XCTAssertTrue(consent.mayLeave(losing: ["Ripple", "Glow"], now: start + .seconds(5)))
        XCTAssertFalse(consent.mayLeave(losing: ["Ripple", "Glow"], now: start + .seconds(6)), "the next song asks again")
        XCTAssertFalse(consent.mayLeave(losing: ["Ripple", "Glow"], now: start + .seconds(600)), "an old answer is none")
        XCTAssertTrue(consent.mayLeave(losing: [], now: start + .seconds(601)))
    }

    func testSizesReadAsMegabytesWithOneDecimal() {
        XCTAssertEqual(PluginSaveProblem.megabytes(0), "0.0 MB")
        XCTAssertEqual(PluginSaveProblem.megabytes(1_048_576), "1.0 MB")
        XCTAssertEqual(PluginSaveProblem.megabytes(1_572_864), "1.5 MB")
        XCTAssertEqual(PluginSaveProblem.megabytes(PluginComponent.maximumStateBytes + 1), "8.0 MB")
    }
}
