import EchoelCore
import EchoelDSP
import Foundation
import Synchronization

/// One parameter of a standard effect, as its Audio Unit publishes it.
public struct EffectParameter: Sendable, Equatable {
    /// `choice`: the value is the index of one of `choices`, which have names (a harmony interval,
    /// a scale) — a menu, never a number.
    public enum Unit: Sendable { case seconds, hertz, decibels, ratio, amount, boolean, choice }

    public let address: Int
    public let identifier: String
    public let title: String
    public let range: ClosedRange<Float>
    public let defaultValue: Float
    public let unit: Unit
    /// The names of a `choice` parameter's values, index 0 first; empty for every other unit.
    public let choices: [String]
    public var isLoudnessValue: Bool { identifier == "linkedTarget" || identifier == "linkedReference" }

    /// Whether the parameter keeps time with the song: a delay's time and a modulation rate (chorus,
    /// phaser, flanger, tremolo). While times read as note values, a moved control lands on note
    /// values at the song's tempo.
    public var isRhythmic: Bool {
        (unit == .seconds && identifier == "time") || (unit == .hertz && identifier == "rate")
    }

    /// The name of the choice at `value`, for a `choice` parameter.
    public func choice(at value: Float) -> String? {
        guard unit == .choice, value.isFinite else { return nil }
        let index = Int(Swift.min(Swift.max(value.rounded(), 0), Float(Swift.max(choices.count - 1, 0))))
        return choices.indices.contains(index) ? choices[index] : nil
    }
}

/// A standard effect's processor with its parameters held in atomics: any thread may set a
/// parameter, the render thread picks the whole set up at the start of the next block. Nothing
/// on the render path locks or allocates.
///
/// A number the sound already plays glides to a new value over about 10 ms, set again every 32
/// frames, instead of stepping in one sample: a turned value field, a MIDI knob, an automation
/// step or a route threw the EQ's high shelf from −18 to +18 dB in one sample — a step of nearly
/// twice the level — and the chorus' depth, the tape's wow and the limiter's ceiling as hard
/// (click hunt, 2026-11-01). Named choices and switches still change at once, and so does every
/// value set before the first block, so an effect loads as its song stores it.
public final class EffectKernel: @unchecked Sendable {
    public let effect: StandardEffect
    public let sampleRate: Double
    public let parameters: [EffectParameter]
    private let values: UnsafeMutablePointer<Atomic<UInt32>>
    /// Counts writes so the render thread knows to pick the set up. 64 bits and a wrapping add:
    /// a 32-bit checked add trapped the render thread after 2^32 writes — about two weeks of
    /// automation on ten parameters, an installation's run (audit 2026-10-23).
    private let revision = Atomic<UInt64>(0)
    private var applied: UInt64 = .max
    private let reductionBits = Atomic<UInt32>(0)
    private let peakMeter: EQPeakMeter?
    /// The envelope follower's level (`Float` bits), written by the render thread after each block.
    private let levelBits = Atomic<UInt32>(0)
    /// The song's key (`SongKey.packed`), which the harmonizer's key-following styles sing in. Any
    /// thread writes it (`follow(key:)`); the render thread picks it up with the parameters. Until
    /// a host tells it — another app has no song key — it is C, with no scale: major on C.
    private let keyBits = Atomic<UInt64>(0)
    /// The song's tempo in BPM as a `Float` bit pattern, which Squish's echo grid counts in. Any
    /// thread writes it (`follow(tempo:)`); the render thread reads it at each block. 120 until told.
    private let tempoBits = Atomic<UInt32>(Float(120).bitPattern)
    /// Render thread: the values the sound plays now, gliding toward the ones set.
    private let playing: UnsafeMutablePointer<Float>
    /// Per parameter: whether it glides (a number) or changes at once (a choice, a switch), and how
    /// close to its value it counts as there.
    private let glides: UnsafeMutablePointer<Bool>
    private let arrived: UnsafeMutablePointer<Float>
    /// Render thread, per parameter: a host's ramp (`rampParameter`) — the frames it still runs, the
    /// step per frame and the value it ends on. A ramp whose end is no longer the set value (a newer
    /// value came) gives way to the ordinary glide.
    private let rampLeft: UnsafeMutablePointer<Int>
    private let rampStep: UnsafeMutablePointer<Float>
    private let rampEnd: UnsafeMutablePointer<Float>
    /// The shortest ramp the kernel runs, in frames: one glide's time constant. A host's shorter
    /// ramp — the engine's automation sends one every 32 frames — is stretched to it, so a step
    /// in a lane still glides as the click hunt asked instead of jumping in 32 frames.
    private let shortestRamp: Int
    private var isGliding = false
    private var hasProcessed = false
    /// Frames between two settings while a value glides: 0.67 ms at 48 kHz.
    static let glideFrames = 32
    /// The glide's time constant.
    static let glideSeconds: Float = 0.01

    private var equalizer: ParametricEQ
    private var compressor: Compressor
    private let delay: StereoDelay?
    private let reverb: Reverb?
    private let chorus: Chorus?
    private let phaser: Phaser?
    private let flanger: Flanger?
    private let limiter: Limiter?
    private let saturation: Saturation?
    private let tremolo: Tremolo?
    private let bitcrusher: Bitcrusher?
    private let tape: Tape?
    private let stereoWidth: StereoWidth?
    private let ringModulator: RingModulator?
    private let frequencyShifter: FrequencyShifter?
    private let pitchCorrector: PitchCorrector?
    private let harmonizer: Harmonizer?
    private let granulator: Granulator?
    private let formantFilter: FormantFilter?
    private let transientDesigner: TransientDesigner?
    private let midSide: MidSide?
    private let multibandLimiter: MultibandLimiter?
    private let multiband: MultibandCompressor?
    private let dynamicEQ: DynamicEQ?
    private let multibandClipper: MultibandClipper?
    private let deEsser: DeEsser?
    private let squish: Squish?
    /// Internal, not private: the preset tests read the settings the kernel gave it.
    let deepmaster: Deepmaster?
    private let duck: Duck?
    private let envelopeFollower: EnvelopeFollower?
    private let harmonics: Harmonics?
    private let whirltool: Whirltool?
    private let tubeStage: TubeStage?
    private var busCompressor: BusCompressor?
    private let tubeEQ: TubeEQ?
    private let valveCompressor: ValveCompressor?
    private let consoleChannel: ConsoleChannel?
    private let liveEQ: LiveEQ?
    /// Render thread: where the host said its song is before this block, until the block has
    /// taken it (`follow(beat:tempo:isPlaying:)`, for Whirltool).
    private var hostTold = false
    private var hostBeat = 0.0
    private var hostPlaying = true
    /// The beat the host told last while it played; not a number before it tells one and after
    /// any call while it is stopped.
    private var heardBeat = Double.nan
    /// The frames of the block `process` was called with, which a glide renders in pieces.
    private var blockFrames = 0
    /// Render thread only: the key for the next `process` call (`hear`), and where in that call's
    /// block the piece being rendered starts, so a glide's pieces read the key at their own frames.
    private var keyLeft: UnsafePointer<Float>?
    private var keyRight: UnsafePointer<Float>?
    private var pieceStart = 0
    /// The correction's targets, worked out once here so a change of key on the render thread
    /// only looks them up: each scale's pitch classes above C, and each tone system's cents for
    /// every root (`tuning × 12 + root`).
    private let scaleMasks: [UInt16]
    private let toneSystemCents: [SIMD16<Float>]

    /// `values` carries settings over from a kernel at another rate; missing ones take defaults.
    public init(effect: StandardEffect, sampleRate: Double, values from: [Float] = []) {
        self.effect = effect
        self.sampleRate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 48_000
        shortestRamp = Swift.max(1, Int((Double(Self.glideSeconds) * self.sampleRate).rounded()))
        parameters = Self.parameters(for: effect)
        values = .allocate(capacity: parameters.count)
        playing = .allocate(capacity: parameters.count)
        glides = .allocate(capacity: parameters.count)
        arrived = .allocate(capacity: parameters.count)
        rampLeft = .allocate(capacity: parameters.count)
        rampLeft.initialize(repeating: 0, count: parameters.count)
        rampStep = .allocate(capacity: parameters.count)
        rampStep.initialize(repeating: 0, count: parameters.count)
        rampEnd = .allocate(capacity: parameters.count)
        rampEnd.initialize(repeating: 0, count: parameters.count)
        for (index, parameter) in parameters.enumerated() {
            let value = index < from.count && from[index].isFinite ? from[index] : parameter.defaultValue
            (values + index).initialize(to: Atomic(Self.clamp(value, parameter).bitPattern))
            (playing + index).initialize(to: Self.clamp(value, parameter))
            (glides + index).initialize(to: Self.glidesHere(effect, parameter))
            (arrived + index).initialize(to: (parameter.range.upperBound - parameter.range.lowerBound) * 1e-5)
        }
        equalizer = ParametricEQ(sampleRate: self.sampleRate)
        compressor = Compressor(sampleRate: self.sampleRate)
        delay = effect == .delay ? StereoDelay(sampleRate: self.sampleRate) : nil
        reverb = effect == .reverb ? Reverb(sampleRate: self.sampleRate) : nil
        chorus = effect == .chorus ? Chorus(sampleRate: self.sampleRate) : nil
        phaser = effect == .phaser ? Phaser(sampleRate: self.sampleRate) : nil
        flanger = effect == .flanger ? Flanger(sampleRate: self.sampleRate) : nil
        limiter = effect == .limiter ? Limiter(sampleRate: self.sampleRate) : nil
        saturation = effect == .saturation ? Saturation(sampleRate: self.sampleRate) : nil
        tremolo = effect == .tremolo ? Tremolo(sampleRate: self.sampleRate) : nil
        bitcrusher = effect == .bitcrusher ? Bitcrusher(sampleRate: self.sampleRate) : nil
        tape = effect == .tape ? Tape(sampleRate: self.sampleRate) : nil
        stereoWidth = effect == .stereoWidth ? StereoWidth(sampleRate: self.sampleRate) : nil
        ringModulator = effect == .ringModulator ? RingModulator(sampleRate: self.sampleRate) : nil
        frequencyShifter = effect == .frequencyShifter ? FrequencyShifter(sampleRate: self.sampleRate) : nil
        pitchCorrector = effect == .pitchCorrection ? PitchCorrector(sampleRate: self.sampleRate) : nil
        harmonizer = effect == .harmonizer ? Harmonizer(sampleRate: self.sampleRate) : nil
        granulator = effect == .granular || effect == .granularFreeze ? Granulator(sampleRate: self.sampleRate) : nil
        formantFilter = effect == .formantFilter ? FormantFilter(sampleRate: self.sampleRate) : nil
        transientDesigner = effect == .transientDesigner ? TransientDesigner(sampleRate: self.sampleRate) : nil
        midSide = effect == .midSide ? MidSide(sampleRate: self.sampleRate) : nil
        multibandLimiter = effect == .multibandLimiter ? MultibandLimiter(sampleRate: self.sampleRate) : nil
        multiband = effect == .multibandCompressor ? MultibandCompressor(sampleRate: self.sampleRate) : nil
        dynamicEQ = effect == .dynamicEQ ? DynamicEQ(sampleRate: self.sampleRate) : nil
        multibandClipper = effect == .multibandClipper ? MultibandClipper(sampleRate: self.sampleRate) : nil
        deEsser = effect == .deEsser ? DeEsser(sampleRate: self.sampleRate) : nil
        squish = effect == .squish ? Squish(sampleRate: self.sampleRate) : nil
        deepmaster = effect == .deepmaster || effect == .deepmasterLive
            ? Deepmaster(sampleRate: self.sampleRate, live: effect == .deepmasterLive) : nil
        duck = effect == .duck ? Duck(sampleRate: self.sampleRate) : nil
        envelopeFollower = effect == .envelopeFollower ? EnvelopeFollower(sampleRate: self.sampleRate) : nil
        harmonics = effect == .harmonics ? Harmonics(sampleRate: self.sampleRate) : nil
        whirltool = effect == .whirltool ? Whirltool(sampleRate: self.sampleRate) : nil
        tubeStage = effect == .tubeStage ? TubeStage(sampleRate: self.sampleRate) : nil
        liveEQ = effect == .liveEQ ? LiveEQ(sampleRate: self.sampleRate) : nil
        busCompressor = effect == .busCompressor ? BusCompressor(sampleRate: self.sampleRate) : nil
        tubeEQ = effect == .tubeEQ ? TubeEQ(sampleRate: self.sampleRate) : nil
        valveCompressor = effect == .valveCompressor ? ValveCompressor(sampleRate: self.sampleRate) : nil
        consoleChannel = effect == .consoleChannel ? ConsoleChannel(sampleRate: self.sampleRate) : nil
        scaleMasks = effect == .pitchCorrection || effect == .harmonizer
            ? Scale.allCases.map { PitchCorrector.Settings.mask(root: 0, steps: $0.intervals) } : []
        toneSystemCents = effect == .pitchCorrection ? Self.toneSystemCents() : []
        let delayFrames = deepmaster?.latency ?? tubeEQ?.latencySamples ?? consoleChannel?.latencySamples ?? 0
        peakMeter = effect.supportsEQPeaks ? EQPeakMeter(delay: delayFrames, sampleRate: self.sampleRate) : nil
        applySettings()
    }

