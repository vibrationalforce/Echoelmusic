import AudioToolbox
import EchoelCore
import EchoelKernels
import XCTest
@testable import EchoelHost

/// The factory presets of Echoel's effects as their Audio Unit offers them: Squish's programs in a
/// host's menu, what choosing one does, and recall of the complete sound.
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
        XCTAssertEqual(try unit(.equalizer).factoryPresets?.map(\.name),
                       ["Initial", "Low Cut", "Lead Clarity", "Warm Drum Bus"])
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
    /// there, from the sound the unit plays now rather than its defaults, and leaves what it keeps,
    /// here Squish's output, where it was set.
    func testVaryMovesTheSoundThroughTheTreeAndKeepsTheOutput() throws {
        let squish = try unit(.squish)
        let tree = try XCTUnwrap(squish.parameterTree)
        let rows = EffectKernel.parameters(for: .squish)
        // Away from the defaults: a third of the way along each range, a choice or a switch on a
        // whole value.
        let start = rows.map { row -> Float in
            let third = row.range.lowerBound + (row.range.upperBound - row.range.lowerBound) / 3
            return row.unit == .choice || row.unit == .boolean ? third.rounded() : third
        }
        XCTAssertGreaterThan(EffectPresets.set(start, on: squish), 0)
        let before = EffectPresets.values(of: .squish, in: tree)
        XCTAssertEqual(before, start)
        XCTAssertTrue(EffectPresets.vary(.squish, on: squish, seed: 11))
        let after = EffectPresets.values(of: .squish, in: tree)
        XCTAssertEqual(after, EffectVariation.vary(rows, values: before, amount: EffectVariation.pageAmount, seed: 11))
        XCTAssertNotEqual(after, before, "the sound moved")
        let output = try XCTUnwrap(rows.firstIndex { $0.identifier == "output" })
        XCTAssertNotEqual(after[output], rows[output].defaultValue)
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
        let sound = EffectMorph.blend(rows, corners: corners, playing: rows.map(\.defaultValue), x: 0.3, y: 0.8)
        XCTAssertNotEqual(sound, rows.map(\.defaultValue))
        EffectPresets.set(sound, on: squish)
        XCTAssertEqual(EffectPresets.values(of: .squish, in: tree), sound)
    }

    /// Only a value that differs is set, and as the host's own: the observer the host names as
    /// originator hears none of them (so they are not recorded as automation or learned), another
    /// observer hears each one once.
    func testOnlyAChangedValueIsSetAndNotReportedToItsOriginator() throws {
        let squish = try unit(.squish)
        let tree = try XCTUnwrap(squish.parameterTree)
        let rows = EffectKernel.parameters(for: .squish)
        var sound = rows.map(\.defaultValue)
        let changed = try [XCTUnwrap(rows.firstIndex { $0.identifier == "threshold" }),
                           XCTUnwrap(rows.firstIndex { $0.identifier == "ratio" })]
        for index in changed { sound[index] = rows[index].range.upperBound }
        let own = Heard(), other = Heard()
        let heard = expectation(description: "the other observer hears each changed value")
        heard.expectedFulfillmentCount = changed.count
        let ownToken = tree.token(byAddingParameterObserver: { @Sendable address, _ in own.add(address) })
        let otherToken = tree.token(byAddingParameterObserver: { @Sendable address, _ in
            other.add(address)
            heard.fulfill()
        })
        defer {
            tree.removeParameterObserver(ownToken)
            tree.removeParameterObserver(otherToken)
        }
        XCTAssertEqual(EffectPresets.set(sound, on: squish, originator: ownToken), changed.count)
        wait(for: [heard], timeout: 5)
        XCTAssertEqual(Set(other.addresses), Set(changed.map { AUParameterAddress(rows[$0].address) }))
        XCTAssertEqual(other.addresses.count, changed.count, "each once")
        XCTAssertTrue(own.addresses.isEmpty, "the originator hears none of its own")
        XCTAssertEqual(EffectPresets.set(sound, on: squish, originator: ownToken), 0, "the same sound sets nothing")
    }

    /// A sound moved by Vary or the pad is no preset any more, so the preset row stops naming one;
    /// a sound that does not move keeps it.
    func testAMovedSoundIsNoPreset() throws {
        let squish = try unit(.squish)
        let tree = try XCTUnwrap(squish.parameterTree)
        XCTAssertTrue(HostedPresets.choose(2, on: squish))
        XCTAssertEqual(EffectPresets.set(EffectPresets.values(of: .squish, in: tree), on: squish), 0)
        XCTAssertEqual(squish.currentPreset?.number, 2, "setting the same sound keeps the preset")
        XCTAssertTrue(EffectPresets.vary(.squish, on: squish, seed: 4))
        XCTAssertNil(squish.currentPreset)
        XCTAssertNil(HostedPresets.current(of: squish))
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

/// The addresses an observer heard, from whatever thread the tree tells it on.
private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var heard: [AUParameterAddress] = []

    func add(_ address: AUParameterAddress) {
        lock.lock()
        heard.append(address)
        lock.unlock()
    }

    var addresses: [AUParameterAddress] {
        lock.lock()
        defer { lock.unlock() }
        return heard
    }
}
