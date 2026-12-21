import XCTest
@testable import EchoelCore

final class ExportLoudnessTests: XCTestCase {
    /// Off first — the mix as it plays — then the original three targets, each under the same −1 dBTP
    /// ceiling, then the peak guard and the optional club export.
    func testExistingChoicesStayInOrderWithAnOptInClubCopy() {
        XCTAssertEqual(ExportLoudness.allCases, [.off, .minus14, .minus16, .minus23, .peak, .club])
        XCTAssertEqual(ExportLoudness.allCases.map(\.target), [nil, -14, -16, -23, nil, -8])
        XCTAssertEqual(ExportLoudness.allCases.map(\.title),
                       ["Off", "−14 LUFS", "−16 LUFS", "−23 LUFS", "Peak −1 dBTP", "Club −8 LUFS"])
        XCTAssertEqual(ExportLoudness.allCases.map(\.changesMix), [false, true, true, true, true, true])
        XCTAssertEqual(ExportLoudness.truePeakCeiling, -1)
    }

    /// The device keeps the choice by these names between launches.
    func testTheKeptNamesStayAsTheyAre() {
        XCTAssertEqual(ExportLoudness.allCases.map(\.rawValue), ["off", "-14", "-16", "-23", "peak", "-8"])
        XCTAssertEqual(ExportLoudness(rawValue: "-16"), .minus16)
        XCTAssertNil(ExportLoudness(rawValue: "-18"), "a name this build does not know is not guessed")
    }

    /// Within half an LU a file is on its target; silence never is, and Off has nothing to reach.
    func testAFileIsOnItsTargetWithinHalfAnLU() {
        XCTAssertTrue(ExportLoudness.club.isReached(by: -8.4))
        XCTAssertFalse(ExportLoudness.club.isReached(by: -9.0))
        XCTAssertTrue(ExportLoudness.minus14.isReached(by: -14.4))
        XCTAssertTrue(ExportLoudness.minus14.isReached(by: -13.5))
        XCTAssertFalse(ExportLoudness.minus14.isReached(by: -14.6))
        XCTAssertFalse(ExportLoudness.minus23.isReached(by: -.infinity))
        XCTAssertFalse(ExportLoudness.minus16.isReached(by: .nan))
        XCTAssertTrue(ExportLoudness.off.isReached(by: -.infinity))
        XCTAssertTrue(ExportLoudness.peak.isReached(by: -30))
    }

    /// The default export keeps a mix under −1 dBTP by a plain gain, down only (audit 2026-11-04:
    /// the Four Tracks starter exported at +0.15 dBTP under Off, the default before).
    func testTheDefaultExportLowersOnlyAPeakAboveTheCeiling() {
        XCTAssertEqual(ExportLoudness.exportDefault, .peak)
        XCTAssertEqual(try XCTUnwrap(ExportLoudness.peak.peakGain(forTruePeak: 0.15)), -1.15, accuracy: 1e-12)
        XCTAssertEqual(ExportLoudness.peak.peakGain(forTruePeak: -1), 0)
        XCTAssertEqual(ExportLoudness.peak.peakGain(forTruePeak: -6), 0, "never raised")
        XCTAssertEqual(ExportLoudness.peak.peakGain(forTruePeak: -.infinity), 0, "silence")
        XCTAssertNil(ExportLoudness.minus14.peakGain(forTruePeak: 0.15))
    }

    /// A set of stems takes one gain, the loudest stem's: one stem past the ceiling lowers every
    /// stem by as much, and a set at or under it, or silent, keeps its level.
    func testTheStemsOfASetShareTheLoudestStemsGain() {
        XCTAssertEqual(ExportLoudness.stemGain(truePeaks: [-12, 2.5, -1.5]), -3.5, accuracy: 1e-12)
        XCTAssertEqual(ExportLoudness.stemGain(truePeaks: [-12, -1, -30]), 0, "at the ceiling, never raised")
        XCTAssertEqual(ExportLoudness.stemGain(truePeaks: [-.infinity, -.infinity]), 0, "silence")
        XCTAssertEqual(ExportLoudness.stemGain(truePeaks: []), 0)
        XCTAssertEqual(ExportLoudness.stemGain(truePeaks: [.nan, 0.5]), -1.5, accuracy: 1e-12,
                       "a peak that is not a number decides nothing")
    }
}
