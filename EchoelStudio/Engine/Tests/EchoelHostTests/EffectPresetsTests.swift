import AudioToolbox
import EchoelCore
import EchoelKernels
import XCTest
@testable import EchoelHost

/// The factory presets of Echoel's effects as their Audio Unit offers them: Squish's programs in a
/// host's menu, what choosing one does, and that an effect without presets is as it was.
final class EffectPresetsTests: XCTestCase {
    private func unit(_ effect: StandardEffect) throws -> StandardEffectUnit {
        try StandardEffectUnit(componentDescription: StandardEffectUnit.audioComponent(effect.component))
    }

    func testTheMenuNumbersEachPresetByItsPlace() throws {
        let presets = EffectKernelPreset.factory(for: .squish)
        let menu = EffectPresets.menu(presets)
        XCTAssertEqual(menu.map(\.name), presets.map(\.name))
        XCTAssertEqual(menu.map(\.number), Array(presets.indices))
        let squish = try unit(.squish)
        XCTAssertEqual(squish.factoryPresets?.map(\.name), presets.map(\.name))
        XCTAssertEqual(squish.currentPreset?.name, "Init", "a new unit plays the defaults, the first preset")
        XCTAssertNil(try unit(.equalizer).factoryPresets, "an effect without presets lists none")
    }

    /// A number in the list is its factory preset; a user preset's (negative) and one past the
    /// list are none, so a session from a build with more presets changes nothing.
    func testOnlyANumberInTheListIsAFactoryPreset() {
        let presets = EffectKernelPreset.factory(for: .squish)
        XCTAssertEqual(EffectPresets.factory(1, in: presets), presets[1])
        XCTAssertNil(EffectPresets.factory(-1, in: presets))
        XCTAssertNil(EffectPresets.factory(presets.count, in: presets))
        XCTAssertNil(EffectPresets.factory(0, in: []))
    }

    /// Choosing a preset on the unit sets every value through its tree, and the tree reads it back;
    /// a number it does not list leaves the sound and the chosen preset as they were.
    func testChoosingAPresetSetsEveryValueThroughTheTree() throws {
        let squish = try unit(.squish)
        let tree = try XCTUnwrap(squish.parameterTree)
        let presets = EffectKernelPreset.factory(for: .squish)
        for (number, preset) in presets.enumerated().reversed() {
            XCTAssertTrue(HostedPresets.choose(number, on: squish), preset.name)
            XCTAssertEqual(squish.currentPreset?.number, number)
            for (address, value) in preset.values.enumerated() {
                let node = try XCTUnwrap(tree.parameter(withAddress: AUParameterAddress(address)))
                XCTAssertEqual(node.value, value, "\(preset.name) address \(address)")
            }
        }
        let ghost = try XCTUnwrap(presets.firstIndex { $0.name == "Ghost Steps" })
        XCTAssertTrue(HostedPresets.choose(ghost, on: squish))
        let past = AUAudioUnitPreset()
        past.number = presets.count
        past.name = "From a later build"
        squish.currentPreset = past
        XCTAssertEqual(squish.currentPreset?.number, ghost, "a number this build does not list changes nothing")
        for (address, value) in presets[ghost].values.enumerated() {
            XCTAssertEqual(tree.parameter(withAddress: AUParameterAddress(address))?.value, value)
        }
    }

    /// Vary moves the sound through the tree exactly as `EffectVariation` moves the values it read
    /// there, and leaves what it keeps, here Squish's output, alone.
    func testVaryMovesTheSoundThroughTheTreeAndKeepsTheOutput() throws {
        let squish = try unit(.squish)
        let tree = try XCTUnwrap(squish.parameterTree)
        let rows = EffectKernel.parameters(for: .squish)
        func values() -> [Float] { rows.map { tree.parameter(withAddress: AUParameterAddress($0.address))?.value ?? .nan } }
        let before = values()
        EffectPresets.vary(.squish, tree: tree, seed: 11)
        let after = values()
        XCTAssertEqual(after, EffectVariation.vary(rows, values: before, amount: EffectVariation.pageAmount, seed: 11))
        XCTAssertNotEqual(after, before, "the sound moved")
        let output = try XCTUnwrap(rows.firstIndex { $0.identifier == "output" })
        XCTAssertEqual(after[output], before[output])
    }

    /// The XY pad's path through the tree: the values read are the unit's, and a set sound is read
    /// back as set.
    func testTheTreeReadsBackTheSoundSetOnIt() throws {
        let squish = try unit(.squish)
        let tree = try XCTUnwrap(squish.parameterTree)
        let rows = EffectKernel.parameters(for: .squish)
        XCTAssertEqual(EffectPresets.values(of: .squish, in: tree), rows.map(\.defaultValue))
        let corners = EffectMorph.corners(rows, sound: rows.map(\.defaultValue), seed: 3)
        let sound = EffectMorph.blend(rows, corners: corners, x: 0.3, y: 0.8)
        EffectPresets.set(sound, in: tree)
        XCTAssertEqual(EffectPresets.values(of: .squish, in: tree), sound)
    }

    /// A song's saved sound restored into the unit is not a preset any more, and the app's row says so.
    func testARestoredStateIsNoPreset() throws {
        let squish = try unit(.squish)
        XCTAssertTrue(HostedPresets.choose(2, on: squish))
        let saved = squish.fullState
        let other = try unit(.squish)
        other.fullState = saved
        XCTAssertNil(other.currentPreset)
        XCTAssertNil(HostedPresets.current(of: other))
    }
}
