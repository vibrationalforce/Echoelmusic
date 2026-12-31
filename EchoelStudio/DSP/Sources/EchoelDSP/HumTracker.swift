import Foundation

/// A MIDI note timed from the first input frame, before any project-grid quantisation.
public struct HumNote: Equatable, Sendable {
    public let pitch: Int
    public let velocity: Int
    public let startSeconds: Double
    public let durationSeconds: Double
}

/// Incremental transcription of a single hummed line. One owner on the analysis worker,
/// never the audio callback. Only YIN's rolling window and the resulting notes are kept.
/// Create a fresh tracker for each take or hardware sample-rate change.
public final class HumTracker {
    public static let maximumSeconds = 60.0
    /// How far from its own middle a held note may swing, and how far from the key it sounds on.
    /// Under a semitone each, so the next key is always a new note.
    private static let holdSemitones = 0.9
    private static let keySemitones = 0.95
    /// A voice that stays this far to one side of the key for this long, in seconds, rests nearer
    /// the next key and is on it. A swing comes back sooner.
    private static let asideSemitones = 0.6
    private static let asideSeconds = 0.1
    /// The middle is the mean of the note's readings, one about every 5 ms, until it follows by
    /// this share of the way.
    private static let follow = 0.03

    /// A stable pitch for live audition. A nil transition releases the instrument.
    public var currentPitch: Int? { held?.pitch }

    private struct Segment {
        var pitch: Int
        var start: Int
        var peakPower: Double
        /// Where the voice rests: it follows slowly, so vibrato and a voice that sings a little
        /// sharp are measured from their own middle, not from the key.
        var centre: Double
        var readings = 1
        /// Since when the voice stays on one side, and on which.
        var aside: (start: Int, sharp: Bool)?
    }

    private let tracker: PitchTracker
    private let reference: Double
    private let limit: Int
    private let windowDelay: Int
    private let attackFrames: Int
    private let releaseFrames: Int
    private let highPass: Double

    private var previousInput = 0.0
    private var filtered = 0.0
    private var energy = 0.0
    private var elapsed = 0
    private var soundingSince: Int?
    private var pending: Segment?
    private var consecutive = 0
    private var held: Segment?
    private var gap: Int?
    private var lastEnd = 0
    private var notes: [HumNote] = []
    private var finished = false

    public init(sampleRate: Double, concertA: Double = 440) {
        let valid = sampleRate.isFinite && (8_000.0...384_000.0).contains(sampleRate)
        let rate = valid ? sampleRate : 48_000
        let yin = PitchTracker(sampleRate: rate, leavesEdgeOut: true)
        tracker = yin
        reference = (400.0...480.0).contains(concertA) ? concertA : 440
        limit = valid ? Int(rate * Self.maximumSeconds) : 0
        windowDelay = Int(rate / Double(yin.factor) / PitchTracker.minimumHertz) * yin.factor
        attackFrames = Int((rate * 0.020).rounded(.up))
        releaseFrames = Int((rate * 0.045).rounded(.up))
        highPass = Foundation.exp(-2 * Double.pi * 45 / rate)
        notes.reserveCapacity(128)
    }

    /// The hop, gate, onset and timeout all follow the sample clock, independent of how
    /// the device or the worker groups the buffers. Invalid sample rates produce no notes.
    public func append(_ frames: [Float]) {
        guard !finished else { return }
        for raw in frames.prefix(limit - elapsed) {
            let input = raw.isFinite ? Double(Swift.max(-1, Swift.min(1, raw))) : 0
            // Reject microphone DC before both the level gate and the pitch measurement.
            filtered = highPass * (filtered + input - previousInput)
            previousInput = input
            energy += filtered * filtered
            elapsed += 1
            if tracker.push(Float(filtered)) {
                analyse(power: energy / Double(tracker.hop))
                energy = 0
            }
        }
        if elapsed == limit { _ = finish() }
    }

