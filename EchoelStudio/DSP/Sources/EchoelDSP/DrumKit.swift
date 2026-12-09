import Foundation

/// A synthesized drum kit: thirteen one-shot voices on the General MIDI drum map, so a pattern
/// sounds without a single sample file. Render-thread safe — every voice is preallocated, every
/// decay is a precomputed per-sample multiplier, the noise is a 32-bit xorshift.
public struct DrumKit: Sendable {
    public enum Piece: Int, CaseIterable, Sendable {
        // A new piece goes at the end: a host and the kernel find a piece by its raw value.
        case kick, snare, clap, lowTom, highTom, closedHat, openHat, crash, rim, cowbell, clave, midTom, ride

        /// The General MIDI drum notes each piece answers to in a kit whose note 37 plays the
        /// clap, as every kit does until the rim is chosen (`DrumKit.piece(forPitch:)`); anything
        /// else is ignored.
        public static func forPitch(_ pitch: UInt8) -> Piece? {
            switch pitch {
            case 35, 36: .kick
            case 38, 40: .snare
            case 37, 39: .clap
            case 41, 43, 45: .lowTom
            case 47, 48, 50: .highTom
            case 42, 44: .closedHat
            case 46: .openHat
            case 49, 51, 52, 55, 57, 59: .crash
            case 56: .cowbell
            case 75: .clave
            default: nil
            }
        }
    }

    /// One piece's sound on top of what it is: its tune in semitones (−24 … 24), its decay as a
    /// factor on its own length (0.1 … 4) and its level as a factor (0 … 1). The defaults play the
    /// piece exactly as it always sounded.
    public struct PieceSound: Equatable, Sendable {
        public var tune: Float
        public var decay: Float
        public var level: Float

        public init(tune: Float = 0, decay: Float = 1, level: Float = 1) {
            self.tune = tune
            self.decay = decay
            self.level = level
        }

        /// The sound a voice can play: finite and inside its range.
        var playable: PieceSound {
            PieceSound(tune: tune.isFinite ? Swift.min(Swift.max(tune, -24), 24) : 0,
                       decay: decay.isFinite ? Swift.min(Swift.max(decay, 0.1), 4) : 1,
                       level: level.isFinite ? Swift.min(Swift.max(level, 0), 1) : 1)
        }
    }

    /// The hats' sound: filtered noise (as the kit always played them), or six detuned square
    /// waves through a highpass — the metal of an analog drum machine's hats.
    public enum HatModel: Int, Sendable { case noise, metal }
    /// The toms' sound: a sine with a pitch drop (as always), or a struck membrane — six modal
    /// resonators at the circular membrane's mode ratios, the higher modes dying sooner.
    public enum TomModel: Int, Sendable { case sine, modal }
    /// The kick's sound: a sine with a pitch drop and a breath of noise (as always), or a sine
    /// whose pitch falls in two stages — a knock of a few milliseconds over the body's dive — and
    /// that goes through a soft curve while it is loud, so the hit is dense and the tail a sine.
    public enum KickModel: Int, Sendable { case sine, punch }
    /// The snare's sound: a sine under a band of noise (as always), or a shell — two modes of the
    /// head that start high and fall back, a short snap of band noise and the wires over it,
    /// each with a length of its own.
    public enum SnareModel: Int, Sendable { case noise, shell }
    /// The clap's sound: three bursts of band noise and their tail (as always), or hands that do
    /// not land together — two bursts, the strike, a short dark ring under it and air over it
    /// (`HitVoice` playing `HitSound.clap`).
    public enum ClapModel: Int, Sendable { case noise, hands }
    /// What note 37, the General MIDI side stick, plays: the clap (as it always did), or the rim
    /// — a stick on the hoop, a short knock of the stick's own modes over a click.
    public enum SideStick: Int, Sendable { case clap, rim }
    /// What notes 47 and 48, the General MIDI low-mid and high-mid toms, play: the high tom (as
    /// they always did), or the mid tom, pitched between the low and the high one.
    public enum MidTomNotes: Int, Sendable { case highTom, midTom }
    /// What notes 51 and 59, the General MIDI ride cymbals, and 53, the ride bell, play: the
    /// crash on 51 and 59 and nothing on 53 (as always), or the ride on all three.
    public enum RideNotes: Int, Sendable { case crash, ride }
    /// What notes 56 and 75, the General MIDI cowbell and claves, play: nothing (as they always did,
    /// so a song or a MIDI file that has such notes sounds as it always has), or the cowbell and the clave.
    public enum PercussionNotes: Int, Sendable { case silent, played }

    private var voices: [DrumVoice]
    /// The hands' clap is a voice of its own beside the pieces' voices; a noise clap that still rings
    /// when the model changes finishes there.
    private var hands: HitVoice
    private var clapHands = false
    private var sideStickRim = false
    private var midToms = false
    private var rides = false
    private var percussion = false
    private let sampleRate: Float

