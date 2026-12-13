import Foundation

/// A temporary listening exercise. No identifiers, user text, serialization, model or song commands.
/// One direction only: a public time grid or a local transport can drive a display. No output to them.
public enum EchoelResonance {
    public enum Mode: CaseIterable, Sendable {
        case solo, world, transport
    }
    public enum Pace: CaseIterable, Sendable {
        case free, short, long
        public var period: Double { self == .short ? 7 : 10 }
        var rise: Double { self == .short ? 3 : 4 }

        /// Same raised cosine as the earlier instrument's two-part guide, without holds or scoring.
        public func amplitude(at seconds: Double) -> Double {
            guard seconds.isFinite, seconds >= 0 else { return 0 }
            let t = seconds.truncatingRemainder(dividingBy: period)
            let x = t < rise ? t / rise : (period - t) / (period - rise)
            return 0.5 - 0.5 * cos(Double.pi * x)
        }
    }

    public enum Length: Int, CaseIterable, Sendable {
        case two = 2, five = 5, ten = 10
    }

    /// Local music settings only. No user text, history or sensor input.
    public struct Accompaniment: Equatable, Sendable {
        public var arc: AcousticArc
        public var depth: AcousticArc.Depth
        public var tuning: Int
        public init(arc: AcousticArc, depth: AcousticArc.Depth = .gentle, tuning: Int = 440) {
            self.arc = arc
            self.depth = depth
            self.tuning = tuning
        }
        public var valid: Bool { (400...480).contains(tuning) }
    }

    public struct Options: Sendable, Equatable {
        public var mode: Mode = .solo
        public var pace: Pace = .free
        public var length: Length = .two
        public var sound = false {
            didSet { if !sound { accompaniment = nil } }
        }
        public var accompaniment: Accompaniment?
        public var picture: Picture = .still {
            didSet { if picture != .wave { pulseColour = false } }
        }
        public var reference: Reference = .d
        public var pulseColour = false
        public init() {}

        /// Crossing a privacy boundary never carries consent, a pace or a sound into another mode.
        public mutating func select(_ next: Mode) {
            self = Options()
            mode = next
        }
        public var valid: Bool {
            if pulseColour && picture != .wave { return false }
            if let accompaniment, !sound || mode == .transport || !accompaniment.valid { return false }
            return switch mode {
            case .solo: true
            case .world: !pulseColour && pace != .short
            case .transport: !pulseColour && !sound && pace == .free
            }
        }
    }

    public enum Cue: Equatable, Sendable {
        case waiting, listen, breatheIn, breatheOut, firstHalf, secondHalf
    }

    public struct Frame: Sendable, Equatable {
        public let cue: Cue
        public let amplitude: Double
        public let secondsLeft: Int
    }

    public enum Result: Sendable, Equatable {
        case show(Frame), finished, interrupted
    }

    /// The caller checks this before starting, after preparing audio and on every tick.
    public struct Access: Sendable {
        public var foreground = false
        public var capturing = true
        public var sharing = true
        public var playing = false
        public var linked = false
        public var clockReady = false
        public init() {}

        public func allows(_ options: Options) -> Bool {
            guard options.valid, foreground, !capturing, !sharing else { return false }
            if options.mode == .transport { return playing && clockReady }
            return !playing && !linked
        }
    }

    public struct Run: Sendable {
        public let options: Options
        public let delay: Double
        private let origin: Double
        private let utc: Double
        private var last: Double
        private var closed = false

        /// Sample UTC once for a common ten-second grid. No server, join message or participant list.
        /// Wall time is only a discontinuity detector after that. Never speed up to catch a clock.
        public init?(_ options: Options, access: Access, now: Double, utc: Double) {
            guard access.allows(options), now.isFinite, now >= 0, now < 1e12 else { return nil }
            if options.mode == .world {
                guard utc.isFinite, utc > 0, utc < 1e12 else { return nil }
                let boundary = 10 - utc.truncatingRemainder(dividingBy: 10)
                delay = boundary < 0.25 ? boundary + 10 : boundary
            } else {
                delay = options.sound ? 0.25 : 0
            }
            self.options = options
            self.utc = utc
            origin = now
            last = now
        }

        public mutating func advance(access: Access, now: Double, utc: Double, heardTick: Double? = nil) -> Result {
            guard !closed, access.allows(options), now.isFinite, now >= last, now - last <= 1,
                  options.mode != .world || abs((utc - self.utc) - (now - origin)) <= 0.25 else {
                closed = true
                return .interrupted
            }
            last = now
            let elapsed = now - origin - delay
            let remaining = Double(options.length.rawValue * 60) - elapsed
            guard remaining > 0 else {
                closed = true
                return .finished
            }
            if elapsed < 0 {
                return .show(Frame(cue: .waiting, amplitude: 0, secondsLeft: Int(ceil(-elapsed))))
            }
            let left = Int(ceil(remaining))
            if options.mode == .transport {
                guard let heardTick, heardTick.isFinite, heardTick >= 0 else {
                    closed = true
                    return .interrupted
                }
                // A musical phrase, never an instruction to breathe at a song or a peer's tempo.
                let phrase = Double(AcousticArc.phrase)
                let phase = heardTick.truncatingRemainder(dividingBy: phrase) / phrase
                return .show(Frame(cue: phase < 0.5 ? .firstHalf : .secondHalf,
                                   amplitude: AcousticArc.amplitude(atTick: heardTick), secondsLeft: left))
            }
            let pace = options.pace
            let rising = elapsed.truncatingRemainder(dividingBy: pace.period) < pace.rise
            let cue: Cue = pace == .free ? .listen : (rising ? .breatheIn : .breatheOut)
            return .show(Frame(cue: cue, amplitude: pace.amplitude(at: elapsed), secondsLeft: left))
        }
    }

    /// Trust only an existing live reading. This never attaches Flow to the transport or steps a bar.
    /// No rate, time series or RGB code is written to a song, light, clock or message.
    public struct Tint: Sendable {
        private var trust = FlowTempo()
        public init() { trust.open(at: 120) }

        public mutating func update(seconds: Double, options: Options, access: Access,
                                    reading: @autoclosure () -> FlowTempo.LivePulse?) -> Double? {
            guard options.mode == .solo, options.pulseColour, access.allows(options) else {
                self = Tint()
                return nil
            }
            trust.advanceLive(seconds: seconds, reading: reading())
            guard let pulse = trust.pulse else { return nil }
            return pulse < 75 ? 0 : (pulse < 100 ? 0.5 : 1)
        }
    }
}
