import EchoelCore

/// Stable factory numbers. Both sounds specify every address, including controls added later.
public enum EffectSounds {
    public static func presets(for effect: StandardEffect) -> [InstrumentKernelPreset] {
        let rows = EffectKernel.parameters(for: effect)
        let defaults = rows.map(\.defaultValue)
        let (name, identifier, value): (String, String, Float) = switch effect.rawValue {
        case "equalizer": ("Low Cut", "highpass", 100)
        case "compressor": ("Gentle Peaks", "threshold", -10)
        case "delay": ("Short Echo", "time", 0.125)
        case "reverb": ("Small Room", "size", 0.24)
        case "chorus": ("Slow Motion", "rate", 0.21)
        case "phaser": ("Slow Sweep", "rate", 0.15)
        case "flanger": ("Fast Sweep", "rate", 1.3)
        case "limiter": ("Bus Lift", "gain", 3)
        case "saturation": ("Soft Colour", "drive", 0.19)
        case "tremolo": ("Slow Pulse", "rate", 2)
        case "bitcrusher": ("Coarse Steps", "bits", 5)
        case "tape": ("Soft Drift", "wow", 0.16)
        case "stereoWidth": ("Narrow Field", "width", 0.65)
        case "ringModulator": ("Low Ring", "frequency", 65)
        case "frequencyShifter": ("Small Shift", "shift", 9)
        case "pitchCorrection": ("Slow Correction", "speed", 0.16)
        case "harmonizer": ("Diatonic Thirds", "style", 4)
        case "granular": ("Short Grains", "size", 0.034)
        case "formantFilter": ("Open Vowel", "vowel", 2)
        case "transientDesigner": ("Soft Attack", "attack", -6)
        case "midSide": ("Narrow Sides", "width", 0.7)
        case "multibandCompressor": ("Low Bass Split", "lowCrossover", 115)
        case "dynamicEQ": ("Low Mid Focus", "lowFrequency", 430)
        case "multibandClipper": ("Driven Bands", "inputGain", 4)
        case "deEsser": ("Upper Sibilance", "frequency", 8300)
        case "squish": ("Firm Bus", "threshold", -24)
        case "deepmaster": ("Gentle Lift", "input", 2)
        case "duck": ("Slow Swell", "rate", 1)
        case "envelopeFollower": ("Slow Tracking", "attack", 0.055)
        case "harmonics": ("Even Colour", "evenDrive", 0.72)
        case "whirltool": ("Dark Sweep", "cutoff", 880)
        case "tubeStage": ("Valve Colour", "type", 1)
        case "multibandLimiter": ("Low Band Control", "lowCeiling", -7)
        case "granularFreeze": ("Fine Grains", "size", 0.027)
        default:
            if let row = rows.first(where: { $0.range.lowerBound != $0.range.upperBound }) {
                ("Alternate " + row.title, row.identifier,
                 row.defaultValue == row.range.lowerBound ? row.range.upperBound : row.range.lowerBound)
            } else {
                ("Initial", "", 0)
            }
        }
        var values = defaults
        if let row = rows.first(where: { $0.identifier == identifier }) { values[row.address] = value }
        return [InstrumentKernelPreset(name: "Initial", values: defaults),
                InstrumentKernelPreset(name: name, values: values)]
    }
}
