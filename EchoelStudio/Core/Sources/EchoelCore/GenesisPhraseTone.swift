extension Genesis {
    /// Compare the same editable phrase with two tones. Pure is the original Sound DNA, including
    /// any existing morph. Lift makes a bounded filter edit; it is not another composition.
    public enum PhraseTone: String, Codable, Sendable {
        case pure, lift

        func parameters(_ values: [String: Double], part: Part, layer: Int,
                        composition: GenesisDNA, sound: GenesisSoundDNA?) -> [String: Double] {
            guard self == .lift, part != .bass, composition.parts[part]?.locked == false,
                  sound?.state(for: part, layer: layer)?.locked == false else { return values }
            let cutoff = SynthParameter.cutoff
            guard let base = values[cutoff.key.rawValue], cutoff.range.contains(base) else { return values }
            // A predictable, gentle change of color. No gain, resonance, envelopes, routing or
            // control-rate activity is added. Both Listen and Add use this same effective patch.
            var result = values
            result[cutoff.key.rawValue] = min(base * 1.35, cutoff.range.upperBound)
            return result
        }
    }
}
