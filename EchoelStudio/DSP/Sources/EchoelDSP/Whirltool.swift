import Foundation

/// Whirltool, the motion filter from Echoelmusic's desktop line, ported to the app (founder
/// 2026-12-03: "fang richtig an zu integrieren"). One unit that moves a sound:
///
/// - **Filter.** A state-variable filter (low, band, high pass or notch) at Cutoff with
///   Resonance, after a soft Drive. Its cutoff moves with a Curve (sine, triangle, ramp, pulse,
///   steps, or 32 drawn points) over a Cycle in note values, by Curve depth in octaves; an
///   envelope of the input (Attack, Release) adds Envelope depth, and the last MIDI note moves it
///   by MIDI tracking.
/// - **Motion mode.** The curve follows the song's beat (`tempo`, `transportRunning`), runs free,
///   or restarts on each MIDI note (`noteOn`).
/// - **Harmony.** Two pitch voices (Voice A, Voice B, in semitones) mixed in by Harmony; Harmony
///   mode sets them to a major or minor third, fifth and octave, or a third that follows the key
///   heard in the input.
/// - **Echo.** A dotted-eighth echo on the song's beat, sent by Echo with Feedback.
/// - **Half-speed slices** replay the last beat at half speed.
/// - **Texture.** A medium (tape, video tape, vinyl) with wow, flutter and noise, chorus or flanger, a
///   frozen loop of the last quarter second, and a stone chamber (vault, cistern, rail tunnel)
///   returned by Stone chamber.
/// - Mix blends the dry input; Bypass fades to the dry input over 5 ms.
///
/// The arithmetic is the desktop plug-in's (`Whirltool/Dsp.h` and `Texture.h`, MIT, Michael
/// Terbuyken), in double precision, so the two sound the same; `WhirltoolTests` holds the C++
/// output as reference. Continuous settings that reach the signal glide over about 8 ms.
///
/// Inputs that are not numbers enter as silence; a state that goes non-finite empties the unit
/// and it starts over from silence, as the desktop plug-in does. Owned by the render thread: set
/// `settings`, `tempo` and `transportRunning`, call `noteOn`, `followTransport` (after those) and
/// `process` from that thread. The buffers are allocated in `init`; nothing allocates after that,
/// provided `settings` is assigned as a whole value: changing one field in place
/// (`unit.settings.cutoff = …`) goes through the property's modify accessor, which allocates for
/// a struct this large (measured with Swift 6.2 at -O). Notes and settings take effect at the
/// start of the next `process` call; a caller that needs them on a sample splits the block there.
public final class Whirltool: @unchecked Sendable {
    public struct Settings: Equatable, Sendable {
        /// Filter cutoff, Hz, 30 … 16000.
        public var cutoff: Double = 2_200
        /// Filter resonance, Q, 0.5 … 9.
        public var resonance: Double = 0.8
        /// The filter: 0 low pass, 1 band pass, 2 high pass, 3 notch (`filterNames`).
        public var filter: Int = 0
        /// The curve that moves the cutoff (`curveNames`); 5 plays `draw`.
        public var curve: Int = 0
        /// How long one cycle of the curve lasts, an index into `cycleNames` (default a quarter).
        public var cycle: Int = 3
        /// How far the curve moves the cutoff, octaves, −5 … 5.
        public var curveDepth: Double = 1
        /// How far the input's envelope moves the cutoff, octaves, −5 … 5.
        public var envelopeDepth: Double = 1
        /// Envelope attack, milliseconds, 1 … 300.
        public var attack: Double = 8
        /// Envelope release, milliseconds, 10 … 2000.
        public var release: Double = 160
        /// How far the last MIDI note moves the cutoff, 0 … 1 (1 follows the keyboard).
        public var midiTracking: Double = 0.5
        /// The first pitch voice, semitones, −24 … 24.
        public var voiceA: Double = 7
        /// The second pitch voice, semitones, −24 … 24.
        public var voiceB: Double = 12
        /// How much of the two voices is mixed in, 0 … 1.
        public var harmony: Double = 0.25
        /// Drive before the filter, dB, 0 … 24.
        public var drive: Double = 1
        /// How much dotted echo is added, 0 … 1.
        public var echo: Double = 0.15
        /// The echo's feedback, 0 … 0.85.
        public var feedback: Double = 0.4
        /// The processed sound against the dry input, 0 … 1.
        public var mix: Double = 0.7
        /// How the curve runs (`motionModeNames`): with the transport, free, or from each note.
        public var motionMode: Int = 0
        /// Fades to the dry input over 5 ms; the processing keeps running underneath.
        public var bypass = false
        /// Replays the last beat in slices at half speed.
        public var halfSpeed = false
        /// The 32 points the Draw curve plays, each 0 … 1.
        public var draw = SIMD32<Double>(repeating: 0.5)
        /// The medium (`mediumNames`): direct, tape, video tape or vinyl.
        public var medium: Int = 0
        /// Modulation effect (`motionEffectNames`): off, chorus or flanger.
        public var motionEffect: Int = 0
        /// How much of medium and modulation effect is heard, 0 … 1.
        public var texture: Double = 0.65
        /// How much stone chamber is returned, 0 … 1.
        public var stoneRoom: Double = 0
        /// Holds the last quarter second as a loop.
        public var freeze = false
        /// Harmony mode (`voicingNames`); anything but Manual sets the two voices itself.
        public var voicing: Int = 0
        /// The chamber (`architectureNames`).
        public var architecture: Int = 0
        /// Wow of the medium, percent, 0 … 150.
        public var wow: Double = 100
        /// Flutter of the medium, percent, 0 … 150.
        public var flutter: Double = 100
        /// Noise of the medium, percent, 0 … 150.
        public var noise: Double = 100

        public init() {}

