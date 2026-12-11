/// The Audio Units Echoel makes, as the app's store and the plugins themselves know them. All of
/// them ship in ONE extension (`com.echoelmusic.app.auv3`); the instruments are unlocked by the
/// one purchase the plugin layer names (`PluginUnlock`, `Plugins/Shared/PluginUnlock.swift`), the
/// effects need nothing. The open packages describe the plugins; they do not know that anything
/// is sold — the product id lives with the store and the licence check that read it.
///
/// A component's `name` is the unit's own name; the host shows it after the manufacturer
/// ("Echoelmusic: Synth"; conductor 2026-10-31, maker renamed 2026-11-09), so it never repeats the maker. Type, subtype and
/// manufacturer are what a host session saves, and they never change.
public struct OwnPlugin: Sendable, Equatable, Identifiable {
    public let component: PluginComponent
    public let summary: String

    public var id: UInt32 { component.subtype }

    public static let synth = OwnPlugin(
        component: PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("eSyn"),
                                   manufacturer: PluginComponent.code("Echo"), name: "Synth",
                                   manufacturerName: "Echoelmusic"),
        summary: "The studio's synth.")

    public static let drums = OwnPlugin(
        component: PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("eDrm"),
                                   manufacturer: PluginComponent.code("Echo"), name: "Drums",
                                   manufacturerName: "Echoelmusic"),
        summary: "The studio's synthesized drum kit on the General MIDI drum map.")

    /// External AU instrument preview. Its identity is independent of the three Studio devices.
    public static let loopmaker = OwnPlugin(
        component: PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("eLmk"),
                                   manufacturer: PluginComponent.code("Echo"), name: "Loopmaker",
                                   manufacturerName: "Echoelmusic"),
        summary: "Play a two-bar loop across four sound worlds.")

    public static let sampler = OwnPlugin(
        component: PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("eSmp"),
                                   manufacturer: PluginComponent.code("Echo"), name: "Sampler",
                                   manufacturerName: "Echoelmusic"),
        summary: "Load a sample and play it across the keys. The sample is saved with the host's session.")

    /// Every standard effect for other hosts (`StandardEffect.extensionComponent`), named by the
    /// one list they come from, so the line can never describe fewer or other effects than the
    /// extension carries. In Echoel itself they stay free under their own ids.
    public static let effects = OwnPlugin(
        component: PluginComponent(type: PluginComponent.code("aufx"), subtype: PluginComponent.code("xEQ5"),
                                   manufacturer: PluginComponent.code("Echo"), name: "Effects",
                                   manufacturerName: "Echoelmusic"),
        summary: StandardEffect.freeSummary)

    /// The instrument the earlier Echoelmusic app shipped (`echl`, "EchoelBodyVibe"). The
    /// extension still answers to it with the synth, so a host session saved with it opens.
    /// Not listed in the store: it is a door for old sessions, not a product.
    public static let legacyBodyVibe = OwnPlugin(
        component: PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("echl"),
                                   manufacturer: PluginComponent.code("Echo"), name: "Synth",
                                   manufacturerName: "Echoelmusic"),
        summary: "Opens host sessions saved with the earlier Echoelmusic instrument.")

    /// What the purchase unlocks in other hosts.
    public static let instruments: [OwnPlugin] = [synth, drums, sampler]
    /// Free in other hosts as in Echoel.
    public static let free: [OwnPlugin] = [effects]
    public static let all: [OwnPlugin] = instruments + free
}

extension InstrumentDevice {
    /// The unit other apps load for this built-in instrument; nil for a hosted plugin or an
    /// instrument from a later build. The instrument browser lists these under "Echoelmusic".
    public var ownComponent: PluginComponent? {
        switch self {
        case .synth: OwnPlugin.synth.component
        case .drums: OwnPlugin.drums.component
        case .sampler: OwnPlugin.sampler.component
        case .plugin, .unrecognized: nil
        }
    }

