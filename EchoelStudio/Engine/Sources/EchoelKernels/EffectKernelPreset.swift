import EchoelCore
import EchoelDSP

/// A starting sound one of Echoel's effects offers as a factory preset, in the preset menu of its
/// page in the app and of a host (AUM, GarageBand): its name and a value for every address of the
/// effect's kernel, so choosing it sounds the same in both.
public struct EffectKernelPreset: Sendable, Equatable {
    public let name: String
    /// By address: `values[i]` is the value of the kernel's `parameters[i]`.
    public let values: [Float]

    public init(name: String, values: [Float]) {
        self.name = name
        self.values = values
    }

    /// The effect's starting sounds, in the order a host can save.
    /// Squish offers the desktop plug-in's twelve programs (`Squish.presets`), Deepmaster its seven
    /// factory presets (`Deepmaster.presets`). Every address has a value, and one a program leaves
    /// alone holds the effect's default: choosing a preset replaces the whole sound, as the desktop
    /// plug-ins' presets do. A host stores a preset's place in its session, so a list only ever
    /// grows at the end. Builds arrays.
    public static func factory(for effect: StandardEffect) -> [EffectKernelPreset] {
        switch effect {
        case .squish:
            let rows = EffectKernel.parameters(for: .squish)
            return Squish.presets.map { preset in
                let named = values(of: preset.settings)
                return EffectKernelPreset(name: preset.name, values: rows.map { named[$0.identifier] ?? $0.defaultValue })
            }
        case .deepmaster:
            let rows = EffectKernel.parameters(for: .deepmaster)
            return Deepmaster.presets.map { preset in
                let byAddress = values(of: preset.settings)
                return EffectKernelPreset(name: preset.name, values: rows.indices.map {
                    $0 < byAddress.count ? byAddress[$0] : rows[$0].defaultValue
                })
            }
        default:
            let rows = EffectKernel.parameters(for: effect)
            let defaults = rows.map(\.defaultValue)
            let initial = EffectKernelPreset(name: EffectFactorySlot.initial.name(for: effect), values: defaults)
            guard let change = effect.factoryVariation,
                  let row = rows.first(where: { $0.identifier == change.identifier }) else { return [initial] }
            var variation = defaults
            variation[row.address] = change.value
            let second = EffectKernelPreset(name: change.name, values: variation)
            guard let pair = effect.studioSounds else { return [initial, second] }
            func expand(_ sound: EffectFactorySound) -> EffectKernelPreset {
                EffectKernelPreset(name: sound.name, values: rows.map { sound.settings[$0.identifier] ?? $0.defaultValue })
            }
            return [initial, second, expand(pair.a), expand(pair.b)]
        }
    }

    /// Squish's settings by the identifiers of its kernel's parameters: the inverse of the kernel's
    /// `case .squish` in `applySettings`.
    static func values(of s: Squish.Settings) -> [String: Float] {
        ["threshold": Float(s.threshold), "ratio": Float(s.ratio), "attack": Float(s.attack), "release": Float(s.release),
         "detectorHighpass": Float(s.detectorHighpass), "compMix": Float(s.compMix), "strike": Float(s.strike),
         "body": Float(s.body), "focus": Float(s.focus), "gate": Float(s.gate), "fundamental": Float(s.fundamental),
         "ring": Float(s.ring), "foundation": Float(s.foundation), "drive": Float(s.drive), "wash": Float(s.wash),
         "decay": Float(s.decay), "damping": Float(s.damping), "hitDuck": Float(s.hitDuck),
         "washLowCut": Float(s.washLowCut), "echoGrid": Float(s.echoGrid), "echoFeedback": Float(s.echoFeedback),
         "mix": Float(s.mix), "output": Float(s.output)]
    }

    /// Deepmaster's settings by the addresses of its kernel's parameters: the inverse of the
    /// kernel's `case .deepmaster` in `applySettings`, in seconds and 0 … 1 where the settings
    /// hold ms and %.
    static func values(of s: Deepmaster.Settings) -> [Float] {
        [
            Float(s.input), Float(s.console), Float(s.consoleDrive), Float(s.even / 100), Float(s.odd / 100),
            Float(s.crosstalk), Float(s.tapeMix / 100), Float(s.tapeDrive), Float(s.tapeSpeed), Float(s.tapeBias),
            Float(s.tapeBump), Float(s.tapeEmphasis), Float(s.tapeMemory / 100), s.tapeAutoGain ? 1 : 0,
            Float(s.lowBoostFrequency), Float(s.lowBoost), Float(s.lowAttenuation), Float(s.highBoostFrequency),
            Float(s.highBoost), Float(s.highBandwidth), Float(s.highAttenuationFrequency), Float(s.highAttenuation),
            Float(s.eqDomain), Float(s.highPass), Float(s.highPassSlope), Float(s.monoBelow), Float(s.punchFrequency),
            Float(s.punch), Float(s.punchQ), Float(s.mudFrequency), Float(s.mud), Float(s.mudQ),
            Float(s.presenceFrequency), Float(s.presence), Float(s.presenceQ), Float(s.airFrequency), Float(s.air),
            Float(s.airQ), Float(s.tilt), Float(s.tiltPivot), Float(s.glueThreshold), Float(s.glueDetectorHighPass),
            Float(s.glueAttack / 1000), Float(s.glueRelease / 1000), s.glueAutoRelease ? 1 : 0, Float(s.glueRatio),
            Float(s.glueKnee), Float(s.glueMix / 100), s.glueFeedback ? 1 : 0, Float(s.glueMakeup), Float(s.muMix / 100),
            Float(s.muDrive), Float(s.muThreshold), Float(s.muTime), s.muMidSide ? 1 : 0, Float(s.muLink / 100),
            Float(s.muMakeup), Float(s.lowSplit), Float(s.highSplit), Float(s.subSplit / 100), Float(s.bodySplit),
            Float(s.airSplit), s.bandAutoGain ? 1 : 0, Float(s.sub.shape), Float(s.sub.drive), Float(s.sub.knee),
            Float(s.sub.mix / 100), Float(s.sub.threshold), s.sub.solo ? 1 : 0, Float(s.bass.shape), Float(s.bass.drive),
            Float(s.bass.knee), Float(s.bass.mix / 100), Float(s.bass.threshold), s.bass.solo ? 1 : 0,
            Float(s.lowMids.shape), Float(s.lowMids.drive), Float(s.lowMids.knee), Float(s.lowMids.mix / 100),
            Float(s.lowMids.threshold), s.lowMids.solo ? 1 : 0, Float(s.body.shape), Float(s.body.drive),
            Float(s.body.knee), Float(s.body.mix / 100), Float(s.body.threshold), s.body.solo ? 1 : 0,
            Float(s.presenceBand.shape), Float(s.presenceBand.drive), Float(s.presenceBand.knee),
            Float(s.presenceBand.mix / 100), Float(s.presenceBand.threshold), s.presenceBand.solo ? 1 : 0,
            Float(s.airBand.shape), Float(s.airBand.drive), Float(s.airBand.knee), Float(s.airBand.mix / 100),
            Float(s.airBand.threshold), s.airBand.solo ? 1 : 0, Float(s.limiterStyle), Float(s.lookahead / 1000),
            Float(s.limiterRelease / 1000), Float(s.ceiling), Float(s.output), Float(s.push), s.vinyl ? 1 : 0,
            Float(s.discSideHighPass), Float(s.discTrim), Float(s.discHighLimit)
        ]
    }
}