        /// Every value inside its range; non-finite values take the default.
        public var clamped: Settings {
            let base = Settings()
            func clamp(_ value: Double, _ limits: ClosedRange<Double>, _ fallback: Double) -> Double {
                value.isFinite ? Swift.min(Swift.max(value, limits.lowerBound), limits.upperBound) : fallback
            }
            func choice(_ value: Int, _ last: Int) -> Int { Swift.min(Swift.max(value, 0), last) }
            var s = self
            s.cutoff = clamp(cutoff, 30...16_000, base.cutoff)
            s.resonance = clamp(resonance, 0.5...9, base.resonance)
            s.filter = choice(filter, 3)
            s.curve = choice(curve, 5)
            s.cycle = choice(cycle, 7)
            s.curveDepth = clamp(curveDepth, -5...5, base.curveDepth)
            s.envelopeDepth = clamp(envelopeDepth, -5...5, base.envelopeDepth)
            s.attack = clamp(attack, 1...300, base.attack)
            s.release = clamp(release, 10...2_000, base.release)
            s.midiTracking = clamp(midiTracking, 0...1, base.midiTracking)
            s.voiceA = clamp(voiceA, -24...24, base.voiceA)
            s.voiceB = clamp(voiceB, -24...24, base.voiceB)
            s.harmony = clamp(harmony, 0...1, base.harmony)
            s.drive = clamp(drive, 0...24, base.drive)
            s.echo = clamp(echo, 0...1, base.echo)
            s.feedback = clamp(feedback, 0...0.85, base.feedback)
            s.mix = clamp(mix, 0...1, base.mix)
            s.motionMode = choice(motionMode, 2)
            for i in 0..<32 { s.draw[i] = clamp(draw[i], 0...1, 0.5) }
            s.medium = choice(medium, 3)
            s.motionEffect = choice(motionEffect, 2)
            s.texture = clamp(texture, 0...1, base.texture)
            s.stoneRoom = clamp(stoneRoom, 0...1, base.stoneRoom)
            s.voicing = choice(voicing, 4)
            s.architecture = choice(architecture, 2)
            s.wow = clamp(wow, 0...150, base.wow)
            s.flutter = clamp(flutter, 0...150, base.flutter)
            s.noise = clamp(noise, 0...150, base.noise)
            return s
        }

        // The names of the choices, index 0 first. Stored by index: never reorder.
        public static let filterNames = ["Low pass", "Band pass", "High pass", "Notch"]
        public static let curveNames = ["Sine", "Triangle", "Ramp", "Pulse", "Steps", "Draw"]
        public static let cycleNames = [
            "1/16", "1/8 triplet", "1/8", "1/4", "Dotted quarter", "1 bar (4 beats)", "2 bars (8 beats)",
            "4 bars (16 beats)",
        ]
        public static let motionModeNames = ["Transport sync", "Free running", "MIDI retrigger"]
        public static let mediumNames = ["Direct", "Tape", "Video tape", "Vinyl playback"]
        public static let motionEffectNames = ["Off", "Chorus", "Flanger"]
        public static let voicingNames = ["Manual", "Major third", "Minor third", "Fifth and octave", "Auto diatonic"]
        public static let architectureNames = ["Stone vault", "Cistern", "Rail tunnel"]
    }

    /// The desktop plug-in's factory presets, index 0 first.
    public static let factoryPresetNames = [
        "Init", "Turnstile", "Switchyard", "Tessellate", "Submerged", "Whirlpool", "Freezer", "Stone Vault",
        "Spool", "Night Rental", "Runout", "Compass", "Prism", "Eclipse", "Parallax", "Bathysphere",
        "Reservoir", "Platform Zero",
    ]

    /// The settings of factory preset `index` (`factoryPresetNames`); the defaults outside the list.
    public static func factoryPreset(_ index: Int) -> Settings {
        var s = Settings()
        switch index {
        case 1:
            s.curve = 3; s.cycle = 0; s.drive = 8; s.harmony = 0; s.curveDepth = 2
        case 2:
            s.echo = 0.6; s.feedback = 0.6; s.voiceB = -12; s.cycle = 5; s.cutoff = 1_200
        case 3:
            s.filter = 1; s.curve = 5; s.curveDepth = 3; s.resonance = 3; s.cycle = 6; s.harmony = 0.55
            for i in 0..<32 {
                let x = Double(i)
                s.draw[i] = 0.5 + 0.48 * Foundation.sin(0.7 * x + Foundation.sin(x))
            }
        case 4:
            s.halfSpeed = true; s.voiceA = -12; s.voiceB = 7; s.harmony = 0.12; s.filter = 0; s.cutoff = 850
            s.curveDepth = 0.35; s.cycle = 6; s.envelopeDepth = 0.3; s.echo = 0.22; s.feedback = 0.38; s.mix = 1
        default:
            break
        }
        guard index >= 5 && index < factoryPresetNames.count else { return s }
        s.cutoff = 8_000; s.curveDepth = 0.25; s.envelopeDepth = 0; s.mix = 0.85; s.harmony = 0
        switch index {
        case 5: s.motionEffect = 2; s.echo = 0.45; s.cycle = 6; s.texture = 0.95
        case 6: s.freeze = true; s.stoneRoom = 0.5; s.voicing = 3; s.harmony = 0.4
        case 7: s.stoneRoom = 0.95; s.echo = 0; s.cutoff = 14_500
        case 8: s.medium = 1; s.motionEffect = 1; s.texture = 0.6
        case 9: s.medium = 2; s.texture = 0.95; s.cutoff = 3_200
        case 10: s.medium = 3; s.texture = 0.9; s.cutoff = 7_200
        case 11: s.voicing = 4; s.harmony = 0.65; s.stoneRoom = 0.25
        case 12: s.voicing = 1; s.harmony = 0.7; s.motionEffect = 1
        case 13: s.voicing = 2; s.harmony = 0.75; s.cycle = 5; s.echo = 0.5
        case 14: s.motionEffect = 1; s.voiceA = -0.12; s.voiceB = 0.12; s.harmony = 0.55
        case 15: s.medium = 1; s.stoneRoom = 0.8; s.halfSpeed = true; s.cutoff = 1_200
        case 16: s.architecture = 1; s.stoneRoom = 0.95; s.cutoff = 6_500
        case 17: s.architecture = 2; s.stoneRoom = 0.85; s.motionEffect = 2
        default: break
        }
        return s
    }

