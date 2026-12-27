import EchoelCore

/// Follows an external MIDI clock: the tempo from the spacing of its 24-per-quarter pulses,
/// and what its transport messages ask for. Pure and clock-agnostic — it is handed each
/// message with the time it arrived, so it is tested without a device.
public struct ClockFollower: Sendable {
    public enum Action: Equatable, Sendable {
        /// Start from the top.
        case start
        /// Go on from the current position.
        case resume
        /// Stop where it is.
        case stop
        /// Jump to this many sixteenths from the top.
        case position(Int)
    }

    /// Pulses in one quarter note: the first tempo comes from that many.
    public static let window = 24
    /// The last pulses a change of tempo is looked for in: a big one shows within one quarter note, a small one or one of
    /// an uneven sender takes up to eight.
    static let windows = [window, 2 * window, 4 * window, 8 * window]
    /// Windows in a row that show a change before it counts: one or two late pulses are none.
    static let turnEvidence = 3
    /// Pulses after a change that give the new tempo: half a quarter note.
    static let turnPulses = 12
    /// What time stamps in whole milliseconds and an even sender put between two pulses at most, in seconds, beside the
    /// tempo. An uneven sender is given as much more (`jitter`).
    static let evenness = 0.0015
    /// A gap this many times the average is a pause (the sender stopped clocking), not a slow beat.
    static let gapFactor = 4.0

    /// The tempo of the clock, or nil until a quarter note's worth of steady pulses came in. It stays the same number
    /// while the pulses fit it: every other one would have the engine compile the song and stretch its loops again.
    public private(set) var tempo: Double?
    /// The seconds one pulse lasts at `tempo`, before it was rounded, and the pulses it was averaged over.
    private var pace: Double?
    private var measuredOver = 0
    /// The pulses since the sender took this tempo and the seconds they lasted. Each time they have doubled, their
    /// average is twice as exact.
    private var stretch = (pulses: 0, seconds: 0.0)
    private var refinesAt = 0
    /// The last pulses of the stretch, as many as the longest window.
    private var intervals: [Double] = []
    /// A change showed, and too few pulses have come since to tell the new tempo.
    private var isTurning = false
    /// How unevenly the pulses come, in seconds: the change from one gap to the next, averaged over a quarter note. A
    /// new tempo is one such change, uneven pulses are many.
    private var jitter = 0.0
    private var lastInterval: Double?
    /// Windows in a row that ended too late (above zero) or too early (below).
    private var strikes = 0
    /// The sender moved on from a tempo it had kept, and `hasTurned` has not said so yet.
    private var turned = false
    private var lastPulse: Double?
    // CoreMIDI can deliver a batch with a single timestamp. Count every tick for
    // position but wait for the next distinct timestamp before measuring its pace.
    private var coincident = 0
    /// Long intervals set aside as pauses. When a few in a row agree, the sender has really
    /// slowed down, and they become the new tempo instead of being ignored for ever.
    private var longIntervals: [Double] = []
    static let slowdownEvidence = 3

    /// Ticks one pulse spans.
    public static let ticksPerPulse = MusicalTime.ticksPerQuarter / Tick(window)
    /// Where the sender's song stands: the position of its next pulse after a start, continue or
    /// song position, then counted on per pulse.
    private var anchor: Tick = 0
    private var pulsesSinceAnchor = -1
    private var lastPulseTime: Double?
    /// The sender's transport runs.
    public private(set) var isRunning = false

    public init() {}

    /// One message, at `time` seconds on any steady clock. Returns what the transport should do.
    public mutating func receive(status: UInt8, _ data1: UInt8 = 0, _ data2: UInt8 = 0, at time: Double) -> Action? {
        switch status {
        case 0xF8:
            pulse(at: time)
            if isRunning, time.isFinite {
                pulsesSinceAnchor += 1
                lastPulseTime = time
            }
            return nil
        case 0xFA:
            resetPulseTiming()
            reanchor(at: 0)
            isRunning = true
            return .start
        case 0xFB:
            resetPulseTiming()
            reanchor(at: nextPulsePosition)
            isRunning = true
            return .resume
        case 0xFC:
            resetPulseTiming()
            reanchor(at: nextPulsePosition)
            isRunning = false
            return .stop
        case 0xF2:
            let sixteenths = Int(data1 & 0x7F) | Int(data2 & 0x7F) << 7
            reanchor(at: Tick(sixteenths) * MusicalTime.ticksPerQuarter / 4)
            return .position(sixteenths)
        default:
            return nil
        }
    }

    /// A device may clock while stopped, or go silent and resume clocking
    /// before Continue. Never count the gap as a beat or join two partial
    /// measurements. Keep a confirmed tempo available for immediate playback.
    private mutating func resetPulseTiming() {
        lastPulse = nil
        lastInterval = nil
        coincident = 0
        strikes = 0
        longIntervals.removeAll(keepingCapacity: true)
        if tempo == nil { startStretch(with: []) }
    }