    public init(sampleRate: Float = 48_000) {
        let rate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 48_000
        self.sampleRate = rate
        voices = Piece.allCases.map { DrumVoice(piece: $0, sampleRate: rate) }
        hands = HitVoice(sampleRate: rate)
    }

    public var activeVoiceCount: Int { voices.reduce(hands.isActive ? 1 : 0) { $0 + ($1.isActive ? 1 : 0) } }

    /// The piece `pitch` strikes in this kit: the General MIDI map, with note 37 the rim, notes
    /// 47 and 48 the mid tom, notes 51, 53 and 59 the ride and notes 56 and 75 the cowbell and the
    /// clave once each is chosen (nothing plays on 56 and 75 before).
    public func piece(forPitch pitch: UInt8) -> Piece? {
        if pitch == 37, sideStickRim { return .rim }
        if pitch == 47 || pitch == 48, midToms { return .midTom }
        if pitch == 51 || pitch == 53 || pitch == 59, rides { return .ride }
        if pitch == 56 || pitch == 75 { return percussion ? Piece.forPitch(pitch) : nil }
        return Piece.forPitch(pitch)
    }

    public mutating func noteOn(pitch: UInt8, velocity: UInt8) {
        guard velocity > 0, let piece = piece(forPitch: pitch) else { return }
        // A closed hat cuts the open one off, as on every drum machine.
        if piece == .closedHat { voices[Piece.openHat.rawValue].choke() }
        if piece == .clap, clapHands {
            hands.trigger(Self.handsSound(voices[piece.rawValue].sound), velocity: velocity)
            return
        }
        voices[piece.rawValue].trigger(velocity: velocity)
    }

    /// How loud the hands' clap is against the hit voice's own level: all of it, which puts it
    /// beside the noise clap at the piece's own tune at 44.1 and 48 kHz (measured over the first
    /// 100 ms: 0.87 of it). The hit voice levels its band and the noise clap does not, so tuned
    /// up the hands are the quieter of the two and tuned down the louder; and the noise clap's
    /// band loses level as the rate rises, so at 96 kHz the hands are about 1.5 times as loud.
    /// At 192 kHz and above a hard roll can put a single hit of the hands a little over 1.
    static var handsLevel: Float { 1 }

    /// The hands' clap as the piece's sound sets it: tune moves the band, decay the strike and
    /// the ring under it, level the level.
    static func handsSound(_ sound: PieceSound) -> HitSound {
        var hit = HitSound.clap
        if sound.tune != 0 { hit.band *= exp2f(sound.tune / 12) }
        if sound.decay != 1 {
            hit.snap *= sound.decay
            hit.tail *= sound.decay
        }
        hit.level = handsLevel * sound.level
        return hit
    }

    /// The piece's tune, decay and level from its next hit on: a ringing hit keeps its sound, so
    /// a change never steps inside one. Render-safe.
    public mutating func setSound(_ sound: PieceSound, for piece: Piece) {
        voices[piece.rawValue].sound = sound.playable
    }

    public func sound(of piece: Piece) -> PieceSound { voices[piece.rawValue].sound }

    /// How far the kick's pitch falls on a hit, as a factor on the kit's own drop (1): 0 is a flat
    /// sine, 4 the long dive of an 808 kick. From the next hit on; render-safe.
    public mutating func setKickGlide(_ amount: Float) {
        voices[Piece.kick.rawValue].glide = amount.isFinite ? Swift.min(Swift.max(amount, 0), 4) : 1
    }

    /// The kick's model from its next hit on. Render-safe.
    public mutating func setKickModel(_ model: KickModel) {
        voices[Piece.kick.rawValue].punch = model == .punch
    }

    /// The clap's model from its next hit on. Render-safe.
    public mutating func setClapModel(_ model: ClapModel) {
        clapHands = model == .hands
    }

    /// What note 37 plays from its next hit on; a ringing clap or rim finishes. Render-safe.
    public mutating func setSideStick(_ choice: SideStick) {
        sideStickRim = choice == .rim
    }

    /// What notes 47 and 48 play from their next hit on; a ringing tom finishes. Render-safe.
    public mutating func setMidTomNotes(_ choice: MidTomNotes) {
        midToms = choice == .midTom
    }

    /// What notes 51, 53 and 59 play from their next hit on; a ringing cymbal finishes.
    /// Render-safe.
    public mutating func setRideNotes(_ choice: RideNotes) {
        rides = choice == .ride
    }

    /// Whether notes 56 and 75 sound from their next hit on; a ringing cowbell or clave finishes.
    /// Render-safe.
    public mutating func setPercussionNotes(_ choice: PercussionNotes) {
        percussion = choice == .played
    }

