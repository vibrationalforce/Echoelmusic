import EchoelCore
import Foundation

/// A vocal chain to start from: a few of Echoel's standard effects in a fixed order, each with
/// its settings. Built only from effects every user has — low cut, de-esser, compressor, a gentle
/// air shelf and optional colour, echoes or space — so a chain always loads, with no Audio Unit to find.
///
/// The template itself is written nowhere: applying it puts ordinary inserts on the track, each
/// with its values by identifier (`StandardEffectSettings`), exactly as if they had been added
/// and set by hand. A song stores those inserts, never the template's name — so a template can
/// be renamed or retuned without touching any saved song.
public enum VocalChain: CaseIterable, Sendable, Identifiable {
    case clean, present, warm, spoken
    case closeSilk, streetSlap, wideHook, dubThrow, pocketRadio, midnightHall

    public var id: Self { self }

    public var title: String {
        switch self {
        case .clean: "Clean"
        case .present: "Present"
        case .warm: "Warm"
        case .spoken: "Spoken"
        case .closeSilk: "Close Silk"
        case .streetSlap: "Street Slap"
        case .wideHook: "Wide Hook"
        case .dubThrow: "Dub Throw 150"
        case .pocketRadio: "Pocket Radio"
        case .midnightHall: "Midnight Hall"
        }
    }

    /// One line on what the chain does, for the menu.
    public var summary: String {
        switch self {
        case .clean: "Low cut, gentle compression, a little air and a small room."
        case .present: "Firmer compression and more presence, to sit in front of a busy mix."
        case .warm: "Softer top, slower compression and a slightly longer room."
        case .spoken: "Speech: mud cut, steady level, no reverb."
        case .closeSilk: "An intimate lead with soft consonants and a very short room."
        case .streetSlap: "A focused rap lead with soft drive and one close 92 ms echo."
        case .wideHook: "A doubled chorus with a clear centre and a bright plate behind it."
        case .dubThrow: "Ping-pong repeats at 300 ms, a dotted eighth at 150 BPM. Fixed time."
        case .pocketRadio: "Narrow, driven ad-libs with a dry finish and no delay tail."
        case .midnightHall: "A floating backing vocal with slow chorus and a dark four-second hall."
        }
    }

    /// One effect of the chain and its settings by parameter identifier; every identifier not
    /// named stays at the effect's default.
    public struct Stage: Equatable, Sendable {
        public struct Setting: Equatable, Sendable {
            public let identifier: String
            public let value: Float
        }

        public let effect: StandardEffect
        public let settings: [Setting]

        init(_ effect: StandardEffect, _ settings: [(String, Float)]) {
            self.effect = effect
            self.settings = settings.map { Setting(identifier: $0.0, value: $0.1) }
        }

        /// The insert's stored state: these values by identifier, the rest at their defaults.
        public var state: Data? {
            StandardEffectSettings.state(Dictionary(settings.map { ($0.identifier, $0.value) }, uniquingKeysWith: { $1 }),
                                         for: effect)
        }
    }