    deinit {
        values.deinitialize(count: parameters.count)
        values.deallocate()
        playing.deallocate()
        glides.deallocate()
        arrived.deallocate()
        rampLeft.deallocate()
        rampStep.deallocate()
        rampEnd.deallocate()
    }

    /// Whether the kernel glides `parameter`: every number, but not a named choice or a switch,
    /// and not the delay's time — the delay glides its read position itself, sample by sample, as
    /// a tape's would (`StereoDelay`), and a second glide on top bent that sweep into a step.
    private static func glidesHere(_ effect: StandardEffect, _ parameter: EffectParameter) -> Bool {
        guard parameter.unit != .choice, parameter.unit != .boolean else { return false }
        // The linked limiter already glides its signed gain every sample; do not glide calibration fields independently.
        if parameter.identifier.hasPrefix("linked") { return false }
        return !(effect == .delay && parameter.identifier == "time")
    }

    /// Whether `rampParameter` runs a host's ramp of `address` over its frames — what an Audio Unit
    /// tells a host with `.flag_CanRamp`. Exactly the parameters the kernel glides: every number,
    /// never a named choice or a switch, and not the delay's time, which glides itself. A host
    /// ramps the others by sending values.
    public static func canRamp(_ effect: StandardEffect, _ address: Int) -> Bool {
        let list = parameters(for: effect)
        guard address >= 0, address < list.count else { return false }
        return glidesHere(effect, list[address])
    }

    private static func clamp(_ value: Float, _ parameter: EffectParameter) -> Float {
        guard value.isFinite else { return parameter.defaultValue }
        return Swift.min(Swift.max(value, parameter.range.lowerBound), parameter.range.upperBound)
    }

    /// Any thread. An unknown address is ignored.
    public func setParameter(_ address: Int, _ value: Float) {
        guard address >= 0, address < parameters.count else { return }
        values[address].store(Self.clamp(value, parameters[address]).bitPattern, ordering: .relaxed)
        revision.wrappingAdd(1, ordering: .releasing)
    }

    public func parameter(_ address: Int) -> Float {
        guard address >= 0, address < parameters.count else { return 0 }
        return Float(bitPattern: values[address].load(ordering: .relaxed))
    }

    /// Render thread, between two `process` calls: a host's parameter ramp — `address` moves in a
    /// straight line from where the sound stands to `value` over the next `frames` frames (at least
    /// `glideSeconds`), set again every `glideFrames`. Where the kernel does not glide (`canRamp`
    /// false), before the first block and for a ramp of no frames, it is `setParameter`: a choice
    /// or a switch changes at once, a number glides as for any new value.
    public func rampParameter(_ address: Int, to value: Float, frames: Int) {
        guard address >= 0, address < parameters.count else { return }
        let end = Self.clamp(value, parameters[address])
        setParameter(address, end)
        rampLeft[address] = 0
        guard frames > 0, hasProcessed, glides[address], playing[address] != end else { return }
        guard (end - playing[address]).isFinite else { return }
        let length = Swift.max(frames, shortestRamp)
        rampLeft[address] = length
        rampStep[address] = (end - playing[address]) / Float(length)
        rampEnd[address] = end
    }

    /// What the sound plays now for `address` (the set value, or where a glide or a ramp has got
    /// to). Render thread, or a test between two blocks.
    func playingValue(_ address: Int) -> Float {
        address >= 0 && address < parameters.count ? playing[address] : 0
    }

    /// Any thread, the render thread included (the engine hands every insert the snapshot's key at
    /// each chunk): the song's key. Only a change reaches the sound, at the start of the next block.
    public func follow(key: SongKey) {
        let packed = key.packed
        guard keyBits.load(ordering: .relaxed) != packed else { return }
        keyBits.store(packed, ordering: .relaxed)
        revision.wrappingAdd(1, ordering: .releasing)
    }

    /// Any thread, the render thread included: the song's tempo in BPM. A value that is not a
    /// positive number is ignored.
    public func follow(tempo: Double) {
        guard tempo.isFinite, tempo > 0 else { return }
        tempoBits.store(Float(tempo).bitPattern, ordering: .relaxed)
    }

    /// The tempo the effect counts in now, in BPM.
    public var tempo: Double { Double(Float(bitPattern: tempoBits.load(ordering: .relaxed))) }

    /// Whether the effect counts in the song's tempo (Squish's echo), so a host asks for the
    /// tempo only where it changes the sound.
    public var followsTempo: Bool { squish != nil }

    /// The key the effect plays in now.
    public var key: SongKey { receivedKey ?? SongKey() }

    /// Nil until the host supplies a key. Zero cannot encode a valid concert pitch.
    public var receivedKey: SongKey? {
        let bits = keyBits.load(ordering: .relaxed)
        return bits == 0 ? nil : SongKey(packed: bits)
    }

    /// The envelope follower's level after the last block, 0 … 1, for the engine to move other
    /// values with; nil for every other effect. Any thread reads it.
    public var followerLevel: Double? {
        guard effect == .envelopeFollower else { return nil }
        return Double(Float(bitPattern: levelBits.load(ordering: .relaxed)))
    }

    /// Whether the effect keeps time with the host's beat (`follow(beat:tempo:isPlaying:)`): the
    /// Duck and Whirltool. A unit asks its host where the song is only for such an effect.
    public var keepsTime: Bool { effect == .duck || effect == .whirltool }

    /// Render thread, before a block: where the host's song is — the beat (in quarter notes) at the
    /// block's first frame, the tempo, and whether the transport moves. Every effect but the Duck
    /// and Whirltool ignores it. Whirltool takes it with the block's first frames: its curve and
    /// its half-speed slices go to the host's place when playback starts or jumps, and its curve
    /// stands while a host that follows the transport is stopped. A host that says it plays while
    /// its beat stands (one with no transport state) tells no place: the curve runs on by
    /// itself, as the Duck's cycle does, until the beat moves again.
    public func follow(beat: Double, tempo: Double, isPlaying: Bool) {
        duck?.follow(beat: beat, tempo: tempo, isPlaying: isPlaying)
        guard whirltool != nil else { return }
        follow(tempo: tempo)
        let stands = isPlaying && beat == heardBeat
        heardBeat = isPlaying ? beat : .nan
        hostBeat = stands ? .nan : beat
        hostPlaying = isPlaying
        hostTold = true
    }

    /// How far the output sits behind the input, in seconds: the pitch correction's delay, the
    /// multiband clipper's oversampling and look-ahead (`MultibandClipper.latencySamples`) and the
    /// tape's line, read 6 ms behind with no dry path (`Tape.baseSeconds`; its wow sways around
    /// that point), Deepmaster's limiter window and oversampling filters (`Deepmaster.latency`),
    /// the tube stage's oversampling filters (`TubeStage.latencySamples`), which the tube EQ's
    /// valve, the valve compressor's and the console channel's stage wait for as well;
    /// 0 for every other effect (the harmonizer's voices lag, its dry sound does not).
    public var latencySeconds: Double {
        switch effect {
        case .pitchCorrection: PitchCorrector.latencySeconds
        case .multibandClipper: Double(MultibandClipper.latencySamples) / sampleRate
        case .tape: Tape.baseSeconds
        case .deepmaster, .deepmasterLive: Double(deepmaster?.latency ?? 0) / sampleRate
        case .tubeStage: Double(TubeStage.latencySamples) / sampleRate
        case .tubeEQ: Double(TubeEQ.latencySamples) / sampleRate
        case .valveCompressor: Double(ValveCompressor.latencySamples) / sampleRate
        case .consoleChannel: Double(ConsoleChannel.latencySamples) / sampleRate
        default: 0
        }
    }

    /// The longest tail a kernel reports: a 2 s delay at feedback 0.95 would ring for minutes, and a
    /// host that waits that long after the input stops has a sound that is long inaudible.
    public static let longestTailSeconds = 30.0
    /// How long Whirltool's chamber rings at most: the cistern returns 0.91 of a pass of up to
    /// 107 ms, so it falls by 60 dB in 73 passes.
    static let whirltoolChamberSeconds = 8.0

