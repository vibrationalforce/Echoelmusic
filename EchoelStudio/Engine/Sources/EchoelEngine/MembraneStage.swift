import EchoelCore
import EchoelDSP
import Foundation
import Synchronization

/// What the musician chose for the live membrane (`Membrane`): off at every launch, kept in no
/// song and no setting. The breath may turn the figure only where it is allowed to, and the sound
/// and the picture are two permissions. Nothing here starts a sensor.
public struct MembraneChoice: Equatable, Sendable {
    /// The live synth track's voices sound through a membrane each.
    public var isOn = false
    /// The angle of the pair (1, 2) / (2, 1), 0 … 90 degrees.
    public var angleDegrees = MembraneChoice.standardAngle
    public var breathTurnsSound = false
    public var breathTurnsPicture = false

    public static let standardAngle = 30
    public static let angleRange = 0...90

    public init() {}

    /// One word, so the render thread never pairs an angle with another choice's permissions.
    fileprivate var word: UInt64 {
        var word = UInt64(Swift.min(Swift.max(angleDegrees, 0), 90)) << 8
        if isOn { word |= 1 }
        if breathTurnsSound { word |= 2 }
        if breathTurnsPicture { word |= 4 }
        return word
    }
}

/// The state of the live membranes after one device buffer: the one thing the sound was made of
/// and the picture is drawn from.
public struct MembraneFrame: Equatable, Sendable {
    /// Frames the engine has rendered by the end of the buffer.
    public var sample: Int64
    public var sampleRate: Double
    /// When the buffer's first frame plays, in host ticks; 0 when the device gave none.
    public var hostTime: UInt64
    /// The buffer's length: the state is that of its last frame.
    public var frames: Int
    public var voices: [MembraneVoiceState]

    public var figure: MembraneFigure { MembraneFigure(voices: voices) }
}

/// A body value as far as it may be trusted on the render thread: only while its source keeps
/// writing it. A source that measures writes many times a second; one that stopped without
/// clearing its value is old after `maximumAgeSeconds`, and a value from before the first look
/// counts as old until it is written again.
struct FreshBodyValue {
    static let maximumAgeSeconds = 0.5
    private var seen: UInt64?
    private var age = Int.max

    /// The value now, `frames` after the last look; nil when absent, invalid or old.
    mutating func value(at index: Int, of inputs: ModulationInputs, frames: Int, sampleRate: Double) -> Double? {
        let writes = inputs.writes(at: index)
        if let seen, seen != writes {
            age = 0
        } else if seen == nil {
            age = Int.max
        } else {
            let (sum, overflow) = age.addingReportingOverflow(Swift.max(0, frames))
            age = overflow ? Int.max : sum
        }
        seen = writes
        guard Double(age) <= Self.maximumAgeSeconds * sampleRate else { return nil }
        return inputs.shareableValue(at: index)
    }

    /// The permission ended: the next one waits for a new value.
    mutating func forget() {
        seen = nil
        age = Int.max
    }
}

/// The live membrane between the threads. The main thread stores the choice and the track's slot,
/// the render thread stores the state after each buffer under a sequence counter (odd while
/// writing), and the picture reads it. No lock, no allocation after `init`. An offline render
/// makes an engine whose stage nobody sets, so an export never hears a membrane.
public final class MembraneStage: @unchecked Sendable {
    /// How much of a voice's tone passes through the membrane while it is on.
    static let amount = 0.7
    static let voiceCapacity = PolySynth.defaultVoiceCount

    private final class VoiceWords: Sendable {
        let hertz = Atomic<UInt64>(0)
        let one = Atomic<UInt64>(0)
        let pair = Atomic<UInt64>(0)
        let two = Atomic<UInt64>(0)
        let angle = Atomic<UInt64>(0)
        let pictureAngle = Atomic<UInt64>(0)
    }

    // Main → render.
    private let choice = Atomic<UInt64>(0)
    private let slot = Atomic<Int>(-1)
    // Render → main.
    private let sequence = Atomic<UInt64>(0)
    private let shows = Atomic<Bool>(false)
    private let sample = Atomic<Int64>(0)
    private let hostTime = Atomic<UInt64>(0)
    private let bufferFrames = Atomic<Int>(0)
    private let renderedChoice = Atomic<UInt64>(0)
    private let count = Atomic<Int>(0)
    private let voices: [VoiceWords]

    // Render thread only.
    private let sampleRate: Double
    private let body: ModulationInputs?
    private let breath: Int
    private var fresh = FreshBodyValue()
    private var rendered: Int64 = 0
    private var lastFrames = 0
    private var activeChoice: UInt64 = 0
    private var written = 0

    init(sampleRate: Double, body: ModulationInputs?) {
        self.sampleRate = sampleRate
        self.body = body
        breath = ModulationInputs.index(.breath) ?? -1
        voices = (0..<Self.voiceCapacity).map { _ in VoiceWords() }
    }

