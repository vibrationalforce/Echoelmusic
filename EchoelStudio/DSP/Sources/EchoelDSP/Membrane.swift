import Foundation

/// An ideal stretched square membrane, held at its edge (x, y from 0 to 1): the shape of mode
/// (m, n) is sin(mπx)·sin(nπy), and it rings at f11·√((m² + n²) / 2). Not the Field's Chladni
/// plate, which is free at its edge and obeys a plate's m² + n² (`ChladniPlate`).
///
/// (1, 2) and (2, 1) ring at the same frequency. They are therefore ONE pole with two spatial
/// weights, cos θ and sin θ: θ turns the figure and moves how loud the pair is where the membrane
/// is listened to, never its pitch.
///
/// The synth voice that sounds (`MembraneVoice`) and the picture (`MembraneFigure`) read the same
/// swings, weights and shapes. Arithmetic only, render-safe.
public enum Membrane {
    /// The poles: (1, 1); (1, 2) with (2, 1); (2, 2).
    static let poleCount = 3
    /// Each pole's frequency over f11, written out so the render thread takes no square root.
    public static var ratios: SIMD4<Double> { SIMD4(1, 1.581138830084190, 2, 0) }
    public static var maximumAngle: Double { Double.pi / 2 }
    /// How far a full MPE slide turns its own note's figure, either way.
    public static var slideTurn: Double { Double.pi / 4 }
    /// How far the breath turns the figure, either way from its middle.
    public static var breathTurn: Double { Double.pi / 8 }
    /// Where the membrane is listened to. Off both middles, so every mode is heard, and nearer to
    /// one of them, so (1, 2) and (2, 1) are not equally loud there.
    public static let listeningX = 0.25
    public static let listeningY = 0.4
    /// Seconds to −60 dB, the same for every mode: an even damping.
    static let decaySeconds = 1.5

    public static func ratio(m: Int, n: Int) -> Double {
        let a = Double(m), b = Double(n)
        return ((a * a + b * b) / 2).squareRoot()
    }

    public static func shape(m: Int, n: Int, x: Double, y: Double) -> Double {
        sin(Double(m) * Double.pi * x) * sin(Double(n) * Double.pi * y)
    }

    /// An angle of the pair within 0 … π/2; not a number is 0.
    public static func clampedAngle(_ angle: Double) -> Double {
        angle.isFinite ? Swift.min(Swift.max(angle, 0), maximumAngle) : 0
    }
}

/// What a synth is told: how much of its tone passes through the membrane (0 is off, and then the
/// synth is sample for sample what it was), and the pair's angle.
public struct MembraneSetting: Equatable, Sendable {
    public let amount: Double
    public let angle: Double

    /// Independent target before applying each voice's slide. The picture never has
    /// to infer a forbidden breath from a clipped or gliding audio angle.
    public let pictureAngle: Double

    public init(amount: Double, angle: Double, pictureAngle: Double? = nil) {
        self.pictureAngle = Membrane.clampedAngle(pictureAngle ?? angle)
        self.amount = amount.isFinite ? Swift.min(Swift.max(amount, 0), 1) : 0
        self.angle = Membrane.clampedAngle(angle)
    }

    /// Computed, not stored: the render thread reads it, and a stored static is initialised lazily.
    public static var off: MembraneSetting { MembraneSetting(amount: 0, angle: 0) }
}

/// How one sounding voice's membrane swings at one moment: f11 in hertz, how far each pole swings
/// at the voice's present loudness, and the angle of the pair.
public struct MembraneVoiceState: Equatable, Sendable {
    public var hertz: Double
    public var one: Double
    public var pair: Double
    public var two: Double
    public var angle: Double
    public var pictureAngle: Double

    public init(hertz: Double, one: Double, pair: Double, two: Double, angle: Double, pictureAngle: Double? = nil) {
        self.pictureAngle = pictureAngle ?? angle
        self.hertz = hertz
        self.one = one
        self.pair = pair
        self.two = two
        self.angle = angle
    }

    var isFinite: Bool { hertz.isFinite && one.isFinite && pair.isFinite && two.isFinite && angle.isFinite && pictureAngle.isFinite }
}