    /// The built-in instrument an own unit is, so choosing it in the instrument browser plays the
    /// track with the app's own instrument instead of hosting the unit (the app never hosts its own
    /// components, `PluginCatalogFilter.catalogue`). Nil for any other component.
    public init?(ownComponent component: PluginComponent) {
        guard let match = InstrumentDevice.builtIn.first(where: { $0.ownComponent == component }) else { return nil }
        self = match
    }
}

/// The drum kit's note map as one line, for every place that explains it — the Drums page in
/// the Studio and the Drums plugin in a host say the same thing. One note per piece, in note
/// order, and the rim in a sentence of its own, because it plays only where it is chosen;
/// `DrumMapTests` (EchoelKernelsTests) plays each one through the kit and checks it sounds as the
/// piece it names, so the line cannot drift from what the kit plays.
public enum DrumNoteMap {
    public static let pieces: [(name: String, note: Int)] = [
        ("Kick", 36), ("Snare", 38), ("Clap", 39), ("Closed Hat", 42),
        ("Low Tom", 45), ("Open Hat", 46), ("Crash", 49), ("High Tom", 50),
    ]

    /// The piece note 37 plays where the row "Note 37" says Rim; the clap otherwise.
    public static let sideStick = "Note 37 plays the clap, or the rim where Note 37 is set to Rim."

    /// What notes 47 and 48 play: the high tom, or the mid tom where their row says so.
    public static let midTom = "Notes 47 and 48 play the high tom, or the mid tom where Notes 47, 48 is set to Mid Tom."

    /// What notes 51, 53 and 59 play: the crash on 51 and 59, or the ride on all three where their
    /// row says so.
    public static let ride = "Notes 51 and 59 play the crash; where Notes 51, 53, 59 is set to Ride, they and 53 play the ride."

    /// What notes 56 and 75 play: nothing, or the cowbell and the clave where their row says so.
    public static let percussion = "Notes 56 and 75 are silent; where Notes 56, 75 is set to Cowbell, Clave, 56 plays the cowbell and 75 the clave."

    /// "General MIDI drum map: Kick 36 · Snare 38 · … · Clave 75. Note 37 plays the clap, …"
    public static var line: String {
        "General MIDI drum map: " + pieces.map { "\($0.name) \($0.note)" }.joined(separator: " · ") + ". "
            + [sideStick, midTom, ride, percussion].joined(separator: " ")
    }
}

/// The effects every Echoel user has, free: the channel tools of a desk. They are Audio Units
/// registered inside the app, so they sit on the same insert chain as any other plugin and are
/// saved, automated and learned the same way.
public enum StandardEffect: String, CaseIterable, Sendable, Identifiable {
    // A new effect goes at the end: a saved insert names its component, never this order.
    case equalizer, compressor, delay, reverb, chorus, phaser, flanger, limiter, saturation, tremolo, bitcrusher, tape, stereoWidth, ringModulator, frequencyShifter,
        pitchCorrection, harmonizer, granular, formantFilter, transientDesigner, midSide, multibandCompressor,
        dynamicEQ, multibandClipper, deEsser, squish, deepmaster, duck, envelopeFollower, harmonics, whirltool, tubeStage, granularFreeze, busCompressor, tubeEQ, valveCompressor, consoleChannel, multibandLimiter, liveEQ, deepmasterLive

    public var id: String { rawValue }

    /// The effects as one line for a store or a plugin list: how many, that they are free, the first
    /// four by name. Built from `allCases`, so a new effect is counted the day it is added.
    public static var freeSummary: String {
        let named = allCases.prefix(4).map(\.title)
        let more = allCases.count - named.count
        let names = named.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
        return "\(allCases.count) effects, free in every host: \(names)."
    }

    public enum Family: String, CaseIterable, Sendable {
        case tone = "EQ & Filters"
        case dynamics = "Dynamics"
        case colour = "Drive & Colour"
        case modulation = "Modulation"
        case pitch = "Pitch & Grains"
        case space = "Space & Stereo"
    }