    // The desktop plug-in's parameter ids, which index `target` and `current`.
    private enum ID {
        static let cut = 0, res = 1, filter = 2, curve = 3, rate = 4, depth = 5, env = 6, attack = 7
        static let release = 8, midi = 9, pitch1 = 10, pitch2 = 11, harmony = 12, drive = 13, delay = 14
        static let feedback = 15, mix = 16, mode = 17, bypass = 18, halfSpeedSlices = 19, draw = 20
        static let media = 52, motionFX = 53, textureMix = 54, stoneRoom = 55, freeze = 56, voicing = 57
        static let spaceModel = 58, wow = 59, flutter = 60, noise = 61, count = 62
    }

    /// One cycle of the curve, in beats, per `cycle` index. Computed from an initialiser: the
    /// render thread reads it, a stored static is made on first use behind a lock, and an array
    /// literal allocates.
    private static var beats: SIMD8<Double> { SIMD8(0.25, 1.0 / 3, 0.5, 1, 1.5, 4, 8, 16) }

    /// A state that feeds back, at rest: below 1e-30 it is zero. A loop that only decays would
    /// otherwise run on in subnormal numbers, which cost several times the arithmetic and never
    /// reach zero; the desktop plug-in sets the processor's flush-to-zero mode instead.
    @inline(__always)
    static func rest(_ x: Double) -> Double { Swift.abs(x) < 1e-30 ? 0 : x }

    /// A buffer of doubles allocated once and zeroed in place.
    private struct Buffer {
        let data: UnsafeMutablePointer<Double>
        let size: Int

        init(_ size: Int) {
            self.size = size
            data = .allocate(capacity: size)
            data.initialize(repeating: 0, count: size)
        }

        func clear() { data.update(repeating: 0, count: size) }
        /// Whether every sample is exactly zero.
        var isEmpty: Bool { (0..<size).allSatisfy { data[$0] == 0 } }
        func free() { data.deallocate() }

        subscript(index: Int) -> Double {
            get { data[index] }
            nonmutating set { data[index] = newValue }
        }

        /// The desktop engine's `read`: `delay` samples behind `write`, linear between samples.
        func read(_ write: Int, _ delay: Double) -> Double {
            var p = Double(write) - delay
            if p < 0 { p += Double(size) }
            let i = Swift.min(Swift.max(Int(p), 0), size - 1)
            return data[i] + (p - Double(i)) * (data[(i + 1) % size] - data[i])
        }
    }

    public let sampleRate: Double
    public var settings: Settings {
        didSet {
            let held = settings.clamped
            // Assigning inside its own didSet does not call the observer again: write the
            // targets here, for the clamped values too.
            if held != settings { settings = held }
            writeTargets()
        }
    }
    /// The song's tempo in BPM; 20 … 500 is used, 120 when it is not a number.
    public var tempo: Double = 120
    /// Whether the song plays; in Transport sync the curve stands while it does not.
    public var transportRunning = true
    /// The last MIDI note, 0 … 127, which MIDI tracking follows (60 leaves the cutoff where it
    /// is); a value that is not a number is 60.
    public var note: Double = 60 {
        didSet {
            if !(note >= 0 && note <= 127) { note = note.isFinite ? Self.clamp(note, 0, 127) : 60 }
        }
    }
    /// How often a non-finite state emptied the unit since `init`, for a diagnostic.
    public private(set) var recoveries = 0

    private let target: UnsafeMutablePointer<Double>
    private let current: UnsafeMutablePointer<Double>
    private let smoothed: UnsafeMutablePointer<Bool>
    private let texture: Texture
    private let tonality: Tonality
    private var history: (Buffer, Buffer)
    private var echoLine: (Buffer, Buffer)
    private var slice: (Buffer, Buffer)
    private var glide = 1.0, bypassStep = 1.0
    private var phase = 0.0, envelope = 0.0, cutoff = 2_200.0, bypassMix = 0.0, slicePhase = 0.0
    private var primed = false
    private var grain = SIMD2<Double>.zero, s1 = SIMD2<Double>.zero, s2 = SIMD2<Double>.zero
    private var pos = 0, ep = 0, slicePos = 0
    private var wasFollowing = false, lastCycle = -1, expectedBeat = 0.0

    public init(sampleRate: Double, settings: Settings = Settings()) {
        // The lines hold about 100 bytes for each hertz: a rate past any converter's is not taken.
        let rate = sampleRate >= 1_000 && sampleRate <= 1_536_000 ? sampleRate : 48_000
        self.sampleRate = rate
        self.settings = settings.clamped
        target = .allocate(capacity: ID.count)
        target.initialize(repeating: 0, count: ID.count)
        current = .allocate(capacity: ID.count)
        current.initialize(repeating: 0, count: ID.count)
        smoothed = .allocate(capacity: ID.count)
        smoothed.initialize(repeating: false, count: ID.count)
        for id in [ID.res, ID.depth, ID.env, ID.midi, ID.harmony, ID.drive, ID.delay, ID.feedback, ID.mix,
                   ID.textureMix, ID.stoneRoom, ID.wow, ID.flutter, ID.noise] {
            smoothed[id] = true
        }
        texture = Texture(sampleRate: rate)
        tonality = Tonality(sampleRate: rate)
        history = (Buffer(Int(rate * 0.09) + 8), Buffer(Int(rate * 0.09) + 8))
        echoLine = (Buffer(Int(rate * 2.3) + 8), Buffer(Int(rate * 2.3) + 8))
        slice = (Buffer(Int(rate * 3) + 8), Buffer(Int(rate * 3) + 8))
        glide = -Foundation.expm1(-1 / (0.008 * rate))
        bypassStep = 1 / (0.005 * rate)
        writeTargets()
    }