/// The membrane of one synth voice, between its oscillators and its filter: a key strikes it, the
/// tone drives it, and the voice's own filter and envelopes follow. Its poles are the resonator's
/// (`HarmonicResonator.Bank`), its pitch the voice's, bend and vibrato included.
/// A value; nothing here allocates.
struct MembraneVoice: Sendable {
    /// Samples between two looks at the voice's pitch (as `SynthVoice.controlInterval`).
    private static let controlInterval = 16
    /// How hard a key strikes each pole, and how far blows add up.
    private static let blow = SIMD4<Double>(0.7, 0.6, 0.4, 0)
    private static let blowLimit = 1.0
    /// A pole fades out between these shares of the sample rate instead of folding back.
    private static let fadeStart = 0.40
    private static let fadeEnd = 0.45

    private var bank: HarmonicResonator.Bank
    private let sampleRate: Double
    /// Each shape where the membrane is listened to, over the most they can add up to.
    private let heardOne: Double
    private let heardPairFirst: Double
    private let heardPairSecond: Double
    private let heardTwo: Double
    private let blows: SIMD4<Double>
    private let ratios: SIMD4<Double>
    /// What is left of each pole this close to the top of the band.
    private var reach = SIMD4<Double>.zero
    private var amount = 0.0
    private var amountTarget = 0.0
    private let amountPole: Double
    /// The pair's weights, cos θ and sin θ, gliding so neither a turn nor a neutral one steps.
    private var pictureAngle = 0.0
    private var first = 1.0
    private var second = 0.0
    private var firstTarget = 1.0
    private var secondTarget = 0.0
    private let turnPole: Double
    private var tuned = 0.0
    private var countdown = 0

    init(sampleRate: Float) {
        let rate = Double(sampleRate)
        self.sampleRate = rate
        bank = HarmonicResonator.Bank(tuning: .init(resting: Membrane.poleCount, sampleRate: rate,
                                                    decay: Membrane.decaySeconds))
        let x = Membrane.listeningX, y = Membrane.listeningY
        let one = Membrane.shape(m: 1, n: 1, x: x, y: y)
        let pairFirst = Membrane.shape(m: 1, n: 2, x: x, y: y)
        let pairSecond = Membrane.shape(m: 2, n: 1, x: x, y: y)
        let two = Membrane.shape(m: 2, n: 2, x: x, y: y)
        let most = one + (pairFirst * pairFirst + pairSecond * pairSecond).squareRoot() + two
        heardOne = one / most
        heardPairFirst = pairFirst / most
        heardPairSecond = pairSecond / most
        heardTwo = two / most
        blows = Self.blow
        ratios = Membrane.ratios
        amountPole = exp(-1 / (0.008 * rate))
        turnPole = exp(-1 / (0.03 * rate))
    }

    /// Whether any of the tone passes through it, now or about to.
    var isOn: Bool { amount > 0 || amountTarget > 0 }

    /// Where the voice's membrane goes from here. `brightnessOctaves` is the note's own slide as
    /// the filter reads it (−2 … 2); at rest it is 0 and turns nothing.
    mutating func aim(_ setting: MembraneSetting, brightnessOctaves: Float) {
        amountTarget = setting.amount
        guard isOn else { return }
        let slide = Double(brightnessOctaves) / 2 * Membrane.slideTurn
        let angle = Membrane.clampedAngle(setting.angle + (slide.isFinite ? slide : 0))
        pictureAngle = Membrane.clampedAngle(setting.pictureAngle + (slide.isFinite ? slide : 0))
        firstTarget = cos(angle)
        secondTarget = sin(angle)
    }

    /// A key struck this voice. A fresh one (the voice was silent) starts at rest and where the
    /// setting is; a sounding one rings on and is struck again.
    mutating func start(_ setting: MembraneSetting, fresh: Bool) {
        aim(setting, brightnessOctaves: 0)
        countdown = 0
        if fresh {
            bank.clear()
            tuned = 0
            reach = .zero
            amount = amountTarget
            first = firstTarget
            second = secondTarget
        }
        guard amountTarget > 0 else { return }
        for index in 0..<Membrane.poleCount { bank.strike(index, by: blows[index], limit: Self.blowLimit) }
    }