    /// How long the output goes on after the input stops, in seconds (what an Audio Unit reports as
    /// its `tailTime`), from the values set now. Any thread: it reads the parameters' atomics and
    /// nothing the render thread owns. The reverb rings for its decay in its mode, plus pre-delay
    /// and one line; the delay repeats until its feedback has fallen by 60 dB; the chorus, flanger
    /// (with its feedback), phaser and tape for their longest line; the granulator as far back as a
    /// grain reads, plus a grain; the pitch correction and the harmonizer their heads' reach; the
    /// multiband clipper and Deepmaster their look-ahead; Harmonics for what its generators ring; the
    /// Tube Stage, the Tube EQ, the Valve Compressor and the Console Channel, behind their
    /// oversampling's wait, until their DC blockers have given back a bent sound's offset. Every
    /// other effect stops with its input: 0. Never more
    /// than `longestTailSeconds`, never negative, never NaN.
    public var tailSeconds: Double {
        func held(_ address: Int) -> Double { Double(parameter(address)) }
        let tail: Double
        switch effect {
        case .reverb:
            tail = Reverb.Settings(size: held(0), decay: held(1), damping: held(2), predelay: held(3), mix: held(4),
                                   mode: Reverb.Settings.Mode(index: held(5))).tailSeconds
        case .delay:
            tail = held(0) * (1 + Self.repeatsUntilSilent(feedback: held(1)))
        case .chorus:
            tail = Chorus.centreSeconds + Chorus.spreadSeconds
        case .flanger:
            tail = (Flanger.centreSeconds + Flanger.spreadSeconds) * (1 + Self.repeatsUntilSilent(feedback: Swift.abs(held(2))))
        case .phaser:
            // No delay line: each pass through the six allpasses is at most about their group delay
            // at the lowest sweep, 1/(π·f) apiece, and the feedback sends it round again.
            let pass = Double(Phaser.stages) / (Double.pi * Phaser.lowestHz)
            tail = pass * (1 + Self.repeatsUntilSilent(feedback: held(2)))
        case .tape:
            tail = Tape.baseSeconds + Tape.wowSeconds + Tape.flutterSeconds
        case .granular, .granularFreeze:
            tail = effect == .granularFreeze && held(7) >= 0.5 ? Self.longestTailSeconds
                : Swift.min(held(3) + held(4), Granulator.memorySeconds) + held(0)
        case .pitchCorrection:
            tail = PitchCorrector.tailSeconds
        case .harmonizer:
            tail = Harmonizer.tailSeconds
        case .multibandLimiter:
            // Ring-down of the fixed 200 Hz crossover.
            tail = 0.05
        case .multibandClipper, .deepmaster, .deepmasterLive:
            tail = latencySeconds
        case .tubeStage:
            tail = latencySeconds + TubeStage.tailSeconds
        case .tubeEQ:
            tail = latencySeconds + TubeEQ.tailSeconds
        case .valveCompressor:
            tail = latencySeconds + ValveCompressor.tailSeconds
        case .consoleChannel:
            tail = latencySeconds + ConsoleChannel.tailSeconds
        case .liveEQ:
            tail = LiveEQ.tailSeconds
        case .harmonics:
            tail = Harmonics.tailSeconds
        case .squish:
            // The room rings for its decay; the echo, on the grid, until its feedback has fallen by 60 dB;
            // the Foundation resonator for Ring, the time it takes to fall by 60 dB, wash or not.
            let grid = [0, 0.25, 0.5, 0.75, 1][Swift.min(Swift.max(Int(held(19).rounded()), 0), 4)]
            let echo = 60 / Swift.max(tempo, 20) * grid * (1 + Self.repeatsUntilSilent(feedback: held(20)))
            let room = held(14) > 0 ? Swift.max(held(15), echo) : 0
            tail = Swift.max(room, held(12) > 0 ? held(11) : 0)
        case .whirltool:
            // A frozen loop and a medium's noise sound on without an input. Otherwise the dotted
            // echo until its feedback has fallen by 60 dB, the chamber (its longest, the cistern,
            // about 8 s) and, at half speed, the two beats a slice plays for; the pitch voices
            // read 90 ms back. Before them the filter rings on at its cutoff, the longer the lower
            // that stands: the curve and the envelope carry it down by their depths at most, and
            // nothing carries it below 20 Hz.
            let frozen = held(22) >= 0.5
            let hisses = held(18).rounded() != 0 && held(20) > 0 && held(27) > 0
            let beat = 60 / Swift.min(Swift.max(tempo, 20), 500)
            let echo = held(13) > 0 ? 0.75 * beat * (1 + Self.repeatsUntilSilent(feedback: held(14))) : 0
            let chamber = held(21) > 0 ? Self.whirltoolChamberSeconds : 0
            let slices = held(17) >= 0.5 ? 2 * beat : 0
            let lowest = Swift.max(20, held(0) * Foundation.pow(2, -(Swift.abs(held(5)) + Swift.abs(held(6)))))
            let ring = Self.ringSeconds(resonance: held(1), hertz: lowest)
            tail = frozen || hisses ? Self.longestTailSeconds
                : Swift.min(0.09 + ring + slices + Swift.max(echo, chamber), Self.longestTailSeconds)
        default:
            tail = 0
        }
        guard tail.isFinite else { return 0 }
        return Swift.min(Swift.max(tail, 0), Self.longestTailSeconds)
    }

    /// How long a two-pole filter of quality `resonance` rings on at `hertz` until it has fallen by
    /// 60 dB. Its ring falls as exp(−π·f·t/Q), so that takes ln(1000)·Q/(π·f) seconds.
    static func ringSeconds(resonance: Double, hertz: Double) -> Double {
        guard resonance.isFinite, hertz.isFinite, resonance > 0, hertz > 0 else { return 0 }
        return 2.198_8 * resonance / hertz
    }

    /// How many times a loop with `feedback` goes round before it has fallen by 60 dB; 0 without
    /// feedback.
    static func repeatsUntilSilent(feedback: Double) -> Double {
        guard feedback.isFinite, feedback > 0 else { return 0 }
        let gain = Swift.min(feedback, 0.999)
        return (Foundation.log(0.001) / Foundation.log(gain)).rounded(.up)
    }

    /// Every value, in address order, to carry into a new kernel.
    public var allValues: [Float] { parameters.indices.map(parameter) }

    /// The compressor's, the multiband's (its deepest band), the limiter's, the de-esser's (its
    /// highs), the Bus Compressor's or the Valve Compressor's (its harder-held cell) gain reduction
    /// in dB (0 or less); 0 for the other effects.
    public var gainReduction: Float { Float(bitPattern: reductionBits.load(ordering: .relaxed)) }

    /// One display per insert. Poll while visible (e.g. 10 Hz), restarting on opening or
    /// resuming from bypass. Nil until fresh frames arrive. Every poll starts a new interval.
    public func readEQPeaks(restarting: Bool = false) -> EQPeakReading? {
        peakMeter?.read(restarting: restarting)
    }

    /// Empties delay lines and tails.
    public func reset() {
        peakMeter?.reset()
        equalizer.reset()
        compressor.reset()
        delay?.reset()
        reverb?.reset()
        chorus?.reset()
        phaser?.reset()
        flanger?.reset()
        limiter?.reset()
        saturation?.reset()
        tremolo?.reset()
        bitcrusher?.reset()
        tape?.reset()
        stereoWidth?.reset()
        ringModulator?.reset()
        frequencyShifter?.reset()
        pitchCorrector?.reset()
        harmonizer?.reset()
        granulator?.reset()
        formantFilter?.reset()
        transientDesigner?.reset()
        midSide?.reset()
        multiband?.reset()
        multibandLimiter?.reset()
        dynamicEQ?.reset()
        multibandClipper?.reset()
        deEsser?.reset()
        squish?.reset()
        deepmaster?.reset()
        duck?.reset()
        envelopeFollower?.reset()
        harmonics?.reset()
        whirltool?.reset()
        tubeStage?.reset()
        busCompressor?.reset()
        tubeEQ?.reset()
        valveCompressor?.reset()
        consoleChannel?.reset()
        liveEQ?.reset()
        if effect == .envelopeFollower { levelBits.store(0, ordering: .relaxed) }
    }

    /// Whether this effect's detector can hear a key in place of its own sound: the compressor and
    /// Squish's compressor.
    public var hearsKey: Bool { effect == .compressor || effect == .squish }

    /// Render thread: the key the detector hears during the NEXT `process` call in place of the
    /// sound itself, two sides of at least that call's frames; nil for none. It holds for that one
    /// call and is let go after it, so a pointer is never read twice. An effect that hears no key
    /// ignores it.
    public func hear(keyLeft: UnsafePointer<Float>?, keyRight: UnsafePointer<Float>?) {
        guard hearsKey else { return }
        self.keyLeft = keyLeft
        self.keyRight = keyRight
    }

