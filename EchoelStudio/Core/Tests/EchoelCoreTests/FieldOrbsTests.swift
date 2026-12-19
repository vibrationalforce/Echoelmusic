import XCTest
@testable import EchoelCore

final class FieldOrbsTests: XCTestCase {
    private func partial(_ hz: Double, _ amplitude: Double) -> FieldColourClouds.Input {
        .init(frequencies: SIMD8(repeating: hz), amplitudes: SIMD8(repeating: amplitude), count: 1)
    }

    func testOnlyReportedBassOpensTheDroplets() {
        for hz in [20.0, 55, 150] {
            XCTAssertEqual(FieldOrbs.lowBand(partial(hz, 1)), 1)
        }
        for hz in [19.9, 150.1, 440, .infinity, .nan] {
            XCTAssertEqual(FieldOrbs.lowBand(partial(hz, 1)), 0)
        }
        for amplitude in [0.0, -1, 0.0001, .nan, .infinity] {
            XCTAssertEqual(FieldOrbs.lowBand(partial(55, amplitude)), 0)
        }
        XCTAssertEqual(FieldOrbs.lowBand(.silence), 0)
        XCTAssertEqual(FieldOrbs.lowBand(partial(55, 0.1)), 40.0 / 54, accuracy: 1e-10)
    }

    func testMotionIsBoundedAcrossStallsAndHoldsWhenStill() {
        var orbs = FieldOrbs()
        orbs.step(partial(55, 1), wind: -50, breath: 4, after: 12, still: false)
        let fraction = 1 - exp(-0.1 / 0.36)
        XCTAssertEqual(orbs.bass, 0.08 * fraction, accuracy: 1e-12)
        XCTAssertEqual(orbs.wind, -0.085 * fraction, accuracy: 1e-12)
        XCTAssertEqual(orbs.breath, 0.5 + 0.05 * fraction, accuracy: 1e-12)
        let frozen = orbs
        orbs.step(.silence, wind: 1, breath: 0, after: 1, still: true)
        orbs.step(.silence, wind: 1, breath: 0, after: .nan, still: false)
        XCTAssertEqual(orbs, frozen)
        for _ in 0..<50 { orbs.step(.silence, wind: .nan, breath: .infinity, after: 0.1, still: false) }
        XCTAssertEqual(orbs.bass, 0, accuracy: 1e-6)
        XCTAssertEqual(orbs.wind, 0, accuracy: 1e-6)
        XCTAssertEqual(orbs.breath, 0.5, accuracy: 1e-6)
    }

    func testGlassRemainsVisibleAcrossTheSeamInPortraitAndLandscape() {
        var orbs = FieldOrbs()
        for _ in 0..<20 { orbs.step(partial(55, 1), wind: -1, breath: 1, after: 0.1, still: false) }
        let field = FieldMotion.Shown()
        for aspect in [9.0 / 16, 1, 16.0 / 9] {
            var peak = 0.0
            for i in 0..<48 {
                for j in 0..<48 {
                    let u = Double(i) / 48, v = Double(j) / 48
                    let a = orbs.light(u: u, v: v, aspect: aspect, field: field, turns: 0)
                    let b = orbs.light(u: u, v: v, aspect: aspect, field: field, turns: FieldLookMotion.driftPeriod - 1e-9)
                    XCTAssertTrue((0...1).contains(a))
                    XCTAssertEqual(a, b, accuracy: 1e-6)
                    peak = max(a, peak)
                }
            }
            XCTAssertGreaterThan(peak, 0.2)
        }
    }

    func testAnAudiblePartnerKeepsItsOwnControlsAndHiddenControlsRest() {
        var motion = FieldLookMotion()
        let choice = FieldLookChoice(primary: .water, partner: .orbs, mix: 0.5)
        XCTAssertEqual(choice.listening, [.water, .orbs])
        var shown = FieldLookMotion.Shown()
        for _ in 0..<30 {
            shown = motion.step(primary: choice.primary, partner: choice.partner, mix: choice.mix, hertz: 55,
                                drive: 1, tonicHz: 220, fieldPhase: 0.2, after: 0.1, still: false,
                                patternScale: 1, cloudInput: partial(55, 1), orbWind: 1, orbBreath: 0)
        }
        XCTAssertEqual(shown.onScreen.orbs.bass, 1, accuracy: 0.003)
        XCTAssertEqual(shown.onScreen.orbs.wind, 1, accuracy: 0.003)
        XCTAssertEqual(shown.onScreen.orbs.breath, 0, accuracy: 0.003)
        shown.mix = 0
        XCTAssertEqual(shown.onScreen.orbs, FieldOrbs())
    }
}