    deinit {
        target.deallocate()
        current.deallocate()
        smoothed.deallocate()
        history.0.free(); history.1.free()
        echoLine.0.free(); echoLine.1.free()
        slice.0.free(); slice.1.free()
    }

    /// Back to the state right after `init`; the settings, tempo and transport stay.
    public func reset() {
        history.0.clear(); history.1.clear()
        echoLine.0.clear(); echoLine.1.clear()
        slice.0.clear(); slice.1.clear()
        phase = 0; envelope = 0; note = 60; cutoff = 2_200; bypassMix = 0; slicePhase = 0
        primed = false
        grain = .zero; s1 = .zero; s2 = .zero
        pos = 0; ep = 0; slicePos = 0
        wasFollowing = false; lastCycle = -1; expectedBeat = 0
        current.update(repeating: 0, count: ID.count)
        texture.clear()
        tonality.reset()
    }

    /// Test hook: puts a NaN into the filter state, as a numerical fault would.
    func poison() { s1[0] = .nan }

    /// Test hook: whether every state that feeds back has come to rest at exactly zero. It reads
    /// the lines whole: never on the render thread.
    var isAtRest: Bool {
        envelope == 0 && s1 == .zero && s2 == .zero && echoLine.0.isEmpty && echoLine.1.isEmpty && texture.isAtRest
    }

    /// A MIDI note-on: MIDI tracking follows it, and in MIDI retrigger the curve starts over.
    public func noteOn(_ pitch: Int) {
        note = Double(Swift.min(Swift.max(pitch, 0), 127))
        if settings.motionMode == 2 { phase = 0 }
    }

    /// Call once per block before `process` in Transport sync: sets the curve and the half-speed
    /// slices to the host's position when playback starts, the cycle changes, or the position
    /// jumps (loop, locate); otherwise they run on. `beat` is the position at the block start in
    /// quarter notes, nil when the host gives none.
    public func followTransport(playing: Bool, beat: Double?, frames: Int) {
        let bpm = Self.usable(tempo)
        let beatsPerSample = bpm / (60 * sampleRate)
        var position = 0.0, valid = false
        if let beat, beat.isFinite {
            position = beat
            valid = true
        }
        let cycle = settings.motionMode == 0 ? settings.cycle : -1
        let following = playing && valid && cycle >= 0
        let jump = following && (!wasFollowing || cycle != lastCycle
            || !(Swift.abs(position - expectedBeat) <= 0.5 * beatsPerSample))
        wasFollowing = following
        lastCycle = cycle
        expectedBeat = position + Double(Swift.max(0, frames)) * beatsPerSample
        if jump {
            phase = Self.wrap(position / Self.beats[cycle])
            slicePhase = Self.wrap(position)
        }
    }