    /// The snare's model from its next hit on. Render-safe.
    public mutating func setSnareModel(_ model: SnareModel) {
        voices[Piece.snare.rawValue].shell = model == .shell
    }

    /// Both hats' model from their next hit on. Render-safe.
    public mutating func setHatModel(_ model: HatModel) {
        voices[Piece.closedHat.rawValue].metal = model == .metal
        voices[Piece.openHat.rawValue].metal = model == .metal
    }

    /// The toms' model from their next hit on, the mid tom's with the others'. Render-safe.
    public mutating func setTomModel(_ model: TomModel) {
        voices[Piece.lowTom.rawValue].modal = model == .modal
        voices[Piece.highTom.rawValue].modal = model == .modal
        voices[Piece.midTom.rawValue].modal = model == .modal
    }

    /// Drums are one-shots: a note-off changes nothing.
    public mutating func noteOff(pitch: UInt8) {}

    /// Lets ringing hits finish; there is nothing held to release.
    public mutating func allNotesOff() {}

    public mutating func reset() {
        for i in voices.indices { voices[i].silence() }
        hands.silence()
    }

    /// Adds every sounding piece into `buffer`; the caller clears it first.
    public mutating func render(into buffer: UnsafeMutableBufferPointer<Float>) {
        guard !buffer.isEmpty else { return }
        voices.withUnsafeMutableBufferPointer { all in
            for i in all.indices where all[i].isActive {
                all[i].render(into: buffer)
            }
        }
        hands.render(into: buffer)
    }
}

struct DrumVoice: Sendable {
    let piece: DrumKit.Piece
    private let sampleRate: Float

    private(set) var isActive = false
    /// What the next hit plays: tune, decay and level, the kick's glide and model, the snare's,
    /// the hats' and the toms' model.
    var sound = DrumKit.PieceSound()
    var glide: Float = 1
    var punch = false
    var shell = false
    var metal = false
    var modal = false
    /// The tune as a frequency ratio, taken at the hit.
    private var ratio: Float = 1
    /// The model the sounding hit plays; a change waits for the next hit.
    private var playsPunch = false
    private var playsShell = false
    private var playsMetal = false
    private var playsModal = false
    /// The metal hat's six square oscillators (lanes 0 … 5) and the membrane's six modes.
    private var squarePhase = SIMD8<Float>(repeating: 0)
    private var squareStep = SIMD8<Float>(repeating: 0)
    private var modeA1 = SIMD8<Float>(repeating: 0)
    private var modeA2 = SIMD8<Float>(repeating: 0)
    private var modeY1 = SIMD8<Float>(repeating: 0)
    private var modeY2 = SIMD8<Float>(repeating: 0)
    private var gain: Float = 0
    private var amp: Float = 0
    private var ampDecay: Float = 1
    /// Pitch sweep for kick and toms: `sweep` decays toward 0 and adds to the base frequency.
    private var sweep: Float = 0
    private var sweepDecay: Float = 1
    /// The punch kick's first stage: a second sweep, higher and gone in a few milliseconds.
    private var knock: Float = 0
    private var knockDecay: Float = 1
    /// The shell snare: the upper mode's phase, what each part still has of the hit's level
    /// (`amp` falls under all of them, so each is a share that falls further), and the wires'
    /// way in and their high-pass.
    private var upperPhase: Float = 0
    private var lowLeft: Float = 1
    private var lowFall: Float = 1
    private var upperLeft: Float = 1
    private var upperFall: Float = 1
    private var snapLeft: Float = 1
    private var snapFall: Float = 1
    private var wireRise: Float = 0
    private var wireStep: Float = 1
    private var wireLow: Float = 0
    private var wirePole: Float = 1
    private var phase: Float = 0
    /// How many samples the click of a struck piece (`Struck`) lasts at this rate, and how loud
    /// its modes and its click are.
    private var clickFrames = 1
    private var modeLevel: Float = 0
    private var clickLevel: Float = 0
    private var elapsed: Int = 0
    private var noise: UInt32 = 0x9E37_79B9
    private var filter: SVFilter
    /// A hit on a voice that still rings starts its waveform over at phase 0, while the old one
    /// stood wherever it was: what the voice played last carries over and fades in ~2.5 ms, so a
    /// tom or kick roll does not click on every hit (audit 2026-10-23).
    private var lastOutput: Float = 0
    private var carry: Float = 0
    private let carryDecay: Float
    static let carrySeconds: Float = 0.0025

    /// −60 dB: below this a voice is inaudible and stops.
    private static let floor: Float = 1e-3

