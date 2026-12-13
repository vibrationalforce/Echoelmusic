import Foundation

/// A plucked string and two struck bars sharing ONE fundamental. X moves from string to bar,
/// Y from nylon/wood to steel/metal. The modes keep vibrating across a move, even at zero mix.
/// Their frequencies never sweep through unrelated pitches on the way to another material.
/// Optional detail uses string measurements for the initial stretch and decay of upper partials.
struct AcousticMorphSource: Sendable {
    private let rate: Float
    private let glide: Float
    private let fadeStep: Float
    private let contactPole: Float
    private var x: Float = 0.5
    private var y: Float = 0.5
    private var targetX: Float = 0.5
    private var targetY: Float = 0.5
    private var phase = SIMD16<Float>.zero
    private var amplitude = SIMD16<Float>.zero
    private var loss = SIMD16<Float>.zero
    private var brightLoss = SIMD16<Float>.zero
    private var ratios = SIMD16<Float>.zero
    private var velocity: Float = 0
    private var contact: Float = 0
    private var noise: UInt32 = 1
    private var pick: Float = 0
    private var fade: Float = 0
    private var previous: Float = 0
    private var last: Float = 0
    private var air: SVFilter
    private var top: SVFilter
    private var back: SVFilter
    private var pending = false
    private var pitch: UInt8 = 60
    private var detail: Float = 0
    private var targetDetail: Float = 0
    private var twinPhase: Float = 0
    private var twinLevel: Float = 0

    init(sampleRate: Float) {
        rate = sampleRate.isFinite && sampleRate >= 1_000 ? sampleRate : 48_000
        glide = 1 - expf(-1 / (0.008 * rate))
        fadeStep = 1 / (0.0015 * rate)
        contactPole = expf(-1 / (0.006 * rate))
        // A small soundbox: the air and plates stay put when the musician changes pitch.
        air = SVFilter(mode: .bandpass, cutoff: 103, resonance: 0.89, sampleRate: rate)
        top = SVFilter(mode: .bandpass, cutoff: 207, resonance: 0.88, sampleRate: rate)
        back = SVFilter(mode: .bandpass, cutoff: 351, resonance: 0.82, sampleRate: rate)
    }

    mutating func reset() {
        last = 0
        pending = false
        amplitude = .zero
        contact = 0
        fade = 0
        air.reset()
        top.reset()
        back.reset()
    }

    mutating func strike(velocity: UInt8, order: UInt64, pitch: UInt8) {
        self.pitch = pitch
        self.velocity = Float(Swift.min(127, velocity)) / 127
        noise = UInt32(truncatingIfNeeded: order &* 2_654_435_761 &+ 0xD1B5_4A35) | 1
        pending = true
    }

    mutating func move(x: Float?, y: Float?, detail: Float?) {
        targetDetail = SynthVoice.clampedLevel(detail ?? 0)
        targetX = SynthVoice.clampedCharacter(x ?? 0.5)
        targetY = SynthVoice.clampedCharacter(y ?? 0.5)
    }

    /// Defer the setup to the first acoustic sample. The other engines pay no modal setup cost.
    private mutating func excite(dt: Float, character: Float) {
        pending = false
        x = targetX
        y = targetY
        detail = targetDetail
        twinPhase = 0
        twinLevel = 1
        previous = last
        fade = 1
        phase = .zero
        contact = 1
        pick = 0
        let register = Swift.min(2.4, Swift.max(0.55, sqrtf(dt * rate / 220)))
        let hardness = 0.18 + 0.54 * velocity + 0.28 * character
        let position = 0.31 - 0.22 * character + 0.009 * white()
        let normal = sinf(.pi * position)
        // String stiffness is approximated by a small stretch
        // of upper partials. The fundamental itself always follows the tuned increment.
        ratios[0] = 1
        amplitude[0] = 1
        loss[0] = register / rate
        brightLoss[0] = 0
        let nylon = AcousticDetail(pitch: pitch, steel: false)
        let steel = AcousticDetail(pitch: pitch, steel: true)
        let b = nylon.b + y * (steel.b - nylon.b)
        for i in 1...8 {
            let n = Float(i + 1)
            ratios[i] = n * sqrtf(1 + 0.000085 * (n * n - 1))
            // The pick misses modes with a node at the contact point. Higher modes lose
            // energy faster and a harder pick gives them more of the initial impulse.
            let shape = sinf(n * .pi * position) / (n * normal)
            amplitude[i] = shape * hardness / (1 + 0.055 * n * n * (1.15 - hardness))
            phase[i] = 0.02 * Float(i) + 0.007 * (1 + white())
            loss[i] = (2.5 + 0.42 * n * n) * register / rate
            brightLoss[i] = (1.5 + 0.13 * n * n) * register / rate
            if detail > 0 {
                // The inharmonicity is latched at contact. No pitch sweeps with automation.
                let tuned = n * sqrtf((1 + b * n * n) / (1 + b))
                ratios[i] += detail * (tuned - ratios[i])
                let step = ratios[i] * dt
                loss[i] += detail * (nylon.loss(partial: n, step: step, rate: rate) - loss[i])
                brightLoss[i] += detail * (steel.loss(partial: n, step: step, rate: rate) - brightLoss[i])
            }
        }
        let w = MalletMode.woodRatios, m = MalletMode.metalRatios
        ratios[9] = w.1; ratios[10] = w.2; ratios[11] = w.3
        ratios[12] = m.1; ratios[13] = m.2; ratios[14] = m.3; ratios[15] = m.4
        for i in 9..<16 {
            let wood = i < 12
            let rank = Float(wood ? i - 9 : i - 12)
            let strength = wood ? Float(0.52) : 0.68
            amplitude[i] = strength * hardness * hardness / (1 + rank * (1.8 - hardness))
            loss[i] = (wood ? 14 + 19 * rank : 2.8 + 4.5 * rank) * register / rate
            brightLoss[i] = loss[i]
        }
    }