    /// Render thread: processes `frames` samples in place. The envelope listens to the input.
    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        let bpm = Self.usable(tempo)
        var poisoned = false
        for frame in 0..<Swift.max(frames, 0) {
            let l = Self.input(Double(left[frame])), r = Self.input(Double(right[frame]))
            let key = Self.larger(Swift.abs(l), Swift.abs(r))
            let y = tick(l, r, key: key, tempo: bpm, running: transportRunning)
            if !y.left.isFinite || !y.right.isFinite { poisoned = true }
            left[frame] = Float(Self.guarded(y.left))
            right[frame] = Float(Self.guarded(y.right))
        }
        // A non-finite state would stay silent from here on: start over from silence instead.
        if poisoned {
            reset()
            recoveries += 1
        }
    }

    /// The last applied filter frequency, not the knob's base cutoff. Read by the same
    /// render producer that just processed this instance; cross-thread readers use the AU snapshot.
    public var currentCutoffHz: Float? {
        guard cutoff.isFinite else { return nil }
        return Float(Self.clamp(cutoff, 20, 0.43 * sampleRate))
    }

    /// One stereo sample, in double precision: the desktop engine's `tick`, with `key` the level
    /// the envelope follows and `tempo` already within 20 … 500.
    func tick(_ inLeft: Double, _ inRight: Double, key: Double, tempo: Double, running: Bool)
        -> (left: Double, right: Double) {
        follow()
        let v = current
        let fs = sampleRate
        let dry = SIMD2(inLeft, inRight)
        var x = dry
        let voicing = Int(v[ID.voicing])
        if voicing == 4 { tonality.tick((x[0] + x[1]) * 0.5) }
        var shift = SIMD2(v[ID.pitch1], v[ID.pitch2])
        if voicing != 0 {
            shift[0] = voicing == 1 ? 4 : voicing == 2 ? 3 : voicing == 3 ? 7 : Double(tonality.third())
            shift[1] = (voicing == 3 || (voicing == 4 && !tonality.confident)) ? 12 : 7
        }
        texture.setSpace(Int(v[ID.spaceModel]))
        x = texture.tick(x, media: Int(v[ID.media]), motion: Int(v[ID.motionFX]), amount: v[ID.textureMix],
                         space: v[ID.stoneRoom], hold: v[ID.freeze] > 0.5, wow: v[ID.wow] * 0.01,
                         fast: v[ID.flutter] * 0.01, noiseLevel: v[ID.noise] * 0.01)
        let k = -Foundation.expm1(-1_000 / (fs * (key > envelope ? v[ID.attack] : v[ID.release])))
        envelope = Self.rest(envelope + k * (key - envelope))
        let curve = curveValue(phase)
        if running || Int(v[ID.mode]) != 0 {
            phase = Self.wrap(phase + tempo / (60 * fs * Self.beats[Int(v[ID.rate])]))
        }
        let reach = (envelope < 1 ? envelope : 1) * v[ID.env]
        let goal = v[ID.cut] * Foundation.exp2(curve * v[ID.depth] + reach + (note - 60) / 12 * v[ID.midi])
        cutoff += (1 - Foundation.exp(-1 / (0.003 * fs))) * (Self.clamp(goal, 20, 0.43 * fs) - cutoff)
        let g = Foundation.tan(3.141592654 * Self.clamp(cutoff, 20, 0.43 * fs) / fs)
        let d = 1 / v[ID.res]
        let drive = Foundation.pow(10, v[ID.drive] / 20)
        let window = 0.055 * fs
        let fade = bypassMix * bypassMix * (3 - 2 * bypassMix)
        let filterType = Int(v[ID.filter])
        var out = SIMD2<Double>.zero
        for c in 0..<2 {
            let sliceLine = c == 0 ? slice.0 : slice.1
            let historyLine = c == 0 ? history.0 : history.1
            let echoBuffer = c == 0 ? echoLine.0 : echoLine.1
            sliceLine[slicePos] = x[c]
            var source = x[c]
            if v[ID.halfSpeedSlices] > 0.5 {
                let period = 60 * fs / tempo
                let elapsed = slicePhase * period
                let now = sliceLine.read(slicePos, 2 + 0.5 * elapsed)
                let held = elapsed / (0.005 * fs)
                let blend = held < 1 ? held : 1
                source = Self.lerp(sliceLine.read(slicePos, 2 + 0.5 * (elapsed + period)), now, blend)
            }
            let z = Foundation.tanh(source * drive) / drive
            let bp = (s1[c] + g * (z - s2[c])) / (1 + g * (g + d))
            let lp = s2[c] + g * bp
            s1[c] = Self.rest(2 * bp - s1[c])
            s2[c] = Self.rest(2 * lp - s2[c])
            let hp = z - d * bp - lp
            let f: Double
            switch filterType {
            case 0: f = lp
            case 1: f = bp
            case 2: f = hp
            default: f = hp + lp
            }
            historyLine[pos] = f
            var voices = 0.0
            for j in 0..<2 {
                let a = grain[j], b = Self.wrap(a + 0.5)
                let w = 0.5 - 0.5 * Foundation.cos(6.283185307 * a)
                voices += shift[j] == 0
                    ? f
                    : w * historyLine.read(pos, 2 + a * window) + (1 - w) * historyLine.read(pos, 2 + b * window)
            }
            let wet = Self.lerp(f, 0.5 * voices, v[ID.harmony])
            let longest = Double(echoBuffer.size - 2), lag = 45 * fs / tempo
            let repeated = echoBuffer.read(ep, lag < longest ? lag : longest)
            echoBuffer[ep] = Self.rest(wet + repeated * v[ID.feedback])
            // The wet path runs on every sample, so filter, pitch and echo stay continuous; at
            // Mix 0 and once the bypass fade has settled the output is the dry input itself.
            out[c] = Self.crossfade(Self.crossfade(dry[c], wet + repeated * v[ID.delay], v[ID.mix]), dry[c], fade)
        }
        for j in 0..<2 {
            grain[j] = Self.wrap(grain[j] + (1 - Foundation.exp2(shift[j] / 12)) / window)
        }
        slicePhase = Self.wrap(slicePhase + tempo / (60 * fs))
        pos = (pos + 1) % history.0.size
        slicePos = (slicePos + 1) % slice.0.size
        ep = (ep + 1) % echoLine.0.size
        return (out[0], out[1])
    }

    // MARK: - Parameters

    /// Writes the settings into `target` in the desktop engine's units.
    private func writeTargets() {
        let s = settings
        target[ID.cut] = s.cutoff
        target[ID.res] = s.resonance
        target[ID.filter] = Double(s.filter)
        target[ID.curve] = Double(s.curve)
        target[ID.rate] = Double(s.cycle)
        target[ID.depth] = s.curveDepth
        target[ID.env] = s.envelopeDepth
        target[ID.attack] = s.attack
        target[ID.release] = s.release
        target[ID.midi] = s.midiTracking
        target[ID.pitch1] = s.voiceA
        target[ID.pitch2] = s.voiceB
        target[ID.harmony] = s.harmony
        target[ID.drive] = s.drive
        target[ID.delay] = s.echo
        target[ID.feedback] = s.feedback
        target[ID.mix] = s.mix
        target[ID.mode] = Double(s.motionMode)
        target[ID.bypass] = s.bypass ? 1 : 0
        target[ID.halfSpeedSlices] = s.halfSpeed ? 1 : 0
        for i in 0..<32 { target[ID.draw + i] = s.draw[i] }
        target[ID.media] = Double(s.medium)
        target[ID.motionFX] = Double(s.motionEffect)
        target[ID.textureMix] = s.texture
        target[ID.stoneRoom] = s.stoneRoom
        target[ID.freeze] = s.freeze ? 1 : 0
        target[ID.voicing] = Double(s.voicing)
        target[ID.spaceModel] = Double(s.architecture)
        target[ID.wow] = s.wow
        target[ID.flutter] = s.flutter
        target[ID.noise] = s.noise
    }

    /// Moves `current` one sample toward `target`; the first call after `init` or `reset` adopts it.
    private func follow() {
        let bypassed = target[ID.bypass] > 0.5
        if !primed {
            current.update(from: target, count: ID.count)
            bypassMix = bypassed ? 1 : 0
            primed = true
            return
        }
        if bypassed {
            let next = bypassMix + bypassStep
            bypassMix = next < 1 ? next : 1
        } else {
            let next = bypassMix - bypassStep
            bypassMix = 0 < next ? next : 0
        }
        for i in 0..<ID.count {
            guard smoothed[i] else {
                current[i] = target[i]
                continue
            }
            let step = target[i] - current[i]
            current[i] = Swift.abs(step) < 1e-9 ? target[i] : current[i] + glide * step
        }
    }

    private func curveValue(_ p: Double) -> Double {
        let point = Int(32 * p)
        let u = 32 * p - Double(point)
        switch Int(current[ID.curve]) {
        case 0: return Foundation.sin(6.283185307 * p)
        case 1: return 1 - 4 * Swift.abs(p - 0.5)
        case 2: return 2 * p - 1
        case 3: return p < 0.5 ? 1 : -1
        case 4: return Foundation.floor(p * 4) * 2 / 3 - 1
        default:
            // At a phase of exactly 1 (a host position a hair below a cycle start wraps to it) the
            // desktop engine reads one past the last point, into the next parameter; the curve
            // wraps, so here that is point 0 again.
            let here = Swift.min(Swift.max(point, 0), 32) % 32
            return 2 * Self.lerp(current[ID.draw + here], current[ID.draw + (here + 1) % 32], u) - 1
        }
    }

    // MARK: - Arithmetic as the desktop plug-in writes it

    static func wrap(_ x: Double) -> Double { x - Foundation.floor(x) }

    private static func usable(_ bpm: Double) -> Double { bpm.isFinite ? clamp(bpm, 20, 500) : 120 }

    /// A host sample as the engine takes it: finite, within ±32.
    private static func input(_ x: Double) -> Double { x.isFinite ? clamp(x, -32, 32) : 0 }

    /// A sample as it leaves for the host: finite, within ±32, otherwise silence.
    private static func guarded(_ y: Double) -> Double { y.isFinite ? clamp(y, -32, 32) : 0 }

    /// `std::max(a, b)`: `a < b ? b : a`.
    private static func larger(_ a: Double, _ b: Double) -> Double { a < b ? b : a }

    /// `std::clamp`.
    static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        value < low ? low : (high < value ? high : value)
    }

    /// `std::lerp` as libstdc++ writes it: exact at both ends and monotonic.
    static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        if (a <= 0 && b >= 0) || (a >= 0 && b <= 0) { return t * b + (1 - t) * a }
        if t == 1 { return b }
        let x = a + t * (b - a)
        return (t > 1) == (b > a) ? (b < x ? x : b) : (x < b ? x : b)
    }

    /// A crossfade whose ends are branches: t ≤ 0 is `a`, t ≥ 1 is `b`, exactly.
    private static func crossfade(_ a: Double, _ b: Double, _ t: Double) -> Double {
        t <= 0 ? a : t >= 1 ? b : lerp(a, b, t)
    }
}