    init(piece: DrumKit.Piece, sampleRate: Float) {
        self.piece = piece
        self.sampleRate = sampleRate
        carryDecay = Self.coefficient(seconds: Self.carrySeconds, sampleRate: sampleRate)
        let setup: (mode: SVFilter.Mode, cutoff: Float) = switch piece {
        case .snare: (.bandpass, 1_800)
        case .clap: (.bandpass, 1_200)
        case .closedHat, .openHat: (.highpass, 7_000)
        case .crash: (.highpass, 5_000)
        case .rim: (.bandpass, Self.rimClickHz)
        case .cowbell: (.bandpass, Self.cowbellClickHz)
        case .clave: (.bandpass, Self.claveClickHz)
        case .ride: (.bandpass, Self.rideWashHz)
        case .kick, .lowTom, .highTom, .midTom: (.lowpass, 8_000)
        }
        filter = SVFilter(mode: setup.mode, cutoff: setup.cutoff, resonance: 0.2, sampleRate: sampleRate)
    }

    /// Seconds for the amplitude to fall by a factor of e.
    private var decaySeconds: Float {
        switch piece {
        case .kick: 0.32
        case .snare: 0.13
        case .clap: 0.12
        case .lowTom: 0.28
        case .highTom: 0.22
        case .closedHat: 0.035
        case .openHat: 0.30
        case .crash: 0.80
        case .rim: Self.rimSeconds
        case .cowbell: Self.cowbellSeconds
        case .clave: Self.claveSeconds
        case .midTom: 0.25
        case .ride: Self.rideSeconds
        }
    }

    private var baseHz: Float {
        switch piece {
        case .kick: 48
        case .snare: 185
        case .lowTom: 95
        case .highTom: 150
        case .rim: Self.rimHz
        case .cowbell: Self.cowbellHz
        case .clave: Self.claveHz
        case .midTom: 120
        case .ride: Self.rideHz
        default: 0
        }
    }

    private var sweepHz: Float {
        switch piece {
        case .kick: 120
        case .lowTom, .highTom, .midTom: 60
        default: 0
        }
    }

    /// The analog drum machine's hat oscillators (Hz): six square waves at inharmonic ratios.
    static let metalHz = SIMD8<Float>(205.3, 304.4, 369.6, 522.7, 540, 800, 0, 0)
    static let metalStart = SIMD8<Float>(0, 0.37, 0.71, 0.13, 0.52, 0.89, 0, 0)
    /// The circular membrane's first six mode ratios (zeros of the Bessel functions) and how loud
    /// each mode is struck.
    static let membraneRatios = SIMD8<Float>(1, 1.593, 2.136, 2.296, 2.653, 2.917, 0, 0)
    static let membraneLevels = SIMD8<Float>(1, 0.55, 0.4, 0.3, 0.2, 0.15, 0, 0)

    /// The rim. A stick struck on the hoop rings in its own bending modes, those of a bar free at
    /// both ends: about 1, 2.756 and 5.404 times the lowest, the squares of the ratios of the
    /// first roots of cos x · cosh x = 1 (4.730, 7.853 and 10.996). Each is a two-pole resonator
    /// struck once, as the modal toms' are, the higher ones dying sooner; over them a click of
    /// band noise for the first 1.5 ms, where the stick meets the metal. The hit's envelope falls
    /// by a factor of e in 45 ms, and each mode rings down inside it, so the lowest mode falls by
    /// e in about 25 ms and the higher ones sooner.
    static var rimHz: Float { 520 }
    static var rimSeconds: Float { 0.045 }
    static var rimRatios: SIMD8<Float> { SIMD8(1, 2.756, 5.404, 0, 0, 0, 0, 0) }
    static var rimLevels: SIMD8<Float> { SIMD8(1, 0.6, 0.35, 0, 0, 0, 0, 0) }
    static var rimClickHz: Float { 3_000 }
    static var rimClickSeconds: Float { 0.0015 }
    /// How loud the modes and the click are in the hit: at the kit's defaults, by RMS over the
    /// first 100 ms, quieter than the snare and louder than the clap note 37 plays until the rim
    /// is chosen (`DrumKitRimTests`). A re-hit carries the ringing one over, so a roll reaches
    /// higher than a single hit, and how high depends on the click's noise, which differs from
    /// hit to hit: what follows is a measurement of the kit's own noise, not a bound. Hits 50 ms
    /// apart at decay 4, every whole tune, at 44.1, 48 and 96 kHz, peaked at 0.87 over 8 hits,
    /// 0.90 over 60 and 0.95 over 400 (2026-12-04, all three at 44.1 kHz, the first two at tune
    /// 23 and the third at tune 19; a probe test rolling the kit as `DrumKitRimTests` does, which
    /// itself tries 8 hits a roll).
    static var rimModeLevel: Float { 0.42 }
    static var rimClickLevel: Float { 0.36 }