    /// The tick the sender's next pulse stands for.
    private var nextPulsePosition: Tick { anchor + Tick(pulsesSinceAnchor + 1) * Self.ticksPerPulse }

    private mutating func reanchor(at tick: Tick) {
        anchor = tick
        pulsesSinceAnchor = -1
        lastPulseTime = nil
    }

    /// Where the sender's song stood at `time` (same clock as `receive`), in fractional ticks:
    /// its last pulse, carried on at its tempo for at most one pulse. Nil while it is stopped or
    /// before its first pulse.
    public func position(at time: Double) -> Double? {
        guard isRunning, pulsesSinceAnchor >= 0, let pulseTime = lastPulseTime, time.isFinite else { return nil }
        let base = Double(anchor + Tick(pulsesSinceAnchor) * Self.ticksPerPulse)
        guard let tempo else { return base }
        let interval = 60 / (tempo * Double(Self.window))
        let along = Swift.min(Swift.max((time - pulseTime) / interval, 0), 1)
        return base + along * Double(Self.ticksPerPulse)
    }

    /// Song Position Pointer is absolute. Keep an intro before a selected loop, then
    /// seek to the same offset in the loop even when the sender is many passes ahead.
    public static func songTick(_ tick: Tick, loop: Range<Tick>?) -> Tick {
        guard let loop, !loop.isEmpty, loop.lowerBound >= 0, tick >= loop.upperBound else { return tick }
        let length = loop.upperBound - loop.lowerBound
        return loop.lowerBound + (tick - loop.lowerBound) % length
    }

    /// The sender counts pulses continuously. The rendered song wraps. Compare phase
    /// across the seam without mistaking another pass for a seek of an entire loop.
    public static func phaseGap(clock: Double, heard: Double, loop: Range<Tick>?) -> Double {
        let gap = clock - heard
        guard let loop, !loop.isEmpty, loop.lowerBound >= 0, gap.isFinite else { return gap }
        let start = Double(loop.lowerBound)
        // A selected loop can have a linear intro. A whole-song loop has none:
        // output latency can put the heard tick below zero on either side of a wrap.
        guard clock >= start, start == 0 || heard >= start || clock >= Double(loop.upperBound) else { return gap }
        return gap.remainder(dividingBy: Double(loop.upperBound - loop.lowerBound))
    }

    /// Whether a buffer that was rendered with `samplesPerTick` plays at `tempo`. The engine takes a new tempo with
    /// its next buffer, and a jump asked for now lands in that tempo too. Before such a buffer was heard, the gap to
    /// the clock and the jump over it would be counted in the old tempo: a song at 100 BPM would land 65 ms off a
    /// clock at 150, near enough to be slid into place for half a minute instead of being jumped again.
    public static func plays(_ tempo: Double, samplesPerTick: Double, sampleRate: Double) -> Bool {
        let expected = 60 * sampleRate / (tempo * Double(MusicalTime.ticksPerQuarter))
        guard expected.isFinite, expected > 0 else { return false }
        return Swift.abs(samplesPerTick - expected) <= expected * 0.001
    }

    private mutating func pulse(at time: Double) {
        guard time.isFinite else { return }
        guard let last = lastPulse else { lastPulse = time; return }
        if time == last {
            coincident = min(coincident + 1, Self.window)
            return
        }
        guard time > last else { return }
        let count = coincident + 1
        coincident = 0
        lastPulse = time
        let interval = (time - last) / Double(count)
        // A frozen clock cannot supply a full measurement. Do not extrapolate it
        // into the next window, or infer a slowdown from one long packet alone.
        guard count <= Self.window, interval.isFinite, interval > 0 else {
            longIntervals.removeAll(keepingCapacity: true)
            startStretch(with: [])
            return
        }
        if let tempo, interval > Self.gapFactor * 60 / (tempo * Double(Self.window)) {
            longIntervals.append(interval)
            guard longIntervals.count >= Self.slowdownEvidence,
                  let low = longIntervals.min(), let high = longIntervals.max(), high <= low * 1.1 else {
                if longIntervals.count >= Self.slowdownEvidence { longIntervals.removeFirst() }
                return
            }
            if isSteady { turned = true }
            startStretch(with: longIntervals)
            longIntervals.removeAll()
            self.tempo = nil
            pace = nil
            isTurning = false
            return
        }
        longIntervals.removeAll()
        if let lastInterval { jitter += (Swift.abs(interval - lastInterval) * Double(count) - jitter) / Double(Self.window) }
        lastInterval = interval
        stretch.pulses += count
        stretch.seconds += interval * Double(count)
        for _ in 0..<count { intervals.append(interval) }
        if let longest = Self.windows.last, intervals.count > longest { intervals.removeFirst(intervals.count - longest) }
        measure()
    }

