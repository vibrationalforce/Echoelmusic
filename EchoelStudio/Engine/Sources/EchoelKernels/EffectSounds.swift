import EchoelCore

/// Both sounds specify every address, including controls added later.
public enum EffectSounds {
    public static func presets(for effect: StandardEffect) -> [InstrumentKernelPreset] {
        let rows = EffectKernel.parameters(for: effect)
        let defaults = rows.map(\.defaultValue)
        return EffectFactorySlot.allCases.map { slot in
            var values = defaults
            if slot == .variation {
                if let change = effect.factoryVariation, let row = rows.first(where: { $0.identifier == change.identifier }) {
                    values[row.address] = change.value
                } else if let row = rows.first(where: { $0.range.lowerBound < $0.range.upperBound }) {
                    let span = row.range.upperBound - row.range.lowerBound
                    let direction: Float = row.defaultValue > row.range.lowerBound + span / 2 ? -1 : 1
                    var new = row.defaultValue + direction * span * 0.2
                    if row.unit == .boolean || row.unit == .choice { new = row.defaultValue + direction }
                    values[row.address] = min(row.range.upperBound, max(row.range.lowerBound, new))
                }
            }
            return InstrumentKernelPreset(name: slot.name(for: effect), values: values)
        }
    }
}