    /// The cowbell. Struck metal rings in modes far from a harmonic series; here those of a free
    /// circular plate (Chladni's figures (2,0), (0,1), (3,0) and (1,1)), about 1, 1.73, 2.33 and
    /// 3.91 times the lowest, at 560 Hz, the two lowest loudest. Each is a two-pole resonator
    /// struck once from 0, the higher ones dying sooner, over a 1 ms click of band noise at
    /// 4 kHz where the stick meets the metal. The hit's envelope falls by a factor of e in 120 ms.
    static var cowbellHz: Float { 560 }
    static var cowbellSeconds: Float { 0.12 }
    static var cowbellRatios: SIMD8<Float> { SIMD8(1, 1.73, 2.33, 3.91, 0, 0, 0, 0) }
    static var cowbellLevels: SIMD8<Float> { SIMD8(1, 0.8, 0.35, 0.2, 0, 0, 0, 0) }
    static var cowbellClickHz: Float { 4_000 }
    static var cowbellClickSeconds: Float { 0.001 }
    static var cowbellModeLevel: Float { 0.3 }
    static var cowbellClickLevel: Float { 0.3 }

    /// The clave. A hardwood bar struck by another rings in the bending modes of a bar free at
    /// both ends, as the rim's stick does (1, 2.756 and 5.404 times the lowest), at 2.5 kHz and
    /// almost only in its lowest, with a 0.5 ms click of band noise at 5 kHz. The hit's envelope
    /// falls by a factor of e in 60 ms.
    static var claveHz: Float { 2_500 }
    static var claveSeconds: Float { 0.06 }
    static var claveRatios: SIMD8<Float> { rimRatios }
    static var claveLevels: SIMD8<Float> { SIMD8(1, 0.2, 0.08, 0, 0, 0, 0, 0) }
    static var claveClickHz: Float { 5_000 }
    static var claveClickSeconds: Float { 0.0005 }
    static var claveModeLevel: Float { 0.5 }
    static var claveClickLevel: Float { 0.2 }

    /// The ride. A cymbal's wash is a dense crowd of inharmonic partials; here it is the hats'
    /// six square waves at their inharmonic ratios through a bandpass at 5 kHz, as analog drum
    /// machines make their cymbals. The squares' edges meet in the filter as spikes about three
    /// times the wash's own level, so a tanh rounds them before the level is set. Over it the
    /// ping where the stick meets the plate: four modes of a free circular plate (the cowbell's
    /// ratios) from 1.18 kHz, struck once and gone in about a third of the wash's time. The hit's
    /// envelope falls by a factor of e in 1.2 s. At these levels a single hit peaks at 0.61 and a
    /// roll of hits 50 ms apart at the longest decay at 0.89, at every whole tune at 44.1, 48 and
    /// 96 kHz (200 hits, measured); the next hit lands on the last one's tail, so a roll is the
    /// louder of the two.
    static var rideHz: Float { 1_180 }
    static var rideSeconds: Float { 1.2 }
    static var rideWashHz: Float { 5_000 }
    static var rideRatios: SIMD8<Float> { cowbellRatios }
    static var rideLevels: SIMD8<Float> { SIMD8(1, 0.6, 0.45, 0.3, 0, 0, 0, 0) }
    static var rideWashLevel: Float { 0.55 }
    static var ridePingLevel: Float { 0.12 }

    /// A piece played by struck modes, the rim, the cowbell and the clave, and the ride's ping:
    /// its modes (the lanes past `count` stay silent), how long the lowest rings against the
    /// hit's envelope (`ring`) and how much sooner each higher one dies (`spread`), the modes'
    /// level, and the click's length and level. Nil for every other piece.
    struct Struck {
        let ratios: SIMD8<Float>
        let levels: SIMD8<Float>
        let count: Int
        let ring: Float
        let spread: Float
        let level: Float
        let clickSeconds: Float
        let clickLevel: Float
    }

    static func struck(_ piece: DrumKit.Piece) -> Struck? {
        switch piece {
        case .rim:
            Struck(ratios: rimRatios, levels: rimLevels, count: 3, ring: 1.2, spread: 1.5, level: rimModeLevel,
                   clickSeconds: rimClickSeconds, clickLevel: rimClickLevel)
        case .cowbell:
            Struck(ratios: cowbellRatios, levels: cowbellLevels, count: 4, ring: 2, spread: 1.2, level: cowbellModeLevel,
                   clickSeconds: cowbellClickSeconds, clickLevel: cowbellClickLevel)
        case .clave:
            Struck(ratios: claveRatios, levels: claveLevels, count: 3, ring: 1, spread: 2, level: claveModeLevel,
                   clickSeconds: claveClickSeconds, clickLevel: claveClickLevel)
        case .ride:
            // No click: the wash starts at once.
            Struck(ratios: rideRatios, levels: rideLevels, count: 4, ring: 0.3, spread: 1, level: ridePingLevel,
                   clickSeconds: 0, clickLevel: 0)
        default:
            nil
        }
    }

