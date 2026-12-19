import XCTest
@testable import EchoelCore

final class FieldLookPresetTests: XCTestCase {
    func testEveryPresetIsDistinctAndRoundTripsThroughDeviceSettings() {
        let presets = FieldLookPreset.allCases
        XCTAssertEqual(presets.count, 10)
        XCTAssertEqual(Set(presets.map(\.choice)).count, presets.count)
        XCTAssertEqual(Set(presets.map(\.title)).count, presets.count)
        for preset in presets {
            let choice = preset.choice
            let restored = FieldLookChoice(storedPattern: choice.primary.rawValue,
                                           storedPartner: choice.partner?.rawValue,
                                           mixPercent: Int((choice.mix * 100).rounded()),
                                           storedFold: choice.fold)
            XCTAssertEqual(restored, choice)
            XCTAssertEqual(FieldLookPreset.matching(restored), preset)
            XCTAssertFalse(preset.detail.isEmpty)
        }
    }

    func testCyclingIsReversibleAndWraps() {
        for preset in FieldLookPreset.allCases {
            let next = FieldLookPreset.adjacent(to: preset.choice)
            XCTAssertEqual(FieldLookPreset.adjacent(to: next.choice, forward: false), preset)
        }
        XCTAssertEqual(FieldLookPreset.adjacent(to: FieldLookPreset.tuning.choice), .orbs)
        XCTAssertEqual(FieldLookPreset.adjacent(to: FieldLookPreset.orbs.choice), .pulse)
        XCTAssertEqual(FieldLookPreset.adjacent(to: FieldLookPreset.pulse.choice, forward: false), .orbs)
    }

    func testCustomLookAndInvisiblePartnerAreIdentifiedHonestly() {
        let custom = FieldLookChoice(primary: .water, partner: .film, mix: 0.51, fold: 8)
        XCTAssertNil(FieldLookPreset.matching(custom))
        XCTAssertEqual(FieldLookPreset.adjacent(to: custom), .pulse)
        XCTAssertEqual(FieldLookPreset.adjacent(to: custom, forward: false), .orbs)
        XCTAssertEqual(FieldLookPreset.matching(FieldLookChoice(primary: .rings, partner: .water, mix: 0)), .pulse)
        XCTAssertEqual(FieldLookPreset.matching(FieldLookChoice(primary: .rings, partner: .rings, mix: 0.5)), .pulse)
        XCTAssertNil(FieldLookPreset.matching(FieldLookChoice(primary: .rings, fold: 4)))
    }
}