    /// Render thread: processes `frames` samples in place.
    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        let input = peakMeter?.begin(left, right, frames: frames)
        defer {
            if let input { peakMeter?.end(input, left, right, frames: frames) }
            keyLeft = nil
            keyRight = nil
        }
        pieceStart = 0
        blockFrames = frames
        let current = revision.load(ordering: .acquiring)
        if current != applied {
            applied = current
            for index in 0..<parameters.count {
                let target = Float(bitPattern: values[index].load(ordering: .relaxed))
                if !hasProcessed || !glides[index] {
                    playing[index] = target
                } else if playing[index] != target {
                    isGliding = true
                }
            }
            if !isGliding { applySettings() }
        }
        hasProcessed = true
        guard isGliding else {
            render(left: left, right: right, frames: frames)
            return
        }
        var done = 0
        while done < frames {
            let piece = Swift.min(Self.glideFrames, frames - done)
            isGliding = glide(frames: piece)
            applySettings()
            pieceStart = done
            render(left: left + done, right: right + done, frames: piece)
            done += piece
        }
    }

    /// Render thread: every gliding value `frames` further toward its set value. Whether one is
    /// still on its way.
    private func glide(frames: Int) -> Bool {
        let pole = expf(-Float(frames) / (Self.glideSeconds * Float(sampleRate)))
        var moving = false
        for index in 0..<parameters.count where glides[index] {
            let target = Float(bitPattern: values[index].load(ordering: .relaxed))
            var now = playing[index]
            if rampLeft[index] > 0 {
                if rampEnd[index] == target {
                    let run = Swift.min(frames, rampLeft[index])
                    rampLeft[index] -= run
                    now = rampLeft[index] == 0 ? target : now + rampStep[index] * Float(run)
                    if !now.isFinite {
                        now = target
                        rampLeft[index] = 0
                    }
                    if rampLeft[index] > 0 { moving = true }
                    playing[index] = now
                    continue
                }
                // A newer value replaced the ramp's end: glide to it as to any other.
                rampLeft[index] = 0
            }
            guard now != target else { continue }
            now = target + (now - target) * pole
            if Swift.abs(now - target) <= arrived[index] || !now.isFinite {
                now = target
            } else {
                moving = true
            }
            playing[index] = now
        }
        return moving
    }

    /// Render thread: the effect itself on `frames` samples, at the values it plays now.
    private func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        switch effect {
        case .equalizer: equalizer.process(left: left, right: right, frames: frames)
        case .compressor:
            if let keyLeft, let keyRight {
                compressor.process(left: left, right: right, keyLeft: keyLeft + pieceStart, keyRight: keyRight + pieceStart,
                                   frames: frames)
            } else {
                compressor.process(left: left, right: right, frames: frames)
            }
            reductionBits.store(compressor.reduction.bitPattern, ordering: .relaxed)
        case .delay: delay?.process(left: left, right: right, frames: frames)
        case .reverb: reverb?.process(left: left, right: right, frames: frames)
        case .chorus: chorus?.process(left: left, right: right, frames: frames)
        case .phaser: phaser?.process(left: left, right: right, frames: frames)
        case .flanger: flanger?.process(left: left, right: right, frames: frames)
        case .limiter:
            guard let limiter else { return }
            limiter.process(left: left, right: right, frames: frames)
            reductionBits.store(limiter.reduction.bitPattern, ordering: .relaxed)
        case .saturation: saturation?.process(left: left, right: right, frames: frames)
        case .tremolo: tremolo?.process(left: left, right: right, frames: frames)
        case .bitcrusher: bitcrusher?.process(left: left, right: right, frames: frames)
        case .tape: tape?.process(left: left, right: right, frames: frames)
        case .stereoWidth: stereoWidth?.process(left: left, right: right, frames: frames)
        case .ringModulator: ringModulator?.process(left: left, right: right, frames: frames)
        case .frequencyShifter: frequencyShifter?.process(left: left, right: right, frames: frames)
        case .pitchCorrection: pitchCorrector?.process(left: left, right: right, frames: frames)
        case .harmonizer: harmonizer?.process(left: left, right: right, frames: frames)
        case .granular, .granularFreeze: granulator?.process(left: left, right: right, frames: frames)
        case .formantFilter: formantFilter?.process(left: left, right: right, frames: frames)
        case .transientDesigner: transientDesigner?.process(left: left, right: right, frames: frames)
        case .midSide: midSide?.process(left: left, right: right, frames: frames)
        case .multibandLimiter:
            multibandLimiter?.process(left: left, right: right, frames: frames)
        case .multibandCompressor:
            guard let multiband else { return }
            multiband.process(left: left, right: right, frames: frames)
            reductionBits.store(multiband.reduction.bitPattern, ordering: .relaxed)
        case .dynamicEQ: dynamicEQ?.process(left: left, right: right, frames: frames)
        case .multibandClipper: multibandClipper?.process(left: left, right: right, frames: frames)
        case .deEsser:
            guard let deEsser else { return }
            deEsser.process(left: left, right: right, frames: frames)
            reductionBits.store(deEsser.reduction.bitPattern, ordering: .relaxed)
        case .squish:
            guard let squish else { return }
            squish.tempo = Double(Float(bitPattern: tempoBits.load(ordering: .relaxed)))
            if let keyLeft, let keyRight {
                squish.process(left: left, right: right, keyLeft: keyLeft + pieceStart, keyRight: keyRight + pieceStart,
                               frames: frames)
            } else {
                squish.process(left: left, right: right, frames: frames)
            }
            reductionBits.store(Float(squish.reduction).bitPattern, ordering: .relaxed)
        case .deepmaster, .deepmasterLive:
            guard let deepmaster else { return }
            deepmaster.process(left: left, right: right, frames: frames)
            reductionBits.store(Float(deepmaster.reduction).bitPattern, ordering: .relaxed)
        case .duck: duck?.process(left: left, right: right, frames: frames)
        case .envelopeFollower:
            guard let envelopeFollower else { return }
            envelopeFollower.process(left: left, right: right, frames: frames)
            levelBits.store(Float(envelopeFollower.level).bitPattern, ordering: .relaxed)
        case .harmonics: harmonics?.process(left: left, right: right, frames: frames)
        case .whirltool:
            guard let whirltool else { return }
            whirltool.tempo = Double(Float(bitPattern: tempoBits.load(ordering: .relaxed)))
            if hostTold {
                hostTold = false
                whirltool.transportRunning = hostPlaying
                // The whole block: the host tells its place once a block, and a glide renders the
                // block in pieces.
                whirltool.followTransport(playing: hostPlaying, beat: hostBeat, frames: blockFrames)
            }
            whirltool.process(left: left, right: right, frames: frames)
        case .tubeStage: tubeStage?.process(left: left, right: right, frames: frames)
        case .busCompressor:
            busCompressor?.process(left: left, right: right, frames: frames)
            reductionBits.store((busCompressor?.reduction ?? 0).bitPattern, ordering: .relaxed)
        case .tubeEQ: tubeEQ?.process(left: left, right: right, frames: frames)
        case .valveCompressor:
            guard let valveCompressor else { return }
            valveCompressor.process(left: left, right: right, frames: frames)
            reductionBits.store(valveCompressor.reduction.bitPattern, ordering: .relaxed)
        case .consoleChannel: consoleChannel?.process(left: left, right: right, frames: frames)
        case .liveEQ: liveEQ?.process(left: left, right: right, frames: frames)
        }
    }

    /// What the sound plays now: the set value, or where a glide toward it has got to.
    private func value(_ address: Int) -> Double {
        address >= 0 && address < parameters.count ? Double(playing[address]) : 0
    }

    private func applySettings() {
        switch effect {
        case .equalizer:
            var s = ParametricEQ.Settings()
            s.highpass = value(0)
            s.lowFrequency = value(1)
            s.lowGain = value(2)
            s.lowMidFrequency = value(3)
            s.lowMidGain = value(4)
            s.lowMidQ = value(5)
            s.highMidFrequency = value(6)
            s.highMidGain = value(7)
            s.highMidQ = value(8)
            s.highFrequency = value(9)
            s.highGain = value(10)
            if s != equalizer.settings { equalizer.settings = s }
        case .compressor:
            var s = Compressor.Settings()
            s.threshold = value(0)
            s.ratio = value(1)
            s.attack = value(2)
            s.release = value(3)
            s.knee = value(4)
            s.makeup = value(5)
            s.mix = value(6)
            if s != compressor.settings { compressor.settings = s }
        case .delay:
            guard let delay else { return }
            let s = StereoDelay.Settings(time: value(0), feedback: value(1), mix: value(2), damping: value(3),
                                         pingPong: value(4) >= 0.5)
            if s != delay.settings { delay.settings = s }
        case .reverb:
            guard let reverb else { return }
            let s = Reverb.Settings(size: value(0), decay: value(1), damping: value(2), predelay: value(3), mix: value(4),
                                    mode: Reverb.Settings.Mode(index: value(5)))
            if s != reverb.settings { reverb.settings = s }
        case .chorus:
            guard let chorus else { return }
            let s = Chorus.Settings(rate: value(0), depth: value(1), mix: value(2))
            if s != chorus.settings { chorus.settings = s }
        case .phaser:
            guard let phaser else { return }
            let s = Phaser.Settings(rate: value(0), depth: value(1), feedback: value(2), mix: value(3))
            if s != phaser.settings { phaser.settings = s }
        case .flanger:
            guard let flanger else { return }
            let s = Flanger.Settings(rate: value(0), depth: value(1), feedback: value(2), mix: value(3))
            if s != flanger.settings { flanger.settings = s }
        case .limiter:
            guard let limiter else { return }
            let s = Limiter.Settings(gain: value(0), ceiling: value(1), release: value(2))
            if s != limiter.settings { limiter.settings = s }
        case .saturation:
            guard let saturation else { return }
            let s = Saturation.Settings(drive: value(0), tone: value(1), mix: value(2))
            if s != saturation.settings { saturation.settings = s }
        case .tremolo:
            guard let tremolo else { return }
            let s = Tremolo.Settings(rate: value(0), depth: value(1), pan: value(2) >= 0.5)
            if s != tremolo.settings { tremolo.settings = s }
        case .bitcrusher:
            guard let bitcrusher else { return }
            let s = Bitcrusher.Settings(bits: value(0), downsample: value(1), mix: value(2))
            if s != bitcrusher.settings { bitcrusher.settings = s }
        case .tape:
            guard let tape else { return }
            let s = Tape.Settings(wow: value(0), saturation: value(1), tone: value(2))
            if s != tape.settings { tape.settings = s }
        case .stereoWidth:
            guard let stereoWidth else { return }
            let s = StereoWidth.Settings(width: value(0))
            if s != stereoWidth.settings { stereoWidth.settings = s }
        case .ringModulator:
            guard let ringModulator else { return }
            let s = RingModulator.Settings(frequency: value(0), mix: value(1))
            if s != ringModulator.settings { ringModulator.settings = s }
        case .frequencyShifter:
            guard let frequencyShifter else { return }
            let s = FrequencyShifter.Settings(shift: value(0), mix: value(1))
            if s != frequencyShifter.settings { frequencyShifter.settings = s }
        case .pitchCorrection:
            guard let pitchCorrector else { return }
            let root = Swift.min(Swift.max(Int(value(0).rounded()), 0), 11)
            let scale = Swift.min(Swift.max(Int(value(1).rounded()), 0), scaleMasks.count - 1)
            let system = Swift.min(Swift.max(Int(value(2).rounded()), 0), toneSystemCents.count / 12 - 1)
            guard scale >= 0, system >= 0 else { return }
            let mask = scaleMasks[scale]
            let rotated = root == 0 ? mask : ((mask << UInt16(root)) | (mask >> UInt16(12 - root))) & 0x0FFF
            let s = PitchCorrector.Settings(allowed: rotated, cents: toneSystemCents[system * 12 + root],
                                            reference: value(3), speed: value(4), amount: value(5))
            if s != pitchCorrector.settings { pitchCorrector.settings = s }
        case .harmonizer:
            guard let harmonizer else { return }
            func shift(_ address: Int) -> Double? {
                HarmonyInterval(index: parameter(address)).semitones.map { Double($0) }
            }
            let style = HarmonyStyle(index: parameter(5))
            let received = receivedKey
            let frame: SongKey
            if parameter(6) < 0.5, let received {
                frame = received
            } else {
                let root = Int(parameter(7).rounded())
                let mask = UInt32(scaleMasks[Int(parameter(8).rounded())])
                let rotated = UInt16(((mask << root) | (mask >> (12 - root))) & 0x0FFF)
                frame = SongKey(root: root, scale: rotated, concertPitch: received?.concertPitch ?? 440)
            }
            let s = Harmonizer.Settings(first: shift(0), second: shift(1), third: shift(2), level: value(3),
                                        spread: value(4), voicing: Self.voicing(style, in: frame))
            if s != harmonizer.settings { harmonizer.settings = s }
        case .granular, .granularFreeze:
            guard let granulator else { return }
            granulator.isFrozen = effect == .granularFreeze && value(7) >= 0.5
            let s = Granulator.Settings(size: value(0), density: value(1), pitch: value(2), position: value(3),
                                        spray: value(4), spread: value(5), mix: value(6))
            if s != granulator.settings { granulator.settings = s }
        case .formantFilter:
            guard let formantFilter else { return }
            let s = FormantFilter.Settings(vowel: value(0), resonance: value(1), mix: value(2))
            if s != formantFilter.settings { formantFilter.settings = s }
        case .transientDesigner:
            guard let transientDesigner else { return }
            let s = TransientDesigner.Settings(attack: value(0), sustain: value(1), output: value(2))
            if s != transientDesigner.settings { transientDesigner.settings = s }
        case .midSide:
            guard let midSide else { return }
            let s = MidSide.Settings(width: value(0), midGain: value(1), sideGain: value(2), tilt: value(3),
                                     monoBelow: value(4))
            if s != midSide.settings { midSide.settings = s }
        case .multibandLimiter:
            multibandLimiter?.configure(low: value(0), mid: value(1), high: value(2),
                                       ceiling: value(3), release: value(4))
        case .multibandCompressor:
            guard let multiband else { return }
            let s = MultibandCompressor.Settings(lowCrossover: value(0), highCrossover: value(1),
                                                 lowThreshold: value(2), midThreshold: value(4), highThreshold: value(6),
                                                 lowRatio: value(3), midRatio: value(5), highRatio: value(7),
                                                 attack: value(8), release: value(9), makeup: value(10))
            if s != multiband.settings { multiband.settings = s }
        case .dynamicEQ:
            guard let dynamicEQ else { return }
            let s = DynamicEQ.Settings(low: DynamicEQ.Band(frequency: value(0), q: value(1), threshold: value(2), range: value(3)),
                                       high: DynamicEQ.Band(frequency: value(4), q: value(5), threshold: value(6), range: value(7)),
                                       attack: value(8), release: value(9))
            if s != dynamicEQ.settings { dynamicEQ.settings = s }
        case .multibandClipper:
            guard let multibandClipper else { return }
            let s = MultibandClipper.Settings(inputGain: value(0), lowCrossover: value(1), highCrossover: value(2),
                                              lowDrive: value(3), midDrive: value(4), highDrive: value(5),
                                              softness: value(6), ceiling: value(7), mix: value(8))
            if s != multibandClipper.settings { multibandClipper.settings = s }
        case .deEsser:
            guard let deEsser else { return }
            let s = DeEsser.Settings(frequency: value(0), threshold: value(1), range: value(2), listen: value(3) >= 0.5)
            if s != deEsser.settings { deEsser.settings = s }
        case .squish:
            guard let squish else { return }
            var s = Squish.Settings()
            s.threshold = value(0)
            s.ratio = value(1)
            s.attack = value(2)
            s.release = value(3)
            s.detectorHighpass = value(4)
            s.compMix = value(5)
            s.strike = value(6)
            s.body = value(7)
            s.focus = value(8)
            s.gate = value(9)
            s.fundamental = value(10)
            s.ring = value(11)
            s.foundation = value(12)
            s.drive = value(13)
            s.wash = value(14)
            s.decay = value(15)
            s.damping = value(16)
            s.hitDuck = value(17)
            s.washLowCut = value(18)
            s.echoGrid = Int(value(19).rounded())
            s.echoFeedback = value(20)
            s.mix = value(21)
            s.output = value(22)
            if s.clamped != squish.settings { squish.settings = s }
        case .deepmaster, .deepmasterLive:
            guard let deepmaster else { return }
            // Built as a whole value and assigned once: a field changed in place on the engine's
            // settings would copy the struct on the render thread.
            var s = Deepmaster.Settings()
            s.input = value(0)
            s.console = Int(value(1).rounded())
            s.consoleDrive = value(2)
            s.even = value(3) * 100
            s.odd = value(4) * 100
            s.crosstalk = value(5)
            s.tapeMix = value(6) * 100
            s.tapeDrive = value(7)
            s.tapeSpeed = Int(value(8).rounded())
            s.tapeBias = value(9)
            s.tapeBump = value(10)
            s.tapeEmphasis = value(11)
            s.tapeMemory = value(12) * 100
            s.tapeAutoGain = value(13) >= 0.5
            s.lowBoostFrequency = value(14)
            s.lowBoost = value(15)
            s.lowAttenuation = value(16)
            s.highBoostFrequency = value(17)
            s.highBoost = value(18)
            s.highBandwidth = value(19)
            s.highAttenuationFrequency = value(20)
            s.highAttenuation = value(21)
            s.eqDomain = Int(value(22).rounded())
            s.highPass = value(23)
            s.highPassSlope = Int(value(24).rounded())
            s.monoBelow = value(25)
            s.punchFrequency = value(26)
            s.punch = value(27)
            s.punchQ = value(28)
            s.mudFrequency = value(29)
            s.mud = value(30)
            s.mudQ = value(31)
            s.presenceFrequency = value(32)
            s.presence = value(33)
            s.presenceQ = value(34)
            s.airFrequency = value(35)
            s.air = value(36)
            s.airQ = value(37)
            s.tilt = value(38)
            s.tiltPivot = value(39)
            s.glueThreshold = value(40)
            s.glueDetectorHighPass = value(41)
            s.glueAttack = value(42) * 1000
            s.glueRelease = value(43) * 1000
            s.glueAutoRelease = value(44) >= 0.5
            s.glueRatio = value(45)
            s.glueKnee = value(46)
            s.glueMix = value(47) * 100
            s.glueFeedback = value(48) >= 0.5
            s.glueMakeup = value(49)
            s.muMix = value(50) * 100
            s.muDrive = value(51)
            s.muThreshold = value(52)
            s.muTime = Int(value(53).rounded())
            s.muMidSide = value(54) >= 0.5
            s.muLink = value(55) * 100
            s.muMakeup = value(56)
            s.lowSplit = value(57)
            s.highSplit = value(58)
            s.subSplit = value(59) * 100
            s.bodySplit = value(60)
            s.airSplit = value(61)
            s.bandAutoGain = value(62) >= 0.5
            s.sub.shape = Int(value(63).rounded())
            s.sub.drive = value(64)
            s.sub.knee = value(65)
            s.sub.mix = value(66) * 100
            s.sub.threshold = value(67)
            s.sub.solo = value(68) >= 0.5
            s.bass.shape = Int(value(69).rounded())
            s.bass.drive = value(70)
            s.bass.knee = value(71)
            s.bass.mix = value(72) * 100
            s.bass.threshold = value(73)
            s.bass.solo = value(74) >= 0.5
            s.lowMids.shape = Int(value(75).rounded())
            s.lowMids.drive = value(76)
            s.lowMids.knee = value(77)
            s.lowMids.mix = value(78) * 100
            s.lowMids.threshold = value(79)
            s.lowMids.solo = value(80) >= 0.5
            s.body.shape = Int(value(81).rounded())
            s.body.drive = value(82)
            s.body.knee = value(83)
            s.body.mix = value(84) * 100
            s.body.threshold = value(85)
            s.body.solo = value(86) >= 0.5
            s.presenceBand.shape = Int(value(87).rounded())
            s.presenceBand.drive = value(88)
            s.presenceBand.knee = value(89)
            s.presenceBand.mix = value(90) * 100
            s.presenceBand.threshold = value(91)
            s.presenceBand.solo = value(92) >= 0.5
            s.airBand.shape = Int(value(93).rounded())
            s.airBand.drive = value(94)
            s.airBand.knee = value(95)
            s.airBand.mix = value(96) * 100
            s.airBand.threshold = value(97)
            s.airBand.solo = value(98) >= 0.5
            s.limiterStyle = Int(value(99).rounded())
            // Live has no Lookahead control: what follows its place stands one address lower.
            let after = effect == .deepmasterLive ? -1 : 0
            if effect == .deepmaster { s.lookahead = value(100) * 1000 }
            s.limiterRelease = value(101 + after) * 1000
            s.ceiling = value(102 + after)
            s.output = value(103 + after)
            s.push = value(104 + after)
            s.vinyl = value(105 + after) >= 0.5
            s.discSideHighPass = value(106 + after)
            s.discTrim = value(107 + after)
            s.discHighLimit = value(108 + after)
            let linked = value(109 + after) >= 0.5
            let target = value(110 + after), reference = value(111 + after)
            let referenceGain = value(112 + after), response = value(113 + after)
            if linked || target != -8 || reference != -70 || referenceGain != 0 || response != 1 {
                s.linkedLoudness = MasteringCalibration(target: target, reference: reference,
                                                       referenceGain: referenceGain, response: response, enabled: linked)
            }
            if s.clamped != deepmaster.settings { deepmaster.settings = s }
        case .duck:
            guard let duck else { return }
            let s = Duck.Settings(rate: Int(value(0).rounded()), depth: value(1), attack: value(2), release: value(3),
                                  curve: value(4), offset: value(5))
            if s != duck.settings { duck.settings = s }
        case .envelopeFollower:
            guard let envelopeFollower else { return }
            let s = EnvelopeFollower.Settings(attack: value(0), release: value(1), gain: value(2), floor: value(3))
            if s != envelopeFollower.settings { envelopeFollower.settings = s }
        case .harmonics:
            guard let harmonics else { return }
            let s = Harmonics.Settings(evenDrive: value(0), evenFrequency: value(1), evenLevel: value(2), oddDrive: value(3),
                                       oddFrequency: value(4), oddLevel: value(5), channels: Int(value(6).rounded()),
                                       output: value(7))
            if s != harmonics.settings { harmonics.settings = s }
        case .whirltool:
            guard let whirltool else { return }
            // Built as a whole value: a field changed in place on the unit allocates (`Whirltool`).
            var s = Whirltool.Settings()
            s.cutoff = value(0)
            s.resonance = value(1)
            s.filter = Int(value(2).rounded())
            s.curve = Int(value(3).rounded())
            s.cycle = Int(value(4).rounded())
            s.curveDepth = value(5)
            s.envelopeDepth = value(6)
            s.attack = value(7) * 1_000
            s.release = value(8) * 1_000
            // No MIDI reaches an effect: the cutoff stays where the note 60 leaves it.
            s.midiTracking = 0
            s.voiceA = value(9)
            s.voiceB = value(10)
            s.harmony = value(11)
            s.drive = value(12)
            s.echo = value(13)
            s.feedback = value(14)
            s.mix = value(15)
            s.motionMode = Int(value(16).rounded())
            s.halfSpeed = value(17) >= 0.5
            s.medium = Int(value(18).rounded())
            s.motionEffect = Int(value(19).rounded())
            s.texture = value(20)
            s.stoneRoom = value(21)
            s.freeze = value(22) >= 0.5
            s.voicing = Int(value(23).rounded())
            s.architecture = Int(value(24).rounded())
            s.wow = value(25) * 100
            s.flutter = value(26) * 100
            s.noise = value(27) * 100
            if s != whirltool.settings { whirltool.settings = s }
        case .tubeStage:
            guard let tubeStage else { return }
            let s = TubeStage.Settings(type: Int(value(0).rounded()), input: value(1), bias: value(2), tone: value(3),
                                       mix: value(4), output: value(5))
            if s != tubeStage.settings { tubeStage.settings = s }
        case .busCompressor:
            // Attack and release are seconds here, as on the other compressors, and milliseconds there.
            let s = BusCompressor.Settings(threshold: value(0), ratio: value(1), attack: value(2) * 1_000,
                                           release: value(3) * 1_000, autoRelease: value(4) >= 0.5, knee: value(5),
                                           detectorHighPass: value(6), circuit: Int(value(7).rounded()), mix: value(8),
                                           makeup: value(9)).clamped
            if s != busCompressor?.settings { busCompressor?.settings = s }
        case .tubeEQ:
            guard let tubeEQ else { return }
            let s = TubeEQ.Settings(lowFrequency: value(0), lowBoost: value(1), lowAttenuation: value(2),
                                    highFrequency: value(3), highBoost: value(4), highQ: value(5),
                                    highCutFrequency: value(6), highAttenuation: value(7), drive: value(8),
                                    valve: value(9), output: value(10)).clamped
            if s != tubeEQ.settings { tubeEQ.settings = s }
        case .valveCompressor:
            guard let valveCompressor else { return }
            let s = ValveCompressor.Settings(drive: value(0), threshold: value(1), time: Int(value(2).rounded()),
                                             midSide: value(3) >= 0.5, link: value(4), mix: value(5), makeup: value(6)).clamped
            if s != valveCompressor.settings { valveCompressor.settings = s }
        case .consoleChannel:
            guard let consoleChannel else { return }
            let s = ConsoleChannel.Settings(circuit: Int(value(0).rounded()), drive: value(1), even: value(2), odd: value(3),
                                            crosstalk: value(4), lowCut: value(5), low: value(6), mid: value(7),
                                            midFrequency: value(8), high: value(9), output: value(10)).clamped
            if s != consoleChannel.settings { consoleChannel.settings = s }
        case .liveEQ:
            guard let liveEQ else { return }
            // Five controls per band (shape, frequency, gain, Q, place), then the two cuts and the output.
            for index in 0..<LiveEQ.bandCount {
                let at = index * 5
                liveEQ.setBand(index, LiveEQ.Band(shape: LiveEQ.Shape(rawValue: Int(value(at).rounded())) ?? .bell,
                                                  frequency: value(at + 1), gain: value(at + 2), q: value(at + 3),
                                                  place: LiveEQ.Place(rawValue: Int(value(at + 4).rounded())) ?? .stereo))
            }
            let cuts = LiveEQ.bandCount * 5
            liveEQ.lowCut = LiveEQ.Cut(frequency: value(cuts), slope: LiveEQ.Slope(rawValue: Int(value(cuts + 1).rounded())) ?? .off)
            liveEQ.highCut = LiveEQ.Cut(frequency: value(cuts + 2), slope: LiveEQ.Slope(rawValue: Int(value(cuts + 3).rounded())) ?? .off)
            liveEQ.output = value(cuts + 4)
        }
    }

    /// The harmonizer's voicing for a style in a key: the style's two voices for every pitch class,
    /// or the ison's root. Arithmetic on two vectors: it runs on the render thread when the style or
    /// the key changes.
    static func voicing(_ style: HarmonyStyle, in key: SongKey) -> Harmonizer.Voicing {
        switch style {
        case .free:
            return .free
        case .ison:
            return .ison(root: key.root, reference: key.concertPitch)
        case .organum, .organumAtTheFourth, .fauxbourdon, .diatonicThirds:
            var left = SIMD16<Float>.zero
            var right = SIMD16<Float>.zero
            for note in 0..<12 {
                guard let sides = style.sides(for: note, in: key) else { return .free }
                left[note] = Float(sides.left)
                right[note] = Float(sides.right)
            }
            return .following(left: left, right: right, reference: key.concertPitch)
        }
    }

    /// Every tone system's deviation from twelve equal steps with its 1/1 on each root.
    private static func toneSystemCents() -> [SIMD16<Float>] {
        var tables: [SIMD16<Float>] = []
        for system in TuningSystem.library {
            for root in MusicalContext.rootRange {
                let cents = MusicalContext(root: root, tuning: system.id).centsTable()
                var lanes = SIMD16<Float>.zero
                for (index, value) in cents.prefix(12).enumerated() { lanes[index] = Float(value) }
                tables.append(lanes)
            }
        }
        return tables
    }

    public static func parameters(for effect: StandardEffect) -> [EffectParameter] {
        var list: [EffectParameter] = []
        func add(_ id: String, _ title: String, _ range: ClosedRange<Float>, _ value: Float, _ unit: EffectParameter.Unit) {
            list.append(EffectParameter(address: list.count, identifier: id, title: title, range: range,
                                        defaultValue: value, unit: unit, choices: []))
        }
        // A named choice: its value is the index, so the order of `names` is stored (Law 3).
        func choose(_ id: String, _ title: String, _ names: [String], _ index: Int) {
            list.append(EffectParameter(address: list.count, identifier: id, title: title,
                                        range: 0...Float(Swift.max(names.count - 1, 0)), defaultValue: Float(index),
                                        unit: .choice, choices: names))
        }
        switch effect {
        case .equalizer:
            add("highpass", "Low Cut", 20...1_000, 20, .hertz)
            add("lowFrequency", "Low Freq", 30...1_000, 120, .hertz)
            add("lowGain", "Low Gain", -18...18, 0, .decibels)
            add("lowMidFrequency", "Low Mid Freq", 60...8_000, 500, .hertz)
            add("lowMidGain", "Low Mid Gain", -18...18, 0, .decibels)
            add("lowMidQ", "Low Mid Q", 0.3...8, 1, .ratio)
            add("highMidFrequency", "High Mid Freq", 200...16_000, 3_000, .hertz)
            add("highMidGain", "High Mid Gain", -18...18, 0, .decibels)
            add("highMidQ", "High Mid Q", 0.3...8, 1, .ratio)
            add("highFrequency", "High Freq", 1_000...18_000, 8_000, .hertz)
            add("highGain", "High Gain", -18...18, 0, .decibels)
        case .compressor:
            add("threshold", "Threshold", -60...0, -18, .decibels)
            add("ratio", "Ratio", 1...20, 4, .ratio)
            add("attack", "Attack", 0.0001...0.2, 0.01, .seconds)
            add("release", "Release", 0.01...2, 0.15, .seconds)
            add("knee", "Knee", 0...24, 6, .decibels)
            add("makeup", "Makeup", 0...24, 0, .decibels)
            add("mix", "Mix", 0...1, 1, .amount)
        case .delay:
            add("time", "Time", 0.001...2, 0.375, .seconds)
            add("feedback", "Feedback", 0...0.95, 0.35, .amount)
            add("mix", "Mix", 0...1, 0.25, .amount)
            add("damping", "Damping", 500...20_000, 6_000, .hertz)
            add("pingPong", "Ping-Pong", 0...1, 0, .boolean)
        case .reverb:
            add("size", "Size", 0...1, 0.6, .amount)
            add("decay", "Decay", 0.2...20, 2.2, .seconds)
            add("damping", "Damping", 500...20_000, 7_000, .hertz)
            add("predelay", "Pre-Delay", 0...0.2, 0.02, .seconds)
            add("mix", "Mix", 0...1, 0.2, .amount)
            // Appended: an insert saved before it has no value here and plays Hall, as it did.
            choose("mode", "Mode", Reverb.Settings.Mode.allCases.map(\.title), 0)
        case .chorus:
            add("rate", "Rate", 0.05...8, 0.6, .hertz)
            add("depth", "Depth", 0...1, 0.5, .amount)
            add("mix", "Mix", 0...1, 0.5, .amount)
        case .phaser:
            add("rate", "Rate", 0.05...8, 0.4, .hertz)
            add("depth", "Depth", 0...1, 0.7, .amount)
            add("feedback", "Feedback", 0...0.95, 0.3, .amount)
            add("mix", "Mix", 0...1, 0.5, .amount)
        case .flanger:
            add("rate", "Rate", 0.05...8, 0.25, .hertz)
            add("depth", "Depth", 0...1, 0.7, .amount)
            add("feedback", "Feedback", -Float(Flanger.maximumFeedback)...Float(Flanger.maximumFeedback), 0.5, .amount)
            add("mix", "Mix", 0...1, 0.5, .amount)
        case .limiter:
            add("gain", "Gain", 0...24, 0, .decibels)
            add("ceiling", "Ceiling", -24...0, -0.3, .decibels)
            add("release", "Release", 0.005...1, 0.06, .seconds)
        case .saturation:
            add("drive", "Drive", 0...1, 0.4, .amount)
            add("tone", "Tone", 0...1, 0.85, .amount)
            add("mix", "Mix", 0...1, 0.6, .amount)
        case .tremolo:
            add("rate", "Rate", 0.1...20, 5, .hertz)
            add("depth", "Depth", 0...1, 0.5, .amount)
            add("pan", "Pan", 0...1, 0, .boolean)
        case .bitcrusher:
            add("bits", "Bits", 1...16, 8, .ratio)
            add("downsample", "Downsample", 1...64, 4, .ratio)
            add("mix", "Mix", 0...1, 1, .amount)
        case .tape:
            add("wow", "Wow", 0...1, 0.35, .amount)
            add("saturation", "Saturation", 0...1, 0.25, .amount)
            add("tone", "Tone", 0...1, 0.8, .amount)
        case .stereoWidth:
            add("width", "Width", 0...2, 1.4, .ratio)
        case .ringModulator:
            add("frequency", "Frequency", 1...5_000, 440, .hertz)
            add("mix", "Mix", 0...1, 0.5, .amount)
        case .frequencyShifter:
            add("shift", "Shift", -1_000...1_000, 100, .hertz)
            add("mix", "Mix", 0...1, 0.5, .amount)
        case .pitchCorrection:
            // By name; the effect panel can set the three from the song's own frame.
            choose("key", "Key", MusicalContext.rootNames, 0)
            choose("scale", "Scale", Scale.allCases.map(\.title), Scale.allCases.firstIndex(of: .major) ?? 0)
            choose("tuning", "Tone System", TuningSystem.library.map(\.name), 0)
            add("reference", "Concert A", 400...480, 440, .hertz)
            add("speed", "Speed", 0...0.5, 0.04, .seconds)
            add("amount", "Amount", 0...1, 1, .amount)
        case .harmonizer:
            let intervals = HarmonyInterval.allCases.map(\.title)
            choose("voice1", "Voice 1", intervals, HarmonyInterval.fifthUp.rawValue)
            choose("voice2", "Voice 2", intervals, HarmonyInterval.off.rawValue)
            choose("voice3", "Voice 3", intervals, HarmonyInterval.off.rawValue)
            add("level", "Level", 0...1, 0.5, .amount)
            add("spread", "Spread", 0...1, 0.5, .amount)
            // Appended (VOX): an insert saved before it has no value here and plays Free, as it did.
            choose("style", "Style", HarmonyStyle.allCases.map(\.title), HarmonyStyle.free.rawValue)
            choose(HarmonyKeyParameter.keySource.rawValue, "Key Source", HarmonyKeySource.allCases.map(\.title), 0)
            choose(HarmonyKeyParameter.key.rawValue, "Key", MusicalContext.rootNames, 0)
            choose(HarmonyKeyParameter.scale.rawValue, "Scale", Scale.allCases.map(\.title),
                   Scale.allCases.firstIndex(of: .major) ?? 0)
        case .granular, .granularFreeze:
            add("size", "Grain Size", 0.01...0.5, 0.08, .seconds)
            add("density", "Density", 0...1, 0.5, .amount)
            add("pitch", "Pitch", -24...24, 0, .amount)
            add("position", "Position", 0...2, 0.25, .seconds)
            add("spray", "Spray", 0...0.5, 0.05, .seconds)
            add("spread", "Spread", 0...1, 0.5, .amount)
            add("mix", "Mix", 0...1, 0.5, .amount)
            if effect == .granularFreeze { add("freeze", "Freeze", 0...1, 0, .boolean) }
        case .formantFilter:
            // 0 "a" · 1 "e" · 2 "i" · 3 "o" · 4 "u", morphing in between: a number, so it sweeps.
            add("vowel", "Vowel", 0...4, 0, .amount)
            add("resonance", "Resonance", 0...1, 0.5, .amount)
            add("mix", "Mix", 0...1, 1, .amount)
        case .transientDesigner:
            add("attack", "Attack", -24...24, 0, .decibels)
            add("sustain", "Sustain", -24...24, 0, .decibels)
            add("output", "Output", -24...12, 0, .decibels)
        case .midSide:
            add("width", "Width", 0...2, 1, .ratio)
            add("midGain", "Mid Gain", -24...12, 0, .decibels)
            add("sideGain", "Side Gain", -24...12, 0, .decibels)
            add("tilt", "Side Tilt", -6...6, 0, .decibels)
            add("monoBelow", "Mono Below", 20...500, 20, .hertz)
        case .multibandLimiter:
            add("lowCeiling", "Low Ceiling", -24...0, -3, .decibels)
            add("midCeiling", "Mid Ceiling", -24...0, -3, .decibels)
            add("highCeiling", "High Ceiling", -24...0, -3, .decibels)
            add("ceiling", "Output Ceiling", -24...0, -0.3, .decibels)
            add("release", "Release", 0.005...1, 0.06, .seconds)
        case .multibandCompressor:
            add("lowCrossover", "Low Crossover", 50...1_000, 200, .hertz)
            add("highCrossover", "High Crossover", 1_000...12_000, 2_500, .hertz)
            add("lowThreshold", "Low Threshold", -60...0, -18, .decibels)
            add("lowRatio", "Low Ratio", 1...20, 3, .ratio)
            add("midThreshold", "Mid Threshold", -60...0, -18, .decibels)
            add("midRatio", "Mid Ratio", 1...20, 2, .ratio)
            add("highThreshold", "High Threshold", -60...0, -18, .decibels)
            add("highRatio", "High Ratio", 1...20, 2, .ratio)
            add("attack", "Attack", 0.0001...0.2, 0.01, .seconds)
            add("release", "Release", 0.01...2, 0.15, .seconds)
            add("makeup", "Makeup", 0...24, 0, .decibels)
        case .dynamicEQ:
            add("lowFrequency", "Band 1 Freq", 20...20_000, 250, .hertz)
            add("lowQ", "Band 1 Q", 0.3...8, 1, .ratio)
            add("lowThreshold", "Band 1 Threshold", -60...0, -24, .decibels)
            add("lowRange", "Band 1 Range", -18...18, -6, .decibels)
            add("highFrequency", "Band 2 Freq", 20...20_000, 3_000, .hertz)
            add("highQ", "Band 2 Q", 0.3...8, 1, .ratio)
            add("highThreshold", "Band 2 Threshold", -60...0, -24, .decibels)
            add("highRange", "Band 2 Range", -18...18, -6, .decibels)
            add("attack", "Attack", 0.0001...0.2, 0.005, .seconds)
            add("release", "Release", 0.01...2, 0.15, .seconds)
        case .multibandClipper:
            add("inputGain", "Input", -12...24, 0, .decibels)
            add("lowCrossover", "Low Crossover", 40...800, 150, .hertz)
            add("highCrossover", "High Crossover", 1_000...10_000, 3_000, .hertz)
            add("lowDrive", "Low Drive", 0...18, 0, .decibels)
            add("midDrive", "Mid Drive", 0...18, 0, .decibels)
            add("highDrive", "High Drive", 0...18, 0, .decibels)
            add("softness", "Softness", 0...1, 0.3, .amount)
            add("ceiling", "Ceiling", -12...0, -0.3, .decibels)
            add("mix", "Mix", 0...1, 1, .amount)
        case .deEsser:
            add("frequency", "Frequency", 3_000...12_000, 6_500, .hertz)
            add("threshold", "Threshold", -60...0, -30, .decibels)
            add("range", "Range", 0...24, 6, .decibels)
            add("listen", "Listen", 0...1, 0, .boolean)
        case .squish:
            // The desktop plug-in's controls in its order, in seconds and 0 … 1 where it shows ms and %.
            add("threshold", "Threshold", -48...0, -18, .decibels)
            add("ratio", "Ratio", 1...16, 2, .ratio)
            add("attack", "Attack", 0.0001...0.08, 0.014, .seconds)
            add("release", "Release", 0.012...0.9, 0.11, .seconds)
            add("detectorHighpass", "Detector HP", 20...300, 75, .hertz)
            add("compMix", "Comp Mix", 0...1, 0, .amount)
            add("strike", "Strike", -18...18, 0, .decibels)
            add("body", "Body", -24...12, 0, .decibels)
            add("focus", "Focus", 30...4_000, 180, .hertz)
            add("gate", "Gate", -90 ... -15, -90, .decibels)
            add("fundamental", "Fundamental", 32...118, 52, .hertz)
            add("ring", "Ring", 0.035...0.65, 0.155, .seconds)
            add("foundation", "Foundation", 0...1, 0, .amount)
            add("drive", "Drive", 0...30, 0, .decibels)
            add("wash", "Wash", 0...1, 0, .amount)
            add("decay", "Decay", 0.12...8, 1.3, .seconds)
            add("damping", "Damping", 500...14_000, 4_900, .hertz)
            add("hitDuck", "Hit Duck", 0...1, 0.7, .amount)
            add("washLowCut", "Wash Low Cut", 50...800, 180, .hertz)
            choose("echoGrid", "Echo Grid", Squish.Settings.echoGridNames, 0)
            add("echoFeedback", "Echo Feedback", 0...0.85, 0.32, .amount)
            add("mix", "Mix", 0...1, 1, .amount)
            add("output", "Output", -24...12, 0, .decibels)
        case .deepmaster:
            // The desktop plug-in's controls in its order, in seconds and 0 … 1 where it shows ms and %.
            // Without its monitor gain match, which follows the input's loudness for listening and
            // would make a bounce sound different from the same mix played.
            add("input", "Input", -24...24, 0, .decibels)
            choose("console", "Console", Deepmaster.Settings.consoleNames, 0)
            add("consoleDrive", "Console Drive", 0...24, 0, .decibels)
            add("even", "Even", 0...1, 0, .amount)
            add("odd", "Odd", 0...1, 0, .amount)
            add("crosstalk", "Crosstalk", -100 ... -30, -100, .decibels)
            add("tapeMix", "Tape Mix", 0...1, 0, .amount)
            add("tapeDrive", "Tape Drive", 0...24, 3, .decibels)
            choose("tapeSpeed", "Tape Speed", Deepmaster.Settings.tapeSpeedNames, 1)
            add("tapeBias", "Tape Bias", -3...6, 0, .decibels)
            add("tapeBump", "Head Bump", 0...3, 0.7, .decibels)
            add("tapeEmphasis", "Emphasis", 0...9, 3, .decibels)
            add("tapeMemory", "Tape Memory", 0...1, 0.25, .amount)
            add("tapeAutoGain", "Tape Auto Gain", 0...1, 1, .boolean)
            add("lowBoostFrequency", "Low Freq", 20...120, 60, .hertz)
            add("lowBoost", "Low Boost", 0...8, 0, .decibels)
            add("lowAttenuation", "Low Atten", 0...8, 0, .decibels)
            add("highBoostFrequency", "High Boost Freq", 3_000...16_000, 10_000, .hertz)
            add("highBoost", "High Boost", 0...8, 0, .decibels)
            add("highBandwidth", "High Boost Q", 0.35...2, 0.7, .ratio)
            add("highAttenuationFrequency", "High Atten Freq", 5_000...20_000, 12_000, .hertz)
            add("highAttenuation", "High Atten", 0...8, 0, .decibels)
            choose("eqDomain", "EQ On", Deepmaster.Settings.eqDomainNames, 0)
            add("highPass", "Sub High-Pass", 10...80, 20, .hertz)
            choose("highPassSlope", "High-Pass Slope", Deepmaster.Settings.slopeNames, 0)
            add("monoBelow", "Mono Below", 0...250, 0, .hertz)
            add("punchFrequency", "Punch Freq", 30...180, 75, .hertz)
            add("punch", "Punch", -9...9, 0, .decibels)
            add("punchQ", "Punch Q", 0.35...3, 0.707, .ratio)
            add("mudFrequency", "Mud Freq", 100...500, 180, .hertz)
            add("mud", "Mud", -9...9, 0, .decibels)
            add("mudQ", "Mud Q", 0.35...3, 0.707, .ratio)
            add("presenceFrequency", "Presence Freq", 1_500...6_000, 3_200, .hertz)
            add("presence", "Presence", -9...9, 0, .decibels)
            add("presenceQ", "Presence Q", 0.35...3, 0.707, .ratio)
            add("airFrequency", "Air Freq", 6_000...20_000, 12_000, .hertz)
            add("air", "Air", -9...9, 0, .decibels)
            add("airQ", "Air Q", 0.35...3, 0.707, .ratio)
            add("tilt", "Tilt", -6...6, 0, .decibels)
            add("tiltPivot", "Tilt Pivot", 300...3_000, 1_000, .hertz)
            add("glueThreshold", "Glue Threshold", -48...0, 0, .decibels)
            add("glueDetectorHighPass", "Glue Detector HP", 20...350, 90, .hertz)
            add("glueAttack", "Glue Attack", 0.0001...0.1, 0.02, .seconds)
            add("glueRelease", "Glue Release", 0.02...1.2, 0.18, .seconds)
            add("glueAutoRelease", "Glue Auto Release", 0...1, 0, .boolean)
            add("glueRatio", "Glue Ratio", 1...10, 2, .ratio)
            add("glueKnee", "Glue Knee", 0...18, 6, .decibels)
            add("glueMix", "Glue Mix", 0...1, 0, .amount)
            add("glueFeedback", "Glue Feedback", 0...1, 0, .boolean)
            add("glueMakeup", "Glue Makeup", 0...12, 0, .decibels)
            add("muMix", "Vari-Mu Mix", 0...1, 0, .amount)
            add("muDrive", "Vari-Mu Drive", 0...18, 0, .decibels)
            add("muThreshold", "Vari-Mu Threshold", -32...0, -12, .decibels)
            choose("muTime", "Vari-Mu Time", Deepmaster.Settings.muTimeNames, 0)
            add("muMidSide", "Vari-Mu Mid/Side", 0...1, 0, .boolean)
            add("muLink", "Vari-Mu Link", 0...1, 1, .amount)
            add("muMakeup", "Vari-Mu Makeup", -12...12, 0, .decibels)
            add("lowSplit", "Low Split", 40...350, 120, .hertz)
            add("highSplit", "High Split", 800...8_000, 2_500, .hertz)
            add("subSplit", "Sub Split", 0.25...0.8, 0.5, .amount)
            add("bodySplit", "Body Split", 360...790, 550, .hertz)
            add("airSplit", "Air Split", 8_100...16_000, 8_500, .hertz)
            add("bandAutoGain", "Band Auto Gain", 0...1, 0, .boolean)
            choose("subShape", "Sub Shape", Deepmaster.Band.shapeNames, 0)
            add("subDrive", "Sub Drive", 0...24, 0, .decibels)
            add("subKnee", "Sub Knee", 0...12, 3, .decibels)
            add("subMix", "Sub Mix", 0...1, 0, .amount)
            add("subThreshold", "Sub Threshold", -30...0, -3, .decibels)
            add("subSolo", "Sub Solo", 0...1, 0, .boolean)
            choose("bassShape", "Bass Shape", Deepmaster.Band.shapeNames, 3)
            add("bassDrive", "Bass Drive", 0...24, 0, .decibels)
            add("bassKnee", "Bass Knee", 0...12, 3, .decibels)
            add("bassMix", "Bass Mix", 0...1, 0, .amount)
            add("bassThreshold", "Bass Threshold", -30...0, -3, .decibels)
            add("bassSolo", "Bass Solo", 0...1, 0, .boolean)
            choose("lowMidsShape", "Low Mids Shape", Deepmaster.Band.shapeNames, 0)
            add("lowMidsDrive", "Low Mids Drive", 0...24, 0, .decibels)
            add("lowMidsKnee", "Low Mids Knee", 0...12, 3, .decibels)
            add("lowMidsMix", "Low Mids Mix", 0...1, 0, .amount)
            add("lowMidsThreshold", "Low Mids Threshold", -30...0, -3, .decibels)
            add("lowMidsSolo", "Low Mids Solo", 0...1, 0, .boolean)
            choose("bodyShape", "Body Shape", Deepmaster.Band.shapeNames, 3)
            add("bodyDrive", "Body Drive", 0...24, 0, .decibels)
            add("bodyKnee", "Body Knee", 0...12, 3, .decibels)
            add("bodyMix", "Body Mix", 0...1, 0, .amount)
            add("bodyThreshold", "Body Threshold", -30...0, -3, .decibels)
            add("bodySolo", "Body Solo", 0...1, 0, .boolean)
            choose("presenceBandShape", "Presence Band Shape", Deepmaster.Band.shapeNames, 3)
            add("presenceBandDrive", "Presence Band Drive", 0...24, 0, .decibels)
            add("presenceBandKnee", "Presence Band Knee", 0...12, 3, .decibels)
            add("presenceBandMix", "Presence Band Mix", 0...1, 0, .amount)
            add("presenceBandThreshold", "Presence Band Threshold", -30...0, -3, .decibels)
            add("presenceBandSolo", "Presence Band Solo", 0...1, 0, .boolean)
            choose("airBandShape", "Air Band Shape", Deepmaster.Band.shapeNames, 0)
            add("airBandDrive", "Air Band Drive", 0...24, 0, .decibels)
            add("airBandKnee", "Air Band Knee", 0...12, 3, .decibels)
            add("airBandMix", "Air Band Mix", 0...1, 0, .amount)
            add("airBandThreshold", "Air Band Threshold", -30...0, -3, .decibels)
            add("airBandSolo", "Air Band Solo", 0...1, 0, .boolean)
            choose("limiterStyle", "Limiter Style", Deepmaster.Settings.styleNames, 0)
            add("lookahead", "Lookahead", 0.0005...0.012, 0.005, .seconds)
            add("limiterRelease", "Limiter Release", 0.015...0.8, 0.12, .seconds)
            add("ceiling", "Ceiling", -3 ... -0.1, -0.5, .decibels)
            add("output", "Output", -24...0, 0, .decibels)
            add("push", "Push", 0...18, 0, .decibels)
            add("vinyl", "Vinyl Premaster", 0...1, 0, .boolean)
            add("discSideHighPass", "Disc Side HP", 30...200, 90, .hertz)
            add("discTrim", "Disc Trim", -18...0, -6, .decibels)
            add("discHighLimit", "Disc High Limit", 0...8, 3, .decibels)
            // Appended only, keeping every existing AU address and stored value.
            add("linkedMode", "Target Link", 0...1, 0, .boolean)
            add("linkedTarget", "Linked Target LUFS-I", -30 ... -5, -8, .amount)
            add("linkedReference", "Measured Reference LUFS-I", -70...10, -70, .amount)
            add("linkedGain", "Reference Gain", -24...18, 0, .decibels)
            add("linkedResponse", "Response LU per dB", 0.5...1, 1, .amount)
        case .deepmasterLive:
            // Deepmaster's controls in their order, without its Lookahead (Live has none), and its
            // ceiling is a sample ceiling that holds on every sample.
            for p in parameters(for: .deepmaster) where p.identifier != "lookahead" {
                if p.identifier == "ceiling" {
                    add("ceiling", "Sample Ceiling", -3 ... -0.1, -1, .decibels)
                } else {
                    list.append(EffectParameter(address: list.count, identifier: p.identifier, title: p.title, range: p.range,
                                                defaultValue: p.defaultValue, unit: p.unit, choices: p.choices))
                }
            }
        case .duck:
            choose("rate", "Rate", Duck.rateNames, 2)
            add("depth", "Depth", 0...1, 0.8, .amount)
            add("attack", "Attack", 0...0.05, 0.002, .seconds)
            add("release", "Release", 0.05...1, 0.5, .amount)
            add("curve", "Curve", 0...1, 0.5, .amount)
            add("offset", "Offset", 0...1, 0, .amount)
        case .envelopeFollower:
            add("attack", "Attack", 0.0001...0.5, 0.005, .seconds)
            add("release", "Release", 0.005...3, 0.15, .seconds)
            add("gain", "Gain", -24...24, 0, .decibels)
            add("floor", "Floor", -90...(-6), -48, .decibels)
        case .harmonics:
            add("evenDrive", "2nd Drive", 0...1, 0.5, .amount)
            add("evenFrequency", "2nd Frequency", 20...8_000, 150, .hertz)
            add("evenLevel", "2nd Level", 0...1, 0.4, .amount)
            add("oddDrive", "3rd Drive", 0...1, 0.4, .amount)
            add("oddFrequency", "3rd Frequency", 20...8_000, 1_000, .hertz)
            add("oddLevel", "3rd Level", 0...1, 0.2, .amount)
            choose("channels", "Channels", Harmonics.channelNames, 0)
            add("output", "Output", -12...12, 0, .decibels)
        case .whirltool:
            // The desktop plug-in's order. Left out until there is a way to play them: MIDI
            // Tracking and the motion mode "MIDI retrigger" (no MIDI reaches an effect), and the
            // curve "Draw" with its 32 points (it wants a curve editor, not 32 fields). Each is the
            // last of its list there, so it can be added at the end here.
            add("cutoff", "Cutoff", 30...16_000, 2_200, .hertz)
            add("resonance", "Resonance", 0.5...9, 0.8, .ratio)
            choose("filter", "Filter", Whirltool.Settings.filterNames, 0)
            choose("curve", "Curve", Array(Whirltool.Settings.curveNames.prefix(5)), 0)
            choose("cycle", "Cycle", Whirltool.Settings.cycleNames, 3)
            add("curveDepth", "Curve Depth", -5...5, 1, .amount)
            add("envelopeDepth", "Envelope Depth", -5...5, 1, .amount)
            add("attack", "Attack", 0.001...0.3, 0.008, .seconds)
            add("release", "Release", 0.01...2, 0.16, .seconds)
            add("voiceA", "Voice A", -24...24, 7, .amount)
            add("voiceB", "Voice B", -24...24, 12, .amount)
            add("harmony", "Harmony", 0...1, 0.25, .amount)
            add("drive", "Drive", 0...24, 1, .decibels)
            add("echo", "Echo", 0...1, 0.15, .amount)
            add("feedback", "Echo Feedback", 0...0.85, 0.4, .amount)
            add("mix", "Mix", 0...1, 0.7, .amount)
            choose("motionMode", "Motion", Array(Whirltool.Settings.motionModeNames.prefix(2)), 0)
            add("halfSpeed", "Half Speed", 0...1, 0, .boolean)
            choose("medium", "Medium", Whirltool.Settings.mediumNames, 0)
            choose("motionEffect", "Modulation", Whirltool.Settings.motionEffectNames, 0)
            add("texture", "Texture", 0...1, 0.65, .amount)
            add("stoneRoom", "Stone Chamber", 0...1, 0, .amount)
            add("freeze", "Freeze", 0...1, 0, .boolean)
            choose("voicing", "Harmony Mode", Whirltool.Settings.voicingNames, 0)
            choose("architecture", "Chamber", Whirltool.Settings.architectureNames, 0)
            add("wow", "Wow", 0...1.5, 1, .amount)
            add("flutter", "Flutter", 0...1.5, 1, .amount)
            add("noise", "Noise", 0...1.5, 1, .amount)
        case .tubeStage:
            choose("type", "Valve", TubeStage.typeNames, 0)
            add("input", "Input", -12...36, 6, .decibels)
            add("bias", "Bias", -1...1, 0, .amount)
            add("tone", "Tone", 1_000...20_000, 20_000, .hertz)
            add("mix", "Mix", 0...1, 1, .amount)
            add("output", "Output", -24...12, 0, .decibels)
        case .busCompressor:
            add("threshold", "Threshold", -48...0, -18, .decibels)
            add("ratio", "Ratio", 1...10, 4, .ratio)
            add("attack", "Attack", 0.0001...0.1, 0.01, .seconds)
            add("release", "Release", 0.02...1.2, 0.3, .seconds)
            add("autoRelease", "Auto Release", 0...1, 0, .boolean)
            add("knee", "Knee", 0...18, 6, .decibels)
            add("detectorHighPass", "Detector Low Cut", 20...350, 60, .hertz)
            choose("circuit", "Circuit", BusCompressor.circuitNames, 0)
            add("mix", "Mix", 0...1, 1, .amount)
            add("makeup", "Makeup", 0...24, 0, .decibels)
        case .tubeEQ:
            add("lowFrequency", "Low Freq", 20...120, 60, .hertz)
            add("lowBoost", "Low Boost", 0...12, 0, .decibels)
            add("lowAttenuation", "Low Atten", 0...12, 0, .decibels)
            add("highFrequency", "High Freq", 3_000...16_000, 10_000, .hertz)
            add("highBoost", "High Boost", 0...12, 0, .decibels)
            add("highQ", "High Q", 0.35...2, 0.7, .ratio)
            add("highCutFrequency", "High Atten Freq", 5_000...20_000, 12_000, .hertz)
            add("highAttenuation", "High Atten", 0...12, 0, .decibels)
            add("drive", "Drive", -12...24, 0, .decibels)
            add("valve", "Valve", 0...1, 1, .amount)
            add("output", "Output", -24...12, 0, .decibels)
        case .valveCompressor:
            add("drive", "Drive", 0...18, 6, .decibels)
            add("threshold", "Threshold", -32...0, -12, .decibels)
            choose("time", "Time", ValveCompressor.timeNames, 2)
            add("midSide", "Mid/Side", 0...1, 0, .boolean)
            add("link", "Link", 0...1, 1, .amount)
            add("mix", "Mix", 0...1, 1, .amount)
            add("makeup", "Makeup", -12...12, 0, .decibels)
        case .consoleChannel:
            choose("circuit", "Circuit", ConsoleChannel.circuitNames, 1)
            add("drive", "Drive", 0...24, 6, .decibels)
            add("even", "Even", 0...1, 0, .amount)
            add("odd", "Odd", 0...1, 0, .amount)
            add("crosstalk", "Crosstalk", -100...(-30), -100, .decibels)
            add("lowCut", "Low Cut", 20...400, 20, .hertz)
            add("low", "Low", -12...12, 0, .decibels)
            add("mid", "Mid", -12...12, 0, .decibels)
            add("midFrequency", "Mid Freq", 200...8_000, 1_000, .hertz)
            add("high", "High", -12...12, 0, .decibels)
            add("output", "Output", -24...12, 0, .decibels)
        case .liveEQ:
            let corners: [Float] = [80, 250, 800, 2_500, 6_000, 12_000]
            for (index, corner) in corners.enumerated() {
                let band = index + 1
                choose("band\(band)Shape", "Band \(band) Shape", LiveEQ.shapeNames, index == 0 ? 1 : index == corners.count - 1 ? 2 : 0)
                add("band\(band)Frequency", "Band \(band) Freq", 20...20_000, corner, .hertz)
                add("band\(band)Gain", "Band \(band) Gain", -18...18, 0, .decibels)
                add("band\(band)Q", "Band \(band) Q", 0.1...10, index == 0 || index == corners.count - 1 ? 0.7071 : 1, .ratio)
                choose("band\(band)Place", "Band \(band) Place", LiveEQ.placeNames, 0)
            }
            add("lowCutFrequency", "Low Cut Freq", 20...20_000, 80, .hertz)
            choose("lowCutSlope", "Low Cut Slope", LiveEQ.slopeNames, 0)
            add("highCutFrequency", "High Cut Freq", 20...20_000, 12_000, .hertz)
            choose("highCutSlope", "High Cut Slope", LiveEQ.slopeNames, 0)
            add("output", "Output", -24...12, 0, .decibels)
        }
        return list
    }
}