    /// The punch kick. Its pitch falls in two stages, each an exponential on top of the kit's
    /// kick frequency and each scaled by the glide: the dive of the body, 90 Hz falling by a
    /// factor of e in 60 ms, and the knock above it, 400 Hz gone in 6 ms. With the glide at 1 a
    /// hit starts near 540 Hz, is at 126 Hz after 20 ms and at 81 Hz after 60 ms.
    static var punchDiveHz: Float { 90 }
    static var punchDiveSeconds: Float { 0.06 }
    static var punchKnockHz: Float { 400 }
    static var punchKnockSeconds: Float { 0.006 }
    /// How hard the punch kick's sine is pushed into its curve at the top of a hit, and the factor
    /// that puts the loudest sample back at 1: the drive over tanh(drive). The push falls with the
    /// hit, so the curve bends the first cycles and leaves the tail alone; the tail is that factor
    /// louder than the sine kick's, which is the weight of this model. The factor is rounded
    /// down, so the loudest sample stays at or under 1.
    static var punchDrive: Float { 1.2 }
    static var punchLevel: Float { 1.439_44 }

    /// The shell snare. The head has two modes, the kit's snare frequency and the circular
    /// membrane's second mode above it (1.593), half as loud. Both start a quarter higher and
    /// fall back by a factor of e in 15 ms, as a skin does that was struck hard. Each part has
    /// its length as a share of the piece's own: the low mode 0.7, the upper 0.4, the snap of
    /// band noise 0.25; the wires, noise above 3 kHz that comes in over a millisecond, last the
    /// whole of it.
    static var shellBend: Float { 0.25 }
    static var shellBendSeconds: Float { 0.015 }
    static var shellUpperRatio: Float { 1.593 }
    static var shellUpperLevel: Float { 0.5 }
    static var shellLowShare: Float { 0.7 }
    static var shellUpperShare: Float { 0.4 }
    static var shellSnapShare: Float { 0.25 }
    static var shellWireHz: Float { 3_000 }
    static var shellWireSeconds: Float { 0.001 }
    /// How loud the head, the snap and the wires are in the hit: together as loud as the noise
    /// snare at 48 kHz, and in a roll of hits 50 ms apart at decay 1 under full level at any tune.
    /// Faster rolls or a longer decay can put single hits a little over 1, as they do the noise
    /// snare's.
    static var shellHeadLevel: Float { 0.385 }
    static var shellSnapLevel: Float { 0.49 }
    static var shellWireLevel: Float { 0.21 }

    /// The fall per sample that, on top of `amp` falling in `seconds`, makes a part last `share`
    /// of that time.
    private static func shareFall(_ share: Float, seconds: Float, sampleRate: Float) -> Float {
        coefficient(seconds: seconds * share / (1 - share), sampleRate: sampleRate)
    }

