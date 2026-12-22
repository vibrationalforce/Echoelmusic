/// A complete factory sound starts at the effect's defaults, then applies these values
/// in native units. Identifiers keep the recipes independent of a kernel's address order.
public struct EffectFactorySound: Sendable {
    public let name: String
    public let settings: [String: Float]

    init(_ name: String, _ settings: [String: Float]) {
        self.name = name
        self.settings = settings
    }
}

extension StandardEffect {
    /// Slots 2 and 3. The first two slots stay as originally released, including their
    /// values. Squish and Deepmaster take their entire program lists from the DSP.
    /// Delay times are in seconds. A tempo in a name is a reference for a fixed time.
    public var studioSounds: (a: EffectFactorySound, b: EffectFactorySound)? {
        switch self {
        case .equalizer:
            (EffectFactorySound("Lead Clarity", [
                "highpass": 82, "lowMidFrequency": 320, "lowMidGain": -2.2, "lowMidQ": 1.1,
                "highMidFrequency": 2700, "highMidGain": 1.3, "highMidQ": 0.86, "highFrequency": 10800,
                "highGain": 1.6]),
             EffectFactorySound("Warm Drum Bus", [
                "highpass": 29, "lowFrequency": 87, "lowGain": 1.2, "lowMidFrequency": 410, "lowMidGain": -1.6,
                "lowMidQ": 1.2, "highFrequency": 9250, "highGain": -1.1]))
        case .compressor:
            (EffectFactorySound("Intimate Lead", [
                "threshold": -22, "ratio": 2.4, "attack": 0.012, "release": 0.105, "knee": 9, "makeup": 1.5,
                "mix": 0.9]),
             EffectFactorySound("Parallel Breaks", [
                "threshold": -26, "ratio": 7, "attack": 0.024, "release": 0.075, "knee": 3, "makeup": 2,
                "mix": 0.34]))
        case .delay:
            (EffectFactorySound("Single Slap", ["time": 0.092, "feedback": 0.065, "mix": 0.145, "damping": 3300]),
             EffectFactorySound("Dub 3/16 at 150", [
                "time": 0.3, "feedback": 0.49, "mix": 0.22, "damping": 2350, "pingPong": 1]))
        case .reverb:
            (EffectFactorySound("Vocal Plate", [
                "size": 0.52, "decay": 1.65, "damping": 3500, "predelay": 0.042, "mix": 0.15, "mode": 1]),
             EffectFactorySound("Drum Booth", [
                "size": 0.33, "decay": 0.94, "damping": 5500, "predelay": 0.008, "mix": 0.125, "mode": 2]))
        case .chorus:
            (EffectFactorySound("Lead Double", ["rate": 0.32, "depth": 0.26, "mix": 0.21]),
             EffectFactorySound("Glass Choir", ["rate": 0.47, "depth": 0.64, "mix": 0.37]))
        case .phaser:
            (EffectFactorySound("Slow Rhodes", ["rate": 0.12, "depth": 0.45, "feedback": 0.13, "mix": 0.31]),
             EffectFactorySound("Acid Carousel", ["rate": 0.625, "depth": 0.87, "feedback": 0.48, "mix": 0.39]))
        case .flanger:
            (EffectFactorySound("Wide Tape Flange", ["rate": 0.085, "depth": 0.89, "feedback": 0.28, "mix": 0.35]),
             EffectFactorySound("Hollow Breaks", ["rate": 0.74, "depth": 0.46, "feedback": -0.44, "mix": 0.26]))
        case .limiter:
            (EffectFactorySound("Vocal Peak Catch", ["ceiling": -3, "release": 0.095]),
             EffectFactorySound("Drum Bus Guard", ["gain": 1.5, "ceiling": -1.5, "release": 0.05]))
        case .saturation:
            (EffectFactorySound("Soft Vocal Edge", ["drive": 0.24, "tone": 0.92, "mix": 0.34]),
             EffectFactorySound("Parallel Bass Grit", ["drive": 0.79, "tone": 0.36, "mix": 0.32]))
        case .tremolo:
            (EffectFactorySound("Slow Auto Pan", ["rate": 0.3125, "depth": 0.57, "pan": 1]),
             EffectFactorySound("Pulse 16ths at 150", ["rate": 10, "depth": 0.74, "pan": 0]))
        case .bitcrusher:
            (EffectFactorySound("Sampler Dust", ["bits": 11, "downsample": 3, "mix": 0.42]),
             EffectFactorySound("Broken Hats", ["bits": 6, "downsample": 8, "mix": 0.17]))
        case .tape:
            (EffectFactorySound("Steady Reel", ["wow": 0.025, "saturation": 0.07, "tone": 0.98]),
             EffectFactorySound("Worn Backing Vox", ["wow": 0.49, "saturation": 0.14, "tone": 0.34]))
        case .stereoWidth:
            (EffectFactorySound("Mono Check", ["width": 0]),
             EffectFactorySound("Open Doubles", ["width": 1.16]))
        case .ringModulator:
            (EffectFactorySound("Uneven Pulse", ["frequency": 3.8, "mix": 0.22]),
             EffectFactorySound("Bronze Snare", ["frequency": 233, "mix": 0.16]))
        case .frequencyShifter:
            (EffectFactorySound("Slow Beat", ["shift": 1.25, "mix": 0.26]),
             EffectFactorySound("Falling Metal", ["shift": -68, "mix": 0.19]))
        case .pitchCorrection:
            (EffectFactorySound("Chromatic Touch", ["scale": 0, "speed": 0.095, "amount": 0.58]),
             EffectFactorySound("Chromatic Snap", ["scale": 0, "speed": 0.004, "amount": 1]))
        case .harmonizer:
            (EffectFactorySound("Octave Shadow", ["voice1": 1, "level": 0.17]),
             EffectFactorySound("Wide Octave Pair", [
                "voice1": 0, "voice2": 1, "voice3": 15, "level": 0.14, "spread": 0.82]))
        case .granular:
            (EffectFactorySound("Vocal Halo", [
                "size": 0.12, "density": 0.75, "pitch": 12, "position": 0.19, "spray": 0.073, "spread": 0.84,
                "mix": 0.18]),
             EffectFactorySound("Dub Fragments", [
                "size": 0.067, "density": 0.39, "pitch": -12, "position": 0.3, "spray": 0.016, "spread": 0.61,
                "mix": 0.24]))
        case .formantFilter:
            (EffectFactorySound("Velvet Ooh", ["vowel": 3.7, "resonance": 0.32, "mix": 0.31]),
             EffectFactorySound("Talking Lead", ["vowel": 1.18, "resonance": 0.62, "mix": 0.24]))
        case .transientDesigner:
            (EffectFactorySound("Tight Snare", ["attack": 3, "sustain": -5, "output": -2.5]),
             EffectFactorySound("Soft Plucks", ["attack": -4.5, "sustain": 2, "output": -1]))
        case .midSide:
            (EffectFactorySound("Club Low End", ["width": 0.93, "tilt": -0.75, "monoBelow": 115]),
             EffectFactorySound("Air Around Lead", ["width": 1.1, "sideGain": -0.65, "tilt": 2.2, "monoBelow": 190]))
        case .multibandCompressor:
            (EffectFactorySound("Steady Sub", [
                "lowCrossover": 125, "highCrossover": 3100, "lowThreshold": -23, "lowRatio": 3.5,
                "midThreshold": -14, "midRatio": 1.35, "highThreshold": -17, "highRatio": 1.2, "attack": 0.021,
                "release": 0.16]),
             EffectFactorySound("Vocal Stack", [
                "lowCrossover": 285, "highCrossover": 5200, "lowThreshold": -24, "lowRatio": 2.2,
                "midThreshold": -20, "midRatio": 1.7, "highThreshold": -28, "highRatio": 2.8, "attack": 0.004,
                "release": 0.092, "makeup": 0.8]))
        case .dynamicEQ:
            (EffectFactorySound("Close Mic Repair", [
                "lowFrequency": 185, "lowQ": 1.25, "lowThreshold": -28, "lowRange": -4, "highFrequency": 3550,
                "highQ": 1.8, "highThreshold": -32, "highRange": -3, "attack": 0.003, "release": 0.105]),
             EffectFactorySound("Kick Resonance", [
                "lowFrequency": 62, "lowQ": 1.5, "lowThreshold": -18, "lowRange": -3, "highFrequency": 390,
                "highQ": 1.3, "highThreshold": -26, "highRange": -4.5, "attack": 0.016, "release": 0.135]))
        case .multibandClipper:
            (EffectFactorySound("Rounded Kick", [
                "inputGain": -1, "lowCrossover": 130, "highCrossover": 3500, "lowDrive": 2.5, "midDrive": 0.8,
                "softness": 0.62, "ceiling": -1.5]),
             EffectFactorySound("Snare Grain", [
                "inputGain": -1.5, "lowCrossover": 210, "highCrossover": 4400, "midDrive": 3.5, "highDrive": 0.5,
                "softness": 0.45, "ceiling": -1.8]))
        case .deEsser:
            (EffectFactorySound("Soft Sh Sounds", ["frequency": 4800, "threshold": -28, "range": 3.5]),
             EffectFactorySound("Bright S Control", ["frequency": 7650, "threshold": -35, "range": 6.5]))
        case .duck:
            (EffectFactorySound("Kick Pocket", ["depth": 0.48, "attack": 0.001, "release": 0.38, "curve": 0.24]),
             EffectFactorySound("Eighth Note Swell", [
                "rate": 3, "depth": 0.67, "attack": 0.008, "release": 0.83, "curve": 0.68]))
        case .envelopeFollower:
            (EffectFactorySound("Kick Trigger", ["attack": 0.0007, "release": 0.064, "floor": -29, "gain": 3]),
             EffectFactorySound("Vocal Phrase", ["attack": 0.032, "release": 0.36, "floor": -57, "gain": 5]))
        case .harmonics:
            (EffectFactorySound("Vocal Body", [
                "evenDrive": 0.68, "evenFrequency": 125, "evenLevel": 0.32, "oddDrive": 0.25,
                "oddFrequency": 1600, "oddLevel": 0.055, "output": -0.65]),
             EffectFactorySound("Bass Translation", [
                "evenDrive": 0.55, "evenFrequency": 35, "evenLevel": 0.24, "oddDrive": 0.76, "oddFrequency": 48,
                "oddLevel": 0.34, "output": -1.35]))
        case .whirltool:
            (EffectFactorySound("Acid Steps", [
                "cutoff": 970, "resonance": 1.32, "curve": 4, "cycle": 5, "curveDepth": 1.82,
                "envelopeDepth": 0.65, "attack": 0.004, "release": 0.085, "harmony": 0, "drive": 2, "echo": 0.12,
                "feedback": 0.24, "mix": 0.57]),
             EffectFactorySound("Tape Vault", [
                "cutoff": 5300, "resonance": 0.68, "curve": 1, "cycle": 6, "curveDepth": 0.38, "envelopeDepth": 0,
                "voiceA": -0.08, "voiceB": 0.08, "harmony": 0.18, "drive": 0, "echo": 0.26, "feedback": 0.36,
                "mix": 0.42, "medium": 1, "texture": 0.48, "stoneRoom": 0.24, "wow": 0.58, "flutter": 0.31,
                "noise": 0]))
        case .tubeStage:
            (EffectFactorySound("Velvet Lead", [
                "input": 4.5, "bias": -0.19, "tone": 14800, "mix": 0.62, "output": -0.6]),
             EffectFactorySound("Drum Parallel", [
                "type": 1, "input": 12, "bias": 0.14, "tone": 7800, "mix": 0.28, "output": -1.1]))
        case .multibandLimiter:
            (EffectFactorySound("Sub Peak Catch", [
                "lowCeiling": -8, "midCeiling": -2, "highCeiling": -2, "ceiling": -1.5, "release": 0.13]),
             EffectFactorySound("Cymbal Tamer", [
                "lowCeiling": -2.5, "midCeiling": -4, "highCeiling": -11, "ceiling": -1.2, "release": 0.055]))
        case .granularFreeze:
            (EffectFactorySound("Cloud Bed", [
                "size": 0.28, "density": 0.82, "position": 0.42, "spray": 0.2, "spread": 0.76, "mix": 0.32,
                "freeze": 0]),
             EffectFactorySound("Crystal Flecks", [
                "size": 0.042, "density": 0.46, "pitch": 12, "position": 0.15, "spray": 0.081, "spread": 0.92,
                "mix": 0.23, "freeze": 0]))
        case .busCompressor:
            (EffectFactorySound("Mix Cohesion", [
                "threshold": -14, "ratio": 1.6, "attack": 0.03, "release": 0.16, "autoRelease": 1, "knee": 8,
                "detectorHighPass": 105, "circuit": 1, "makeup": 0.5]),
             EffectFactorySound("Drum Weight", [
                "threshold": -21, "ratio": 5, "attack": 0.018, "release": 0.09, "knee": 4, "detectorHighPass": 75,
                "mix": 0.47, "makeup": 1.7]))
        case .tubeEQ:
            (EffectFactorySound("Kick Foundation", [
                "lowFrequency": 72, "lowBoost": 3.5, "lowAttenuation": 2, "highFrequency": 4200, "highBoost": 0.8,
                "highQ": 1.15, "drive": 3, "valve": 0.48, "output": -1.4]),
             EffectFactorySound("Silk Presence", [
                "lowFrequency": 95, "lowAttenuation": 1, "highFrequency": 8800, "highBoost": 2.25, "highQ": 0.58,
                "highCutFrequency": 14800, "highAttenuation": 1.25, "drive": 1.5, "valve": 0.35, "output": -0.85]))
        case .valveCompressor:
            (EffectFactorySound("Silk Lead", ["drive": 3, "threshold": -14, "time": 4, "mix": 0.72, "makeup": 0.8]),
             EffectFactorySound("Parallel Bass", [
                "drive": 7, "threshold": -17, "time": 1, "mix": 0.33, "makeup": 1.5]))
        case .consoleChannel:
            (EffectFactorySound("Close Vocal", [
                "circuit": 2, "drive": 4, "even": 0.09, "lowCut": 78, "mid": -1.65, "midFrequency": 345,
                "high": 1.25, "output": -0.7]),
             EffectFactorySound("Breakbeat Desk", [
                "circuit": 3, "drive": 7.5, "odd": 0.11, "lowCut": 31, "low": 1, "mid": 1.15, "midFrequency": 1950,
                "high": -0.65, "output": -1.55]))
        case .liveEQ:
            (EffectFactorySound("Stage Vocal", [
                "lowCutFrequency": 88, "lowCutSlope": 1, "band2Frequency": 310, "band2Gain": -2.25,
                "band2Q": 1.15, "band4Frequency": 2800, "band4Gain": 1.45, "band4Q": 0.85, "band5Frequency": 6700,
                "band5Gain": -1.15, "band5Q": 2.4, "band6Gain": 0.85, "output": -0.65]),
             EffectFactorySound("Make Room for Voice", [
                "band1Frequency": 125, "band1Gain": -4, "band1Place": 2, "band2Frequency": 360, "band2Gain": -1.25,
                "band2Place": 1, "band4Frequency": 2400, "band4Gain": -2.5, "band4Q": 0.82, "band4Place": 1,
                "band6Frequency": 9500, "band6Gain": 0.8, "band6Place": 2, "output": -0.25]))
        case .deepmasterLive:
            (EffectFactorySound("Club Floor", [
                "monoBelow": 105, "mudFrequency": 240, "mud": -1.1, "glueThreshold": -14,
                "glueDetectorHighPass": 110, "glueAttack": 0.028, "glueRelease": 0.11, "glueRatio": 1.7,
                "glueMix": 0.68, "limiterRelease": 0.095, "ceiling": -1.5]),
             EffectFactorySound("Acoustic Stage", [
                "mudFrequency": 310, "mud": -0.8, "presenceFrequency": 2650, "presence": 0.6,
                "airFrequency": 11500, "air": 0.7, "muDrive": 2, "muThreshold": -13, "muMix": 0.3,
                "limiterRelease": 0.19, "ceiling": -2]))
        case .squish, .deepmaster:
            nil
        }
    }
}