    // MARK: Main thread

    /// One writer on the main thread. A permission change, even off then on between
    /// buffers, invalidates the previously rendered picture and cached reading.
    public func set(_ next: MembraneChoice, restarting: Bool = false) {
        let old = choice.load(ordering: .relaxed)
        var generation = old & ~UInt64(0xFFFF)
        if restarting || (old ^ next.word) & 7 != 0 { generation &+= 1 << 16 }
        choice.store(generation | next.word, ordering: .releasing)
    }

    /// The slot of the track that plays live; nil for none.
    public func setSlot(_ next: Int?) { slot.store(next ?? -1, ordering: .relaxed) }

    /// The newest state, or nil while the membrane is off.
    public func read() -> MembraneFrame? {
        for _ in 0..<4 {
            let before = sequence.load(ordering: .acquiring)
            guard before & 1 == 0 else { continue }
            let on = shows.load(ordering: .acquiring)
            let stamp = renderedChoice.load(ordering: .acquiring)
            let used = Swift.min(Swift.max(count.load(ordering: .acquiring), 0), voices.count)
            let states = voices.prefix(on ? used : 0).map { (words: VoiceWords) -> MembraneVoiceState in
                MembraneVoiceState(hertz: Double(bitPattern: words.hertz.load(ordering: .acquiring)),
                                   one: Double(bitPattern: words.one.load(ordering: .acquiring)),
                                   pair: Double(bitPattern: words.pair.load(ordering: .acquiring)),
                                   two: Double(bitPattern: words.two.load(ordering: .acquiring)),
                                   angle: Double(bitPattern: words.angle.load(ordering: .acquiring)),
                                   pictureAngle: Double(bitPattern: words.pictureAngle.load(ordering: .acquiring)))
            }
            let frame = MembraneFrame(sample: sample.load(ordering: .acquiring), sampleRate: sampleRate,
                                      hostTime: hostTime.load(ordering: .acquiring),
                                      frames: bufferFrames.load(ordering: .acquiring),
                                      voices: states)
            guard sequence.load(ordering: .acquiring) == before else { continue }
            return on && stamp == choice.load(ordering: .acquiring) ? frame : nil
        }
        return nil
    }

    // MARK: Render thread

    /// Before a device buffer: the slot that has the membrane (−1 for none) and how it sounds.
    func begin() -> (slot: Int, setting: MembraneSetting) {
        let word = choice.load(ordering: .acquiring)
        if word >> 16 != activeChoice >> 16 { fresh.forget() }
        activeChoice = word
        let soundMay = word & 2 != 0, pictureMay = word & 4 != 0
        let chosen = slot.load(ordering: .relaxed)
        guard word & 1 != 0, chosen >= 0 else {
            fresh.forget()
            return (-1, .off)
        }
        var breathes = 0.0
        if let body, soundMay || pictureMay {
            // Neutral without a reading: a breath halfway turns nothing either.
            let reading = fresh.value(at: breath, of: body, frames: lastFrames, sampleRate: sampleRate)
            breathes = reading.map { (2 * $0 - 1) * Membrane.breathTurn } ?? 0
        } else {
            fresh.forget()
        }
        let base = Double((word >> 8) & 0xFF) * Double.pi / 180
        let heard = Membrane.clampedAngle(base + (soundMay ? breathes : 0))
        let seen = Membrane.clampedAngle(base + (pictureMay ? breathes : 0))
        return (chosen, MembraneSetting(amount: Self.amount, angle: heard, pictureAngle: seen))
    }

    /// After a device buffer of `frames`: opens the state for `write`.
    func startWriting(frames: Int, hostTime time: UInt64, on: Bool) {
        lastFrames = frames
        rendered += Int64(frames)
        written = 0
        sequence.add(1, ordering: .acquiringAndReleasing)
        shows.store(on, ordering: .releasing)
        sample.store(rendered, ordering: .releasing)
        hostTime.store(time, ordering: .releasing)
        bufferFrames.store(frames, ordering: .releasing)
        renderedChoice.store(activeChoice, ordering: .releasing)
    }

    func write(_ state: MembraneVoiceState) {
        guard written < voices.count else { return }
        let words = voices[written]
        words.hertz.store(state.hertz.bitPattern, ordering: .releasing)
        words.one.store(state.one.bitPattern, ordering: .releasing)
        words.pair.store(state.pair.bitPattern, ordering: .releasing)
        words.two.store(state.two.bitPattern, ordering: .releasing)
        words.angle.store(state.angle.bitPattern, ordering: .releasing)
        words.pictureAngle.store(state.pictureAngle.bitPattern, ordering: .releasing)
        written += 1
    }

    func finishWriting() {
        count.store(written, ordering: .releasing)
        sequence.add(1, ordering: .acquiringAndReleasing)
    }
}
