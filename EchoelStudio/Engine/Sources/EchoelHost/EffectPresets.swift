import AudioToolbox
import EchoelCore
import EchoelKernels

/// An effect kernel's factory presets as its Audio Unit offers them to a host and to the app's
/// preset row (`AUAudioUnit.factoryPresets`, `currentPreset`): the effects' counterpart of
/// `InstrumentPresets`, kept here so the choice can be tested on the host's side.
public enum EffectPresets {
    /// What a host lists: one preset per factory preset, numbered by its place (0, 1, …). A host
    /// stores the number in its session, so the order only ever grows at the end.
    public static func menu(_ presets: [EffectKernelPreset]) -> [AUAudioUnitPreset] {
        presets.enumerated().map { index, preset in
            let item = AUAudioUnitPreset()
            item.number = index
            item.name = preset.name
            return item
        }
    }

    /// The factory preset a host chose by its number; nil for a user preset (a negative number)
    /// and for a number past the list (a session from a build that had more).
    public static func factory(_ number: Int, in presets: [EffectKernelPreset]) -> EffectKernelPreset? {
        guard number >= 0, number < presets.count else { return nil }
        return presets[number]
    }

    /// Sets every value of `preset` through the tree, so the kernel (the tree's implementor), the
    /// host's controls and its automation all see it. Off the render thread: a host chooses a
    /// preset from its own interface.
    public static func apply(_ preset: EffectKernelPreset, to tree: AUParameterTree) {
        for (address, value) in preset.values.enumerated() {
            tree.parameter(withAddress: AUParameterAddress(address))?.value = AUValue(value)
        }
    }

    /// Moves the effect's sound a random step from `seed` (`EffectVariation`, the page's amount)
    /// through the tree, as `apply` sets a preset: the tree's values are the sound it starts from,
    /// and only a value that moved is set. Off the render thread, like `apply`.
    public static func vary(_ effect: StandardEffect, tree: AUParameterTree, seed: UInt64) {
        let rows = EffectKernel.parameters(for: effect)
        set(EffectVariation.vary(rows, values: values(of: effect, in: tree), amount: EffectVariation.pageAmount, seed: seed),
            in: tree)
    }

    /// The values the tree holds for the effect's parameters, by address; one the tree lacks as
    /// its default.
    public static func values(of effect: StandardEffect, in tree: AUParameterTree) -> [Float] {
        EffectKernel.parameters(for: effect).map {
            tree.parameter(withAddress: AUParameterAddress($0.address))?.value ?? $0.defaultValue
        }
    }

    /// Sets each of `values` (by address) that differs from what the tree holds, so a value that
    /// stays is not set again. Off the render thread, like `apply`.
    public static func set(_ values: [Float], in tree: AUParameterTree) {
        for (address, value) in values.enumerated() {
            guard let parameter = tree.parameter(withAddress: AUParameterAddress(address)), parameter.value != value else { continue }
            parameter.value = value
        }
    }
}