    @inline(__always)
    private mutating func white() -> Float {
        noise ^= noise << 13
        noise ^= noise >> 17
        noise ^= noise << 5
        return Float(Int32(bitPattern: noise)) / Float(Int32.max)
    }

    @inline(__always)
    mutating func next(dt: Float, character: Float) -> Float {
        if pending { excite(dt: dt, character: character) }
        x += (targetX - x) * glide
        y += (targetY - y) * glide
        // Interpolate damping rather than restoring energy on a move to a longer ring.
        let stringLoss = 2.2 - 0.95 * y
        let barLoss = 4.8 - 3.92 * y
        let rootLoss = loss[0] * (stringLoss + x * (barLoss - stringLoss))
        // Constant lane indices avoid dynamic SIMD subscripts in the inner audio loop.
        // Keep the addition order the same on every architecture.
        detail += (targetDetail - detail) * glide
        var root = mode(0, dt, rootLoss)
        // A quiet split mode. Wood loses its companion quickly, metal rings on.
        // Energy decays even if the player brings the detail up halfway through a note.
        if twinLevel > 1e-8 {
            let step = dt * (1.0015 + 0.0012 * x)
            if detail > 1e-6 && step < 0.5 {
                let twin = DDSPSource.sine(twinPhase) * twinLevel * Swift.min(1, (0.5 - step) * 16)
                root += 0.21 * detail * (twin - root)
            }
            twinPhase += step
            twinPhase -= twinPhase.rounded(.down)
            twinLevel *= 1 - rootLoss * (0.72 + x * (1 - y))
        }
        let string = mode(1, dt) + mode(2, dt) + mode(3, dt) + mode(4, dt)
            + mode(5, dt) + mode(6, dt) + mode(7, dt) + mode(8, dt)
        let wood = mode(9, dt) + mode(10, dt) + mode(11, dt)
        let metal = mode(12, dt) + mode(13, dt) + mode(14, dt) + mode(15, dt)
        var attack: Float = 0
        if contact > 1e-6 {
            let noiseSample = white()
            pick += (0.12 + 0.55 * y) * (noiseSample - pick)
            attack = pick * contact * (0.07 + 0.24 * velocity) * (1 - 0.6 * x)
            contact *= contactPole
        }
        let edge = (0.55 + 0.42 * y) * (0.7 + 0.6 * character)
        let bridge = root + edge * string + attack
        let box = 0.040 * air.process(bridge) + 0.050 * top.process(bridge) + 0.060 * back.process(bridge)
        let plucked = 0.68 * bridge + box
        let struck = 0.92 * root + (wood + y * (metal - wood)) * (0.6 + 0.6 * character) + attack
        let out = plucked + x * (struck - plucked)
        // A stolen or re-struck voice starts exactly where its previous sample ended.
        last = out + (previous - out) * fade
        fade = Swift.max(0, fade - fadeStep)
        return last
    }

    @inline(__always)
    private mutating func mode(_ i: Int, _ dt: Float, _ fundamentalLoss: Float = 0) -> Float {
        let a = amplitude[i]
        if Swift.abs(a) < 1e-8 { return 0 }
        let step = ratios[i] * dt
        let p = phase[i]
        let advanced = p + step
        phase[i] = advanced - advanced.rounded(.down)
        let damping = i == 0 ? fundamentalLoss : loss[i] + y * (brightLoss[i] - loss[i])
        amplitude[i] = a * (1 - damping)
        // Fade partials before Nyquist, including on slides and pitch bends.
        if step >= 0.5 { return 0 }
        let taper = Swift.min(1, (0.5 - step) * 16)
        return DDSPSource.sine(p) * a * taper
    }
}