// MARK: - Key estimate

extension Whirltool {
    /// Windowed pitch-class energies followed by a slowly integrating key estimate (the desktop
    /// `Tonality`). Confidence gates keep sparse or ambiguous material on neutral intervals.
    final class Tonality {
        private static let tau = 6.283185307179586
        private static let major: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
        private static let minorProfile: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
        private let fs: Double
        private let coeff: UnsafeMutablePointer<Double>
        private let prev: UnsafeMutablePointer<Double>
        private let older: UnsafeMutablePointer<Double>
        private let energy: UnsafeMutablePointer<Double>
        private let now: UnsafeMutablePointer<Double>
        private let profiles: UnsafeMutablePointer<Double>
        private let stride: Int, window: Int, filter: Double
        private var sub = 0, n = 0, root = 0, note = 0
        private var minor = false
        private(set) var confident = false
        private var low = 0.0

        init(sampleRate fs: Double) {
            self.fs = fs
            stride = Swift.max(1, Int((fs / 4_000).rounded(.toNearestOrAwayFromZero)))
            let rate = fs / Double(stride)
            window = Swift.max(64, Int(rate * 0.25))
            filter = -Foundation.expm1(-Self.tau * Swift.min(850, rate * 0.35) / fs)
            coeff = .allocate(capacity: 36)
            for i in 0..<36 {
                (coeff + i).initialize(to: 2 * Foundation.cos(Self.tau * 130.81278 * Foundation.exp2(Double(i) / 12) / rate))
            }
            prev = .allocate(capacity: 36)
            prev.initialize(repeating: 0, count: 36)
            older = .allocate(capacity: 36)
            older.initialize(repeating: 0, count: 36)
            energy = .allocate(capacity: 12)
            energy.initialize(repeating: 0, count: 12)
            now = .allocate(capacity: 12)
            now.initialize(repeating: 0, count: 12)
            profiles = .allocate(capacity: 24)
            for i in 0..<12 {
                (profiles + i).initialize(to: Self.major[i])
                (profiles + 12 + i).initialize(to: Self.minorProfile[i])
            }
        }

        deinit {
            coeff.deallocate(); prev.deallocate(); older.deallocate()
            energy.deallocate(); now.deallocate(); profiles.deallocate()
        }

        func reset() {
            prev.update(repeating: 0, count: 36)
            older.update(repeating: 0, count: 36)
            energy.update(repeating: 0, count: 12)
            sub = 0; n = 0; root = 0; note = 0
            minor = false; confident = false; low = 0
        }