    mutating func trigger(velocity: UInt8) {
        carry = isActive ? lastOutput : 0
        let v = Float(velocity) / 127
        // The level factor 1 leaves the gain exactly as it always was.
        gain = sound.level == 1 ? v * v : v * v * sound.level
        ratio = sound.tune == 0 ? 1 : exp2f(sound.tune / 12)
        playsPunch = punch && piece == .kick
        playsShell = shell && piece == .snare
        playsMetal = metal && (piece == .closedHat || piece == .openHat)
        playsModal = modal && (piece == .lowTom || piece == .highTom || piece == .midTom)
        amp = 1
        let seconds = sound.decay == 1 ? decaySeconds : decaySeconds * sound.decay
        ampDecay = Self.coefficient(seconds: seconds, sampleRate: sampleRate)
        sweep = piece == .kick && glide != 1 ? sweepHz * glide : sweepHz
        sweepDecay = Self.coefficient(seconds: piece == .kick ? 0.03 : 0.05, sampleRate: sampleRate)
        if playsPunch {
            sweep = Self.punchDiveHz * glide
            sweepDecay = Self.coefficient(seconds: Self.punchDiveSeconds, sampleRate: sampleRate)
            knock = Self.punchKnockHz * glide
            knockDecay = Self.coefficient(seconds: Self.punchKnockSeconds, sampleRate: sampleRate)
        }
        if playsShell {
            // Here the sweep is a share of the frequency, not hertz.
            sweep = Self.shellBend
            sweepDecay = Self.coefficient(seconds: Self.shellBendSeconds, sampleRate: sampleRate)
            upperPhase = 0
            lowLeft = 1
            upperLeft = 1
            snapLeft = 1
            lowFall = Self.shareFall(Self.shellLowShare, seconds: seconds, sampleRate: sampleRate)
            upperFall = Self.shareFall(Self.shellUpperShare, seconds: seconds, sampleRate: sampleRate)
            snapFall = Self.shareFall(Self.shellSnapShare, seconds: seconds, sampleRate: sampleRate)
            wireRise = 0
            wireStep = 1 - Self.coefficient(seconds: Self.shellWireSeconds, sampleRate: sampleRate)
            wireLow = 0
            wirePole = 1 - expf(-2 * Float.pi * Swift.min(Self.shellWireHz * ratio, 0.45 * sampleRate) / sampleRate)
        }
        phase = 0
        elapsed = 0
        filter.reset()
        // A tuned noise piece moves its filter; the default cutoff is the one `init` set.
        if ratio != 1, let cutoff = noiseCutoff {
            filter.setCutoff(Swift.min(cutoff * ratio, 0.45 * sampleRate))
        } else if let cutoff = noiseCutoff {
            filter.setCutoff(cutoff)
        }
        if playsMetal || piece == .ride {
            // Spread starts, the same on every hit: six squares that all start high would sum to
            // one spike on the first sample.
            squarePhase = Self.metalStart
            squareStep = Self.metalHz * (ratio / sampleRate)
        }
        if let struck = Self.struck(piece) {
            // The piece's modes, struck once from 0 like the modal toms', so they start without a
            // step and the first sample holds only the click's noise; the lanes above them stay
            // silent.
            let base = baseHz * ratio
            for k in 0..<8 {
                guard k < struck.count else {
                    modeA1[k] = 0
                    modeA2[k] = 0
                    modeY1[k] = 0
                    modeY2[k] = 0
                    continue
                }
                let hz = Swift.min(base * struck.ratios[k], 0.45 * sampleRate)
                let w = 2 * Float.pi * hz / sampleRate
                let r = Self.coefficient(seconds: seconds * struck.ring / (1 + struck.spread * Float(k)), sampleRate: sampleRate)
                modeA1[k] = 2 * r * cosf(w)
                modeA2[k] = -r * r
                modeY1[k] = struck.levels[k] * sinf(w)
                modeY2[k] = 0
            }
            modeLevel = struck.level
            clickLevel = struck.clickLevel
            clickFrames = Swift.max(1, Int(struck.clickSeconds * sampleRate))
        }
        if playsModal {
            // Each mode a two-pole resonator, struck once: it rings sin(ωn)·rⁿ from 0, so the hit
            // starts without a step. The higher modes die sooner, as a skin's do.
            let base = baseHz * ratio
            for k in 0..<6 {
                let hz = Swift.min(base * Self.membraneRatios[k], 0.45 * sampleRate)
                let w = 2 * Float.pi * hz / sampleRate
                let r = Self.coefficient(seconds: seconds * 1.5 / (1 + 0.8 * Float(k)), sampleRate: sampleRate)
                modeA1[k] = 2 * r * cosf(w)
                modeA2[k] = -r * r
                modeY1[k] = Self.membraneLevels[k] * sinf(w)
                modeY2[k] = 0
            }
        }
        isActive = true
    }

    /// The filter cutoff of a piece that filters noise; nil for the tonal ones.
    private var noiseCutoff: Float? {
        switch piece {
        case .snare: 1_800
        case .clap: 1_200
        case .closedHat, .openHat: 7_000
        case .crash: 5_000
        case .rim: Self.rimClickHz
        case .cowbell: Self.cowbellClickHz
        case .clave: Self.claveClickHz
        case .ride: Self.rideWashHz
        case .kick, .lowTom, .highTom, .midTom: nil
        }
    }

    /// A fast fade instead of a hard stop, so the choke never clicks.
    mutating func choke() {
        guard isActive else { return }
        ampDecay = Self.coefficient(seconds: 0.004, sampleRate: sampleRate)
    }

    mutating func silence() {
        isActive = false
        amp = 0
        carry = 0
        lastOutput = 0
        filter.reset()
    }

