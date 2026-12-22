/// Numbers and display names a host can remember when it saves a factory preset.
public enum EffectFactorySlot: Int, CaseIterable, Sendable {
    case initial, variation, studioA, studioB

    public func name(for effect: StandardEffect) -> String {
        switch self {
        case .initial: "Initial"
        case .variation: effect.factoryVariation?.name ?? "Variation"
        case .studioA: effect.studioSounds?.a.name ?? "Studio A"
        case .studioB: effect.studioSounds?.b.name ?? "Studio B"
        }
    }
}

extension StandardEffect {
    /// A variation changes this control and leaves every other one at its published starting value.
    public var factoryVariation: (name: String, identifier: String, value: Float)? {
        switch self {
        case .equalizer: ("Low Cut", "highpass", 100)
        case .compressor: ("Gentle Peaks", "threshold", -10)
        case .delay: ("Short Echo", "time", 0.125)
        case .reverb: ("Small Room", "size", 0.24)
        case .chorus: ("Slow Motion", "rate", 0.21)
        case .phaser: ("Slow Sweep", "rate", 0.15)
        case .flanger: ("Fast Sweep", "rate", 1.3)
        case .limiter: ("Bus Lift", "gain", 3)
        case .saturation: ("Soft Colour", "drive", 0.19)
        case .tremolo: ("Slow Pulse", "rate", 2)
        case .bitcrusher: ("Coarse Steps", "bits", 5)
        case .tape: ("Soft Drift", "wow", 0.16)
        case .stereoWidth: ("Narrow Field", "width", 0.65)
        case .ringModulator: ("Low Ring", "frequency", 65)
        case .frequencyShifter: ("Small Shift", "shift", 9)
        case .pitchCorrection: ("Slow Correction", "speed", 0.16)
        case .harmonizer: ("Diatonic Thirds", "style", 4)
        case .granular: ("Short Grains", "size", 0.034)
        case .formantFilter: ("Open Vowel", "vowel", 2)
        case .transientDesigner: ("Soft Attack", "attack", -6)
        case .midSide: ("Narrow Sides", "width", 0.7)
        case .multibandCompressor: ("Low Bass Split", "lowCrossover", 115)
        case .dynamicEQ: ("Low Mid Focus", "lowFrequency", 430)
        case .multibandClipper: ("Driven Bands", "inputGain", 4)
        case .deEsser: ("Upper Sibilance", "frequency", 8300)
        case .squish, .deepmaster: nil
        case .duck: ("Slow Swell", "rate", 1)
        case .envelopeFollower: ("Slow Tracking", "attack", 0.055)
        case .harmonics: ("Even Colour", "evenDrive", 0.72)
        case .whirltool: ("Dark Sweep", "cutoff", 880)
        case .tubeStage: ("Valve Colour", "type", 1)
        case .multibandLimiter: ("Low Band Control", "lowCeiling", -7)
        case .granularFreeze: ("Fine Grains", "size", 0.027)
        case .busCompressor: ("Gentle Glue", "ratio", 2)
        case .tubeEQ: ("Low Shelf Lift", "lowBoost", 2)
        case .valveCompressor: ("Light Compression", "threshold", -8)
        case .consoleChannel: ("Low Cut", "lowCut", 80)
        case .liveEQ: ("Bass Lift", "band1Gain", 2)
        case .deepmasterLive: ("Live Headroom", "ceiling", -3)
        }
    }
}