    /// Flush a held note even when the last input block ended in the middle of a hop.
    /// Calling finish again is harmless. No more samples enter this take.
    public func finish() -> [HumNote] {
        close(at: gap ?? elapsed)
        pending = nil
        finished = true
        return notes
    }

    private func analyse(power: Double) {
        // About -48 dBFS to open and -54 dBFS to stay open. The level edge gives a better
        // onset after silence than backdating every note by the full YIN window.
        if power < 4e-6 { soundingSince = nil }
        if power >= 1.6e-5, soundingSince == nil { soundingSince = elapsed - tracker.hop }

        let frequency = tracker.frequency
        let voiced = soundingSince != nil && frequency >= PitchTracker.minimumHertz
            && frequency <= PitchTracker.maximumHertz
        let midi: Double? = voiced ? 69 + 12 * Foundation.log2(frequency / reference) : nil
        let centre = Swift.max(0, elapsed - windowDelay)

        // Hysteresis holds small vibrato. A few ambiguous hops between pitches never
        // trigger a new note, and the previous pitch cannot hang through an unvoiced gap.
        if let active = held {
            if let midi, abs(midi - active.centre) <= Self.holdSemitones,
               abs(midi - Double(active.pitch)) <= Self.keySemitones {
                let away = midi - Double(active.pitch)
                if abs(away) <= Self.asideSemitones {
                    held?.aside = nil
                } else if let aside = active.aside, aside.sharp == (away > 0) {
                    if Double(centre - aside.start) >= Self.asideSeconds * tracker.sampleRate {
                        close(at: aside.start)
                        held = Segment(pitch: Int(midi.rounded()), start: Swift.max(aside.start, lastEnd), peakPower: power, centre: midi)
                        pending = nil
                        return
                    }
                } else {
                    held?.aside = (centre, away > 0)
                }
                held?.peakPower = Swift.max(active.peakPower, power)
                held?.readings += 1
                held?.centre += Swift.max(Self.follow, 1 / Double(active.readings + 1)) * (midi - active.centre)
                pending = nil
                gap = nil
                return
            }
            if gap == nil { gap = soundingSince == nil ? elapsed - tracker.hop : centre }
            if let gap, elapsed - gap >= releaseFrames { close(at: gap) }
        }

        guard let midi, let soundStart = soundingSince else {
            pending = nil
            return
        }
        if let next = pending, abs(midi - Double(next.pitch)) <= 0.6 {
            pending?.peakPower = Swift.max(next.peakPower, power)
            pending?.readings += 1
            pending?.centre += (midi - next.centre) / Double(next.readings + 1)
            consecutive += tracker.hop
        } else {
            let early = elapsed - soundStart <= 2 * windowDelay + tracker.hop
            let start = early ? soundStart : centre
            pending = Segment(pitch: Int(midi.rounded()), start: start, peakPower: power, centre: midi)
            consecutive = tracker.hop
        }

        guard consecutive >= attackFrames, var next = pending else { return }
        // A neighbouring key reached without a pause may be the other turn of one swing: the
        // middle starts between the two and stays there for about half a swing.
        if let before = held, abs(before.pitch - next.pitch) == 1 {
            next.centre = (next.centre + before.centre) / 2
            next.readings = 20
        }
        close(at: next.start)
        next.start = Swift.max(next.start, lastEnd)
        held = next
        pending = nil
    }

    private func close(at frame: Int) {
        guard let active = held else { return }
        held = nil
        gap = nil
        let length = frame - active.start
        guard length >= attackFrames else { return }
        let velocity = NoteTranscriber.velocity(forDecibels: 10 * Foundation.log10(active.peakPower))
        notes.append(HumNote(pitch: active.pitch, velocity: velocity,
                             startSeconds: Double(active.start) / tracker.sampleRate,
                             durationSeconds: Double(length) / tracker.sampleRate))
        lastEnd = frame
    }
}