        func tick(_ x: Double) {
            low += filter * (x - low)
            sub += 1
            if sub < stride { return }
            sub = 0
            let weighted = low * (0.5 - 0.5 * Foundation.cos(Self.tau * Double(n) / Double(window)))
            for i in 0..<36 {
                let y = weighted + coeff[i] * prev[i] - older[i]
                older[i] = prev[i]
                prev[i] = y
            }
            n += 1
            if n < window { return }
            n = 0
            now.update(repeating: 0, count: 12)
            for i in 0..<36 {
                let power = prev[i] * prev[i] + older[i] * older[i] - coeff[i] * prev[i] * older[i]
                now[i % 12] += Foundation.sqrt(0 < power ? power : 0) / Double(window)
            }
            prev.update(repeating: 0, count: 36)
            older.update(repeating: 0, count: 36)
            var loudest = 0
            for i in 1..<12 where now[loudest] < now[i] { loudest = i }
            note = loudest
            var total = 0.0
            for i in 0..<12 {
                energy[i] = 0.90 * energy[i] + 0.10 * now[i]
                total += energy[i]
            }
            var first = -100.0, second = -100.0, best = 0
            for k in 0..<24 {
                var score = 0.0, norm = 0.0
                let mean = k < 12 ? 3.4825 : 3.70917
                for i in 0..<12 {
                    let weight = profiles[(k / 12) * 12 + (12 + i - k % 12) % 12] - mean
                    score += weight * energy[i]
                    norm += weight * weight
                }
                score /= Foundation.sqrt(norm) * (1e-9 < total ? total : 1e-9)
                if score > first {
                    second = first
                    first = score
                    best = k
                } else {
                    second = second < score ? score : second
                }
            }
            confident = total > 0.008 && first - second > 0.018
            if confident {
                root = best % 12
                minor = best >= 12
            }
        }

        /// The diatonic third above the last loudest pitch class, in semitones; 7 when unsure.
        func third() -> Int {
            guard confident else { return 7 }
            let degree = (12 + note - root) % 12
            for i in 0..<7 where Self.step(minor, i) == degree {
                return (12 + Self.step(minor, (i + 2) % 7) - degree) % 12
            }
            return 7
        }

        private static func step(_ minor: Bool, _ index: Int) -> Int {
            switch index {
            case 0: 0
            case 1: 2
            case 2: minor ? 3 : 4
            case 3: 5
            case 4: 7
            case 5: minor ? 8 : 9
            default: minor ? 10 : 11
            }
        }
    }
}

// MARK: - Texture

extension Whirltool {
    /// Medium, modulation effect, freeze loop and stone chamber (the desktop `Texture`).
    final class Texture {
        private static let tau = 6.283185307179586
        private let fs: Double
        private let loopSize: Int
        private var line: (Buffer, Buffer)
        private var loop: (Buffer, Buffer)
        private var room: (Buffer, Buffer, Buffer, Buffer)
        private let walls: Buffer
        private var phase = 0.0, drift = 0.0, flutter = 0.0, damping = 0.2
        private var pos = 0, loopPos = 0, freezePos = 0, filled = 0, wp = 0
        private var frozen = false
        private var loopEnergy = 0.0
        private var seed: UInt32 = 1
        private var cursor = SIMD4<Int>.zero, pathLength = SIMD4<Int>.zero
        private var spaceType = -1
        private var reflect = 0.83
        private var damp = SIMD4<Double>.zero
        private var tone = SIMD2<Double>.zero
        private var taps = (SIMD8<Int>.zero, SIMD8<Int>.zero)

        init(sampleRate fs: Double) {
            self.fs = fs
            let lineSize = Int(0.08 * fs) + 8
            line = (Buffer(lineSize), Buffer(lineSize))
            loopSize = Swift.max(4, Int(0.25 * fs))
            loop = (Buffer(loopSize), Buffer(loopSize))
            let roomSize = Swift.max(2, Int(fs * 0.19))
            room = (Buffer(roomSize), Buffer(roomSize), Buffer(roomSize), Buffer(roomSize))
            walls = Buffer(Swift.max(4, Int(fs * 0.4)))
            setSpace(0)
        }

        deinit {
            line.0.free(); line.1.free(); loop.0.free(); loop.1.free()
            room.0.free(); room.1.free(); room.2.free(); room.3.free()
            walls.free()
        }

        /// Silence in place; the room is set up again as type 0.
        func clear() {
            line.0.clear(); line.1.clear(); loop.0.clear(); loop.1.clear()
            room.0.clear(); room.1.clear(); room.2.clear(); room.3.clear()
            walls.clear()
            phase = 0; drift = 0; flutter = 0; damping = 0.2
            pos = 0; loopPos = 0; freezePos = 0; filled = 0; wp = 0
            frozen = false; loopEnergy = 0; seed = 1
            cursor = .zero; pathLength = .zero; spaceType = -1; reflect = 0.83
            damp = .zero; tone = .zero; taps = (.zero, .zero)
            setSpace(0)
        }

        /// Test hook: whether every state that feeds back is exactly zero (`Whirltool.isAtRest`).
        var isAtRest: Bool {
            tone == .zero && damp == .zero && line.0.isEmpty && line.1.isEmpty
                && room.0.isEmpty && room.1.isEmpty && room.2.isEmpty && room.3.isEmpty
        }

        private func roomLine(_ i: Int) -> Buffer {
            switch i {
            case 0: room.0
            case 1: room.1
            case 2: room.2
            default: room.3
            }
        }

        func setSpace(_ type: Int) {
            guard type != spaceType, (0...2).contains(type) else { return }
            spaceType = type
            // SIMD initialisers, never array literals: this runs on the render thread when the
            // architecture changes, and a literal allocates unless the optimizer removes it.
            let paths: SIMD4<Double>, dimensions: SIMD3<Double>
            switch type {
            case 1:
                paths = SIMD4(0.0587, 0.0781, 0.0929, 0.1073)
                dimensions = SIMD3(18, 14, 8)
            case 2:
                paths = SIMD4(0.0269, 0.0451, 0.1327, 0.1777)
                dimensions = SIMD3(44, 5, 4)
            default:
                paths = SIMD4(0.0311, 0.0413, 0.0539, 0.0697)
                dimensions = SIMD3(10.4, 5.2, 5.8)
            }
            for i in 0..<4 {
                let length = Int(fs * paths[i])
                pathLength[i] = Swift.min(Swift.max(length, 2), roomLine(i).size)
                cursor[i] %= pathLength[i]
            }
            let source = SIMD3<Double>(2.2, 1.8, 1.4)
            reflect = type == 1 ? 0.91 : type == 2 ? 0.76 : 0.83
            for c in 0..<2 {
                for wall in 0..<6 {
                    let receiver = SIMD3<Double>(6.8, 2.5 + (c != 0 ? 0.15 : -0.15), 1.6)
                    var square = 0.0
                    for axis in 0..<3 {
                        let mirror = axis != wall / 2
                            ? source[axis]
                            : wall % 2 != 0 ? 2 * dimensions[axis] - source[axis] : -source[axis]
                        square += Foundation.pow(mirror - receiver[axis], 2)
                    }
                    let tap = Swift.min(Swift.max(Int(fs * Foundation.sqrt(square) / 343), 1), walls.size - 1)
                    if c == 0 { taps.0[wall] = tap } else { taps.1[wall] = tap }
                }
            }
            let hz: Double = type == 1 ? 1_900 : type == 2 ? 4_200 : 2_800
            damping = -Foundation.expm1(-Self.tau * hz / fs)
        }