    /// One sample of the voice's tone; `dt` its pitch in cycles per sample.
    @inline(__always)
    mutating func next(_ tone: Float, dt: Float) -> Float {
        guard isOn else { return tone }
        amount = amountTarget + (amount - amountTarget) * amountPole
        if Swift.abs(amount - amountTarget) < 1e-6 { amount = amountTarget }
        if amount == 0 {
            countdown = 0
            bank.clear()
            return tone
        }
        first = firstTarget + (first - firstTarget) * turnPole
        second = secondTarget + (second - secondTarget) * turnPole
        if countdown <= 0 {
            tune(Double(dt))
            countdown = Self.controlInterval
        }
        countdown -= 1
        let dry: Double = tone.isFinite ? Swift.min(Swift.max(Double(tone), -8), 8) : 0
        let swing = bank.ring(dry)
        // Interpolation follows a chord of the unit circle. Project back onto it so
        // a turn (even 0 to 90 degrees) cannot attenuate the shared mode.
        let norm = (first * first + second * second).squareRoot()
        let pair = (first * heardPairFirst + second * heardPairSecond) / norm
        var wet = swing[0] * heardOne * reach[0]
        wet += swing[1] * pair * reach[1]
        wet += swing[2] * heardTwo * reach[2]
        // Between the tone and a membrane within full scale: never louder than the louder of both.
        wet = Swift.min(1, Swift.max(-1, wet))
        return Float(dry + amount * (wet - dry))
    }

    private mutating func tune(_ dt: Double) {
        guard dt.isFinite, dt > 0, dt != tuned else { return }
        tuned = dt
        for index in 0..<Membrane.poleCount {
            let cycles = dt * ratios[index]
            bank.steer(index, to: Swift.min(cycles, Self.fadeEnd))
            reach[index] = Swift.min(1, Swift.max(0, (Self.fadeEnd - cycles) / (Self.fadeEnd - Self.fadeStart)))
        }
    }

    /// The swings as heard at `loudness`, or nil while nothing passes through.
    func state(loudness: Float) -> MembraneVoiceState? {
        guard amount > 0 else { return nil }
        let scale = amount * Double(loudness)
        let state = MembraneVoiceState(hertz: tuned * sampleRate,
                                       one: bank.swing(0) * reach[0] * scale,
                                       pair: bank.swing(1) * reach[1] * scale,
                                       two: bank.swing(2) * reach[2] * scale,
                                       angle: atan2(second, first), pictureAngle: pictureAngle)
        return state.isFinite ? state : nil
    }
}

/// The picture of the sounding membranes: how far each point swings, over every voice. Voices of
/// different pitch have no common phase, so their energies add. What is stored are those energies,
/// split as the shapes need them — the pair's two weights and what they share.
public struct MembraneFigure: Equatable, Sendable {
    private var one = 0.0
    private var pairFirst = 0.0
    private var pairShared = 0.0
    private var pairSecond = 0.0
    private var two = 0.0
    /// f11 and the pair's angle of the voice that swings most; 0 while nothing does.
    public private(set) var hertz = 0.0
    public private(set) var angle = 0.0

    public static let still = MembraneFigure(voices: [])

    public init(voices: [MembraneVoiceState]) {
        var most = 0.0
        for voice in voices where voice.isFinite {
            let angle = Membrane.clampedAngle(voice.pictureAngle)
            let c = cos(angle), s = sin(angle)
            let pair = voice.pair * voice.pair
            one += voice.one * voice.one
            pairFirst += pair * c * c
            pairShared += pair * c * s
            pairSecond += pair * s * s
            two += voice.two * voice.two
            let energy = voice.one * voice.one + pair + voice.two * voice.two
            if energy > most {
                most = energy
                hertz = voice.hertz
                self.angle = angle
            }
        }
    }

    /// How far the membrane swings at all.
    public var level: Double { (one + pairFirst + pairSecond + two).squareRoot() }

    /// How far the point (x, y) swings.
    public func displacement(x: Double, y: Double) -> Double {
        let a = Membrane.shape(m: 1, n: 1, x: x, y: y)
        let b = Membrane.shape(m: 1, n: 2, x: x, y: y)
        let c = Membrane.shape(m: 2, n: 1, x: x, y: y)
        let d = Membrane.shape(m: 2, n: 2, x: x, y: y)
        let pair = pairFirst * b * b + 2 * pairShared * b * c + pairSecond * c * c
        return Swift.max(0, one * a * a + pair + two * d * d).squareRoot()
    }

    /// The figure `seconds` further on its way to `target`: the same after the same time, however
    /// many frames were drawn on the way.
    public func eased(towards target: MembraneFigure, after seconds: Double, tau: Double) -> MembraneFigure {
        guard seconds.isFinite, seconds > 0 else { return self }
        let share = tau > 0 ? 1 - exp(-seconds / tau) : 1
        var next = target
        next.one = one + (target.one - one) * share
        next.pairFirst = pairFirst + (target.pairFirst - pairFirst) * share
        next.pairShared = pairShared + (target.pairShared - pairShared) * share
        next.pairSecond = pairSecond + (target.pairSecond - pairSecond) * share
        next.two = two + (target.two - two) * share
        return next
    }
}