    // The same three-letter suffix names an effect in songs (e…) and other hosts (x…).
    // Keep the suffix independent of display names, families and listing order.
    private var descriptor: (title: String, suffix: String, family: Family) {
        switch self {
        case .equalizer: ("EQ", "EQ5", .tone)
        case .compressor: ("Compressor", "Cmp", .dynamics)
        case .delay: ("Delay", "Dly", .space)
        case .reverb: ("Reverb", "Rvb", .space)
        case .chorus: ("Chorus", "Cho", .modulation)
        case .phaser: ("Phaser", "Phs", .modulation)
        case .flanger: ("Flanger", "Flg", .modulation)
        case .limiter: ("Limiter", "Lim", .dynamics)
        case .saturation: ("Saturation", "Sat", .colour)
        case .tremolo: ("Tremolo", "Trm", .modulation)
        case .bitcrusher: ("Bitcrusher", "Bit", .colour)
        case .tape: ("Tape", "Tap", .colour)
        case .stereoWidth: ("Stereo Width", "Wid", .space)
        case .ringModulator: ("Ring Modulator", "Rng", .modulation)
        case .frequencyShifter: ("Frequency Shifter", "Fsh", .pitch)
        case .pitchCorrection: ("Pitch Correction", "Tun", .pitch)
        case .harmonizer: ("Harmonizer", "Hrm", .pitch)
        case .granular: ("Granular", "Grn", .pitch)
        case .formantFilter: ("Formant Filter", "Fmt", .tone)
        case .transientDesigner: ("Transient Designer", "Trn", .dynamics)
        case .midSide: ("Mid/Side", "MSd", .space)
        case .multibandCompressor: ("Multiband Compressor", "Mbc", .dynamics)
        case .dynamicEQ: ("Dynamic EQ", "DEQ", .tone)
        case .multibandClipper: ("Multiband Clipper", "MCl", .dynamics)
        case .deEsser: ("De-Esser", "Des", .dynamics)
        case .squish: ("Squish", "Sqh", .dynamics)
        case .deepmaster: ("Deepmaster", "Dpm", .dynamics)
        case .duck: ("Duck", "Dck", .dynamics)
        case .envelopeFollower: ("Envelope Follower", "Env", .modulation)
        case .harmonics: ("Harmonics", "Hmc", .colour)
        case .whirltool: ("Whirltool", "Whl", .modulation)
        case .tubeStage: ("Tube Stage", "Tub", .colour)
        case .granularFreeze: ("Granular Freeze", "GFr", .pitch)
        case .busCompressor: ("Bus Compressor", "Bus", .dynamics)
        case .tubeEQ: ("Tube EQ", "TEq", .tone)
        case .valveCompressor: ("Valve Compressor", "VCp", .dynamics)
        case .consoleChannel: ("Console Channel", "Con", .colour)
        case .multibandLimiter: ("Multiband Limiter", "MbL", .dynamics)
        case .liveEQ: ("Live EQ", "LEQ", .tone)
        case .deepmasterLive: ("Deepmaster Live", "DpL", .dynamics)
        }
    }

    public var title: String { descriptor.title }
    public var family: Family { descriptor.family }

    public var component: PluginComponent {
        PluginComponent(type: PluginComponent.code("aufx"), subtype: PluginComponent.code("e" + descriptor.suffix),
                        manufacturer: PluginComponent.code("Echo"), name: "Echoel \(title)", manufacturerName: "Echoel")
    }

    public var extensionComponent: PluginComponent {
        PluginComponent(type: PluginComponent.code("aufx"), subtype: PluginComponent.code("x" + descriptor.suffix),
                        manufacturer: PluginComponent.code("Echo"), name: title, manufacturerName: "Echoelmusic")
    }

    private static let localByComponent = Dictionary(uniqueKeysWithValues: allCases.map { ($0.component, $0) })
    private static let externalByComponent = Dictionary(uniqueKeysWithValues: allCases.map { ($0.extensionComponent, $0) })

    /// The standard effect an extension component is, if it is one.
    public init?(extensionComponent component: PluginComponent) {
        guard let match = Self.externalByComponent[component] else { return nil }
        self = match
    }

    /// The standard effect a component is, if it is one.
    public init?(component: PluginComponent) {
        guard let match = Self.localByComponent[component] else { return nil }
        self = match
    }
}