        private func delay(_ buffer: Buffer, _ samples: Double) -> Double {
            var p = Double(pos) - Whirltool.clamp(samples, 1, Double(buffer.size - 2))
            if p < 0 { p += Double(buffer.size) }
            let i = Swift.min(Swift.max(Int(p), 0), buffer.size - 1)
            return Whirltool.lerp(buffer[i], buffer[(i + 1) % buffer.size], p - Double(i))
        }

        func tick(_ input: SIMD2<Double>, media: Int, motion: Int, amount: Double, space: Double, hold wanted: Bool,
                  wow: Double, fast: Double, noiseLevel: Double) -> SIMD2<Double> {
            var x = input
            let hold = wanted && filled >= loopSize && loopEnergy > 1e-9
            if hold && !frozen { freezePos = loopPos }
            frozen = hold
            if hold {
                let overlap = Swift.max(1, loopSize / 16)
                for c in 0..<2 {
                    let buffer = c == 0 ? loop.0 : loop.1
                    x[c] = buffer[freezePos]
                    let offset = (freezePos + loopSize - loopPos) % loopSize
                    if offset >= loopSize - overlap {
                        let j = offset - (loopSize - overlap)
                        x[c] = Whirltool.lerp(x[c], buffer[(loopPos + j) % loopSize], Double(j) / Double(overlap))
                    }
                }
                freezePos = (freezePos + 1) % loopSize
                if freezePos == loopPos { freezePos = (loopPos + overlap) % loopSize }
            } else {
                for c in 0..<2 {
                    let buffer = c == 0 ? loop.0 : loop.1
                    let old = buffer[loopPos]
                    loopEnergy += x[c] * x[c] - old * old
                    buffer[loopPos] = x[c]
                }
                filled = loopEnergy > 1e-9 ? Swift.min(loopSize, filled + 1) : 0
                loopPos = (loopPos + 1) % loopSize
            }
            phase += (motion == 2 ? 0.16 : 0.55) / fs
            drift += 0.65 / fs
            flutter += 6.3 / fs
            phase -= Foundation.floor(phase)
            drift -= Foundation.floor(drift)
            flutter -= Foundation.floor(flutter)
            seed = 1_664_525 &* seed &+ 1_013_904_223
            let noise = Double(seed) / 4_294_967_296 - 0.5
            let crackle = media == 3 && seed < 1_800_000 ? noise * 0.18 : 0
            for c in 0..<2 {
                let buffer = c == 0 ? line.0 : line.1
                let wave = Foundation.sin(Self.tau * (phase + Double(c) * 0.22))
                let sweep = motion == 2 ? 0.0017 + 0.0014 * wave : 0.016 + 0.005 * wave
                let delayed = motion != 0 ? delay(buffer, sweep * fs) : 0
                buffer[pos] = Whirltool.rest(x[c] + (motion == 2 ? 0.47 * amount * delayed : 0))
                var y = motion != 0 ? Whirltool.lerp(x[c], 0.55 * x[c] + 0.55 * delayed, amount) : x[c]
                if media != 0 {
                    let wobble = 0.003 + 0.0017 * wow * Foundation.sin(Self.tau * drift)
                        + 0.00022 * fast * Foundation.sin(Self.tau * flutter)
                    let z = delay(buffer, wobble * fs)
                    let hz: Double = media == 2 ? 3_600 : media == 3 ? 7_800 : 11_000
                    tone[c] = Whirltool.rest(tone[c] - Foundation.expm1(-Self.tau * hz / fs) * (z - tone[c]))
                    let push = media == 1 ? 1.8 : 1.3
                    let color = Foundation.tanh(tone[c] * push) / push
                    let lift = Foundation.sin(Self.tau * drift)
                    let drop = media == 2 ? 1 - 0.3 * Foundation.pow(0 < lift ? lift : 0, 18) : 1
                    y += amount * (drop * color + noiseLevel * (noise * (media == 2 ? 0.003 : 0.0003) + crackle) - x[c])
                }
                x[c] = y
            }
            pos = (pos + 1) % line.0.size
            var sum = 0.0
            for i in 0..<4 {
                damp[i] = Whirltool.rest(damp[i] + damping * (roomLine(i)[cursor[i]] - damp[i]))
                sum += damp[i]
            }
            for i in 0..<4 {
                roomLine(i)[cursor[i]] = Whirltool.rest(0.35 * x[i % 2] + reflect * (damp[i] - 0.5 * sum))
                cursor[i] = (cursor[i] + 1) % pathLength[i]
            }
            walls[wp] = 0.5 * (x[0] + x[1])
            var reflections = SIMD2(damp[0] - damp[1], damp[2] - damp[3])
            for c in 0..<2 {
                let set = c == 0 ? taps.0 : taps.1
                for wall in 0..<6 {
                    reflections[c] += 0.12 * walls[(wp + walls.size - set[wall]) % walls.size]
                }
            }
            wp = (wp + 1) % walls.size
            return SIMD2(x[0] + space * reflections[0], x[1] + space * reflections[1])
        }
    }
}