    mutating func render(into buffer: UnsafeMutableBufferPointer<Float>) {
        let twoPi = 2 * Float.pi
        let clapGap = Int(0.010 * sampleRate)
        for i in buffer.indices {
            var sample: Float
            switch piece {
            case .lowTom where playsModal, .highTom where playsModal, .midTom where playsModal:
                // y[n] plays, then the resonators step on: the first sample is y[0] = 0.
                sample = 0.7 * modeY2.sum()
                let y = modeA1 * modeY1 + modeA2 * modeY2
                modeY2 = modeY1
                modeY1 = y
            case .kick where playsPunch:
                phase += (baseHz + sweep + knock) * ratio / sampleRate
                if phase >= 1 { phase -= 1 }
                // The voice is silenced before `amp` falls under its floor, so the push is never 0.
                let push = Self.punchDrive * amp
                sample = Self.punchLevel * tanhf(push * sinf(twoPi * phase)) / push
                sweep *= sweepDecay
                if sweep < 1e-20 { sweep = 0 }
                knock *= knockDecay
                if knock < 1e-20 { knock = 0 }
            case .snare where playsShell:
                let hz = baseHz * ratio * (1 + sweep)
                phase += hz / sampleRate
                if phase >= 1 { phase -= 1 }
                upperPhase += hz * Self.shellUpperRatio / sampleRate
                if upperPhase >= 1 { upperPhase -= 1 }
                let white = nextNoise()
                wireLow += wirePole * (white - wireLow)
                wireRise += wireStep * (1 - wireRise)
                let head = sinf(twoPi * phase) * lowLeft + Self.shellUpperLevel * sinf(twoPi * upperPhase) * upperLeft
                let snap = filter.process(white) * snapLeft
                let wires = (white - wireLow) * wireRise
                sample = Self.shellHeadLevel * head + Self.shellSnapLevel * snap + Self.shellWireLevel * wires
                sweep *= sweepDecay
                if sweep < 1e-20 { sweep = 0 }
                lowLeft *= lowFall
                upperLeft *= upperFall
                snapLeft *= snapFall
            case .kick, .lowTom, .highTom, .midTom:
                let hz = ratio == 1 ? baseHz + sweep : (baseHz + sweep) * ratio
                phase += hz / sampleRate
                if phase >= 1 { phase -= 1 }
                sample = sinf(twoPi * phase)
                sweep *= sweepDecay
                if piece == .kick, elapsed < Int(0.002 * sampleRate) {
                    sample += 0.3 * nextNoise()
                }
            case .snare:
                phase += (ratio == 1 ? baseHz : baseHz * ratio) / sampleRate
                if phase >= 1 { phase -= 1 }
                let tone = sinf(twoPi * phase) * amp
                sample = 0.4 * tone + 0.8 * filter.process(nextNoise())
            case .clap:
                // Three quick bursts, then the tail: the hand-clap shape.
                let burst = elapsed < 3 * clapGap ? Float(1) - Float(elapsed % Swift.max(1, clapGap)) / Float(Swift.max(1, clapGap)) : 0
                sample = filter.process(nextNoise()) * Swift.max(burst, elapsed >= 3 * clapGap ? 1 : 0)
            case .rim, .cowbell, .clave:
                // y[n] plays, then the resonators step on: the first sample is y[0] = 0. The
                // click falls from full to nothing over its length.
                sample = modeLevel * modeY2.sum()
                let y = modeA1 * modeY1 + modeA2 * modeY2
                modeY2 = modeY1
                modeY1 = y
                if elapsed < clickFrames {
                    let fall = 1 - Float(elapsed) / Float(clickFrames)
                    sample += clickLevel * fall * filter.process(nextNoise())
                }
            case .ride:
                // The wash, then the ping's resonators step on as the struck pieces' do.
                squarePhase += squareStep
                squarePhase -= squarePhase.rounded(.down)
                let squares = SIMD8<Float>(repeating: 1).replacing(with: -1, where: squarePhase .>= 0.5)
                var sum: Float = 0
                for k in 0..<6 { sum += squares[k] }
                sample = Self.rideWashLevel * tanhf(filter.process(sum)) + modeLevel * modeY2.sum()
                let y = modeA1 * modeY1 + modeA2 * modeY2
                modeY2 = modeY1
                modeY1 = y
            case .closedHat where playsMetal, .openHat where playsMetal:
                squarePhase += squareStep
                squarePhase -= squarePhase.rounded(.down)
                let squares = SIMD8<Float>(repeating: 1).replacing(with: -1, where: squarePhase .>= 0.5)
                var sum: Float = 0
                for k in 0..<6 { sum += squares[k] }
                sample = 0.7 * filter.process(sum)
            case .closedHat, .openHat, .crash:
                sample = filter.process(nextNoise())
            }
            let output = sample * amp * gain * 0.8 + carry
            buffer[i] += output
            lastOutput = output
            carry *= carryDecay
            amp *= ampDecay
            elapsed &+= 1
            if amp < Self.floor {
                silence()
                return
            }
        }
    }

    private mutating func nextNoise() -> Float {
        noise ^= noise << 13
        noise ^= noise >> 17
        noise ^= noise << 5
        return Float(noise) / Float(UInt32.max) * 2 - 1
    }

    static func coefficient(seconds: Float, sampleRate: Float) -> Float {
        guard seconds > 0, sampleRate > 0 else { return 0 }
        return expf(-1 / (seconds * sampleRate))
    }
}