    /// In chain order: low cut first, so the compressor never works on rumble; the de-esser before
    /// the compressor, so an "s" does not pull the whole voice down; the air shelf after both, and
    /// the room last.
    public var stages: [Stage] {
        switch self {
        case .clean:
            [Stage(.equalizer, [("highpass", 80)]),
             Stage(.deEsser, [("frequency", 6_500), ("threshold", -30), ("range", 6)]),
             Stage(.compressor, [("threshold", -18), ("ratio", 2.5), ("attack", 0.015), ("release", 0.15),
                                 ("knee", 6), ("makeup", 2)]),
             Stage(.equalizer, [("highFrequency", 10_000), ("highGain", 1.5)]),
             Stage(.reverb, [("size", 0.3), ("decay", 0.8), ("predelay", 0.015), ("damping", 7_000), ("mix", 0.08)])]
        case .present:
            [Stage(.equalizer, [("highpass", 100)]),
             Stage(.deEsser, [("frequency", 7_000), ("threshold", -32), ("range", 8)]),
             Stage(.compressor, [("threshold", -22), ("ratio", 4), ("attack", 0.005), ("release", 0.1),
                                 ("knee", 6), ("makeup", 4)]),
             Stage(.equalizer, [("highMidFrequency", 3_000), ("highMidGain", 2), ("highMidQ", 0.9),
                                ("highFrequency", 10_000), ("highGain", 3)]),
             Stage(.reverb, [("size", 0.35), ("decay", 1.0), ("predelay", 0.02), ("damping", 8_000), ("mix", 0.1)])]
        case .warm:
            [Stage(.equalizer, [("highpass", 70), ("lowFrequency", 200), ("lowGain", 1.5)]),
             Stage(.deEsser, [("frequency", 6_000), ("threshold", -28), ("range", 5)]),
             Stage(.compressor, [("threshold", -20), ("ratio", 3), ("attack", 0.02), ("release", 0.2),
                                 ("knee", 9), ("makeup", 3)]),
             Stage(.equalizer, [("highMidFrequency", 3_000), ("highMidGain", -1), ("highFrequency", 12_000),
                                ("highGain", 1)]),
             Stage(.reverb, [("size", 0.45), ("decay", 1.4), ("predelay", 0.025), ("damping", 5_000), ("mix", 0.14)])]
        case .spoken:
            [Stage(.equalizer, [("highpass", 90), ("lowMidFrequency", 300), ("lowMidGain", -2), ("lowMidQ", 1)]),
             Stage(.deEsser, [("frequency", 6_500), ("threshold", -30), ("range", 6)]),
             Stage(.compressor, [("threshold", -24), ("ratio", 3.5), ("attack", 0.01), ("release", 0.18),
                                 ("knee", 6), ("makeup", 5)]),
             Stage(.equalizer, [("highFrequency", 9_000), ("highGain", 1.5)])]
        case .closeSilk:
            [Stage(.equalizer, [("highpass", 72), ("lowMidFrequency", 245), ("lowMidGain", -1.4), ("lowMidQ", 1.1)]),
             Stage(.deEsser, [("frequency", 5900), ("threshold", -31), ("range", 6.6)]),
             Stage(.compressor, [("threshold", -14.3), ("ratio", 2.1), ("attack", 0.014), ("release", 0.108),
                                 ("knee", 10), ("makeup", 2.15), ("mix", 0.84)]),
             Stage(.equalizer, [("highMidFrequency", 3350), ("highMidGain", -0.8), ("highMidQ", 1.35),
                                ("highFrequency", 11000), ("highGain", 2.3)]),
             Stage(.reverb, [("mode", 2), ("size", 0.27), ("decay", 0.82), ("predelay", 0.011), ("damping", 5700),
                             ("mix", 0.075)])]
        case .streetSlap:
            [Stage(.equalizer, [("highpass", 87), ("lowMidFrequency", 370), ("lowMidGain", -2.1),
                                ("lowMidQ", 1.15)]),
             Stage(.deEsser, [("frequency", 6850), ("threshold", -32), ("range", 7.2)]),
             Stage(.compressor, [("threshold", -15.5), ("ratio", 3.8), ("attack", 0.006), ("release", 0.075),
                                 ("knee", 5), ("makeup", 2.75), ("mix", 0.83)]),
             Stage(.saturation, [("drive", 0.36), ("tone", 0.83), ("mix", 0.3)]),
             Stage(.equalizer, [("highMidFrequency", 2350), ("highMidGain", 1.7), ("highMidQ", 0.82),
                                ("highFrequency", 9500), ("highGain", 0.7)]),
             Stage(.delay, [("time", 0.092), ("feedback", 0.065), ("mix", 0.145), ("damping", 3300)])]
        case .wideHook:
            [Stage(.equalizer, [("highpass", 102), ("lowMidFrequency", 420), ("lowMidGain", -1.7),
                                ("lowMidQ", 1.3)]),
             Stage(.deEsser, [("frequency", 7250), ("threshold", -33), ("range", 7.8)]),
             Stage(.compressor, [("threshold", -22.5), ("ratio", 1.9), ("attack", 0.009), ("release", 0.105),
                                 ("knee", 7), ("makeup", 6.25), ("mix", 0.9)]),
             Stage(.equalizer, [("highMidFrequency", 2600), ("highMidGain", 1.4), ("highMidQ", 0.85),
                                ("highFrequency", 10500), ("highGain", 2)]),
             Stage(.chorus, [("rate", 0.32), ("depth", 0.26), ("mix", 0.21)]),
             Stage(.reverb, [("mode", 1), ("size", 0.52), ("decay", 1.65), ("damping", 3500), ("predelay", 0.042),
                             ("mix", 0.15)])]
        case .dubThrow:
            [Stage(.equalizer, [("highpass", 115), ("lowMidFrequency", 315), ("lowMidGain", -1.2),
                                ("lowMidQ", 1.1)]),
             Stage(.deEsser, [("frequency", 5600), ("threshold", -32), ("range", 7.2)]),
             Stage(.compressor, [("threshold", -19.7), ("ratio", 1.78), ("attack", 0.011), ("release", 0.13),
                                 ("knee", 8), ("makeup", 4.85), ("mix", 0.84)]),
             Stage(.saturation, [("drive", 0.41), ("tone", 0.51), ("mix", 0.33)]),
             Stage(.equalizer, [("highMidFrequency", 1850), ("highMidGain", 1.8), ("highMidQ", 1.15),
                                ("highFrequency", 9000), ("highGain", 0.4)]),
             Stage(.delay, [("time", 0.3), ("feedback", 0.49), ("mix", 0.22), ("damping", 2350), ("pingPong", 1)]),
             Stage(.reverb, [("mode", 0), ("size", 0.61), ("decay", 1.85), ("damping", 3100), ("predelay", 0.023),
                             ("mix", 0.115)])]
        case .pocketRadio:
            [Stage(.equalizer, [("highpass", 220), ("lowMidFrequency", 560), ("lowMidGain", -2), ("lowMidQ", 0.85),
                                ("highFrequency", 3450), ("highGain", -8)]),
             Stage(.deEsser, [("frequency", 4300), ("threshold", -33), ("range", 7.8)]),
             Stage(.compressor, [("threshold", -12.0), ("ratio", 2.1), ("attack", 0.003), ("release", 0.063),
                                 ("knee", 4), ("makeup", 1.0), ("mix", 0.72)]),
             Stage(.saturation, [("drive", 0.72), ("tone", 0.33), ("mix", 0.62)]),
             Stage(.equalizer, [("highMidFrequency", 1610), ("highMidGain", 3.4), ("highMidQ", 1.4),
                                ("highFrequency", 8200), ("highGain", 0)])]
        case .midnightHall:
            [Stage(.equalizer, [("highpass", 115), ("lowMidFrequency", 465), ("lowMidGain", -1.8), ("lowMidQ", 1)]),
             Stage(.deEsser, [("frequency", 5400), ("threshold", -32), ("range", 7.2)]),
             Stage(.compressor, [("threshold", -23.3), ("ratio", 1.42), ("attack", 0.022), ("release", 0.24),
                                 ("knee", 11), ("makeup", 6.65), ("mix", 0.96)]),
             Stage(.equalizer, [("highMidFrequency", 3200), ("highMidGain", -2), ("highMidQ", 0.85),
                                ("highFrequency", 12400), ("highGain", 1.5)]),
             Stage(.chorus, [("rate", 0.17), ("depth", 0.48), ("mix", 0.235)]),
             Stage(.reverb, [("mode", 0), ("size", 0.83), ("decay", 4), ("damping", 3650), ("predelay", 0.051),
                             ("mix", 0.27)])]
        }
    }

    /// The commands that put this chain on `track` IN PLACE of its current effects. Replace, not
    /// append: a template is a starting point for the whole chain, and appending onto an existing
    /// one would double the compressor and could run past `Insert.maximumPerTrack`. Perform them
    /// as one step (`ProjectStore.perform(_:title:)` with `actionTitle`), so one undo brings the
    /// old chain back. Inserts kept from a newer build are not touched and keep their places; if
    /// they leave too few, the door refuses the whole step and nothing changes. `makeID` names
    /// each new insert.
    public func commands(for track: Track, makeID: () -> InsertID = { InsertID() }) -> [Command] {
        var commands: [Command] = track.inserts.map { .removeInsert(track: track.id, $0.id) }
        for stage in stages {
            let id = makeID()
            commands.append(.addInsert(track: track.id, id: id, plugin: stage.effect.component, index: nil))
            commands.append(.setInsertState(track: track.id, id, stage.state))
        }
        return commands
    }

    /// The undo step's name.
    public static let actionTitle = "Apply Vocal Chain"
}