    private mutating func startStretch(with last: [Double]) {
        intervals = last
        stretch = (last.count, last.reduce(0, +))
    }

    /// The tempo has stood for a quarter note.
    private var isSteady: Bool { pace != nil && !isTurning && stretch.pulses >= Self.window }

    /// The tempo of the pulses that came in. It stands until a window ends farther from where it puts the pulses than
    /// uneven ones explain, a few times in a row on the same side. The pulses since then have the new one.
    private mutating func measure() {
        guard let pace, !isTurning else {
            if stretch.pulses >= (pace == nil ? Self.window : Self.turnPulses) { state() }
            return
        }
        /// How much later than at `pace` the last pulses ended, for every number of them.
        var late: [Double] = []
        late.reserveCapacity(intervals.count + 1)
        late.append(0)
        for interval in intervals.reversed() { late.append(late[late.count - 1] + interval - pace) }
        let uneven = Swift.max(Self.evenness, 2.2 * jitter)
        // Both ends of a window are uneven, and so were those of the pulses the tempo was averaged over.
        guard let window = Self.windows.first(where: {
            $0 < late.count && Swift.abs(late[$0]) > uneven * (1 + Double($0) / Double(measuredOver))
        }) else {
            strikes = 0
            if stretch.pulses >= refinesAt { refine(from: pace) }
            return
        }
        strikes = late[window] > 0 ? Swift.max(strikes, 0) + 1 : Swift.min(strikes, 0) - 1
        guard Swift.abs(strikes) >= Self.turnEvidence else { return }
        // Before the change the pulses fitted: it lies where the last ones already make up what the window is off.
        let since = late.firstIndex { Swift.abs($0) >= Swift.abs(late[window]) - uneven } ?? window
        if isSteady { turned = true }
        isTurning = true
        strikes = 0
        startStretch(with: Array(intervals.suffix(Swift.max(since, 1))))
        if stretch.pulses >= Self.turnPulses { state() }
    }

    /// Twice the pulses are twice as exact. A tempo from eight quarter notes stays the number it is unless `PhaseLock`
    /// would have to slide the song half a millisecond a second for it.
    private mutating func refine(from pace: Double) {
        let isShort = measuredOver < 8 * Self.window
        if isShort || Swift.abs(stretch.seconds / Double(stretch.pulses) - pace) > 0.0005 * pace { state() }
        refinesAt = 2 * stretch.pulses
    }

    private mutating func state() {
        let mean = stretch.seconds / Double(stretch.pulses)
        guard mean.isFinite, mean > 0 else { return }
        pace = mean
        measuredOver = stretch.pulses
        refinesAt = 2 * stretch.pulses
        isTurning = false
        let bpm = 60 / (mean * Double(Self.window))
        // To a hundredth of a BPM: a sender's jitter must not make the tempo wander.
        tempo = Swift.min(Swift.max((bpm * 100).rounded() / 100, Tempo.range.lowerBound), Tempo.range.upperBound)
    }

    /// True once when the sender has moved to another tempo and kept it for a quarter note. Until then the song ran at
    /// the old one, so this is the moment to land on the sender's beat instead of sliding there.
    public mutating func hasTurned() -> Bool {
        guard turned, isSteady else { return false }
        turned = false
        return true
    }
}

extension ClockFollower {
    /// The song as the engine plays it while a followed clock sets the tempo: the clock's `tempo`
    /// in place of the song's, within `Tempo.range`, and none of the song's own tempo changes —
    /// they would run the song off the clock. Nil, or a tempo that is not a number, keeps the
    /// song's tempo until the clock's is known. The song itself is never written: it keeps its
    /// tempo and its undo history while another device sets the pace.
    ///
    /// Every snapshot the engine publishes, every seek, every placement and every automation
    /// point goes through this one function while following, so none of them is computed from
    /// the song's own map while the clock plays another (review 2026-10-28, 2.2).
    ///
    /// A jam's host (W16) also owns the time signature: `signature`, when it is one a song can
    /// have, is played in place of the song's, so the click and the bar lines are the host's. A MIDI
    /// clock carries none and passes nil; the song's own signature, like its tempo, waits
    /// underneath unchanged.
    public static func played(_ project: Project, tempo: Double?, signature: TimeSignature? = nil) -> Project {
        var played = project
        played.tempoChanges = []
        if let tempo, tempo.isFinite {
            played.tempo = Swift.min(Swift.max(tempo, Tempo.range.lowerBound), Tempo.range.upperBound)
        }
        if let signature, signature.isValid {
            // The host's meter is the one meter: none of the song's own changes either.
            played.timeSignature = signature
            played.timeSignatureChanges = []
        }
        return played
    }
}
