import XCTest
@testable import EchoelCore

final class FieldLookPresetTests: XCTestCase {
    func testEveryPresetIsDistinctAndRoundTripsThroughDeviceSettings() {
        let presets = FieldLookPreset.allCases
        XCTAssertEqual(presets.count, 13)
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

    func testOnlyExactWorldSelectionsAreOfferedToTheDirector() {
        let worlds = ["weltatem", "elbe", "genesis", "infinity"]
        func offer(_ preset: FieldLookPreset, meter: String = "off", offset: Int = 0,
                   primary: String? = nil, fold: Int? = nil) -> String? {
            let choice = preset.choice
            return FieldLookPreset.directorWorld(
                storedPattern: primary ?? choice.primary.rawValue,
                storedPartner: choice.partner?.rawValue ?? "",
                mixPercent: Int((choice.mix * 100).rounded()) + offset,
                storedFold: fold ?? choice.fold, storedMeter: meter)
        }
        XCTAssertEqual(FieldLookPreset.allCases.compactMap { offer($0) }, worlds)
        for preset in FieldLookPreset.allCases where worlds.contains(preset.rawValue) {
            XCTAssertEqual(offer(preset), preset.rawValue)
            XCTAssertNil(offer(preset, offset: 1))
            for meter in FieldMeter.allCases where meter != .off {
                XCTAssertNil(offer(preset, meter: meter.rawValue))
            }
        }
        // A damaged storage value must not default to Rings, no fold or no meter.
        XCTAssertNil(offer(.infinity, primary: "unknown"))
        XCTAssertNil(offer(.elbe, fold: 3))
        XCTAssertNil(offer(.genesis, meter: "unknown"))
    }

    func testWorldsProduceDistinctPitchResponsivePictures() {
        // Sample the CPU mirror in portrait through the same modulation step used by export.
        let frame = FieldFrame(level: 0.8, breath: 0.6, isPlaying: true)
        var field = FieldMotion()
        let shown = field.step(frame, after: 1.0 / 30, still: false, patternScale: 1)
        let plate = ChladniMotion.Shown()
        func picture(_ preset: FieldLookPreset, at hz: Double) -> [UInt8] {
            var motion = FieldLookMotion()
            let look = motion.step(drawing: preset.choice, from: frame, hertz: hz, drive: 0.9,
                                   fieldPhase: 0.28, after: 1.0 / 30, still: false, patternScale: 1)
            var pixels = [UInt8]()
            for y in 0..<32 {
                for x in 0..<18 {
                    func light(_ pattern: FieldPattern) -> Double {
                        FieldLook.light(pattern, u: (Double(x) + 0.5) / 18, v: (Double(y) + 0.5) / 32,
                                        aspect: 9.0 / 16, field: shown, look: look, plate: plate, turns: look.turns)
                    }
                    let a = light(look.primary)
                    let value = a + (light(look.partner) - a) * look.mix
                    guard value.isFinite, (0.0...1.0).contains(value) else {
                        XCTFail("Out-of-range light in \(preset.title)")
                        return []
                    }
                    pixels.append(UInt8((value * 255).rounded()))
                }
            }
            return pixels
        }
        let worlds: [FieldLookPreset] = [.weltatem, .elbe, .genesis, .infinity]
        var seen = Set(FieldLookPreset.allCases.filter { !worlds.contains($0) }.map { picture($0, at: 220) })
        for world in worlds {
            let pixels = picture(world, at: 220)
            XCTAssertGreaterThan(Set(pixels).count, 8, world.title)
            XCTAssertTrue(seen.insert(pixels).inserted, world.title)
            XCTAssertNotEqual(pixels, picture(world, at: 880), world.title)
        }
    }

    func testCyclingIsReversibleAndWraps() {
        for preset in FieldLookPreset.allCases {
            let next = FieldLookPreset.adjacent(to: preset.choice)
            XCTAssertEqual(FieldLookPreset.adjacent(to: next.choice, forward: false), preset)
        }
        XCTAssertEqual(FieldLookPreset.adjacent(to: FieldLookPreset.tuning.choice), .pulse)
        XCTAssertEqual(FieldLookPreset.adjacent(to: FieldLookPreset.pulse.choice, forward: false), .tuning)
    }

    func testCustomLookAndInvisiblePartnerAreIdentifiedHonestly() {
        let custom = FieldLookChoice(primary: .water, partner: .film, mix: 0.51, fold: 8)
        XCTAssertNil(FieldLookPreset.matching(custom))
        XCTAssertEqual(FieldLookPreset.adjacent(to: custom), .pulse)
        XCTAssertEqual(FieldLookPreset.adjacent(to: custom, forward: false), .tuning)
        XCTAssertEqual(FieldLookPreset.matching(FieldLookChoice(primary: .rings, partner: .water, mix: 0)), .pulse)
        XCTAssertEqual(FieldLookPreset.matching(FieldLookChoice(primary: .rings, partner: .rings, mix: 0.5)), .pulse)
        XCTAssertNil(FieldLookPreset.matching(FieldLookChoice(primary: .rings, fold: 4)))
    }
}
