import Foundation

/// One note heard in a recording by `NoteTranscriber`: where it starts and how long it lasts, in
/// seconds from the first sample, its pitch as the median fundamental of its frames, and a
/// velocity from its loudest moment.
public struct TranscribedNote: Equatable, Sendable {
    public var start: Double
    public var length: Double
    /// The median fundamental over the note, in hertz.
    public var hertz: Double
    /// 1 … 127, from the note's loudest 5 ms (`NoteTranscriber.velocity(forDecibels:)`).
    public var velocity: Int
    /// The recording holds next to no energy at this pitch, only at multiples of it, or little of
    /// the note had a clear pitch: two tones at once can read as a third nobody played.
    public var isUncertain: Bool
    /// The pitch as it moved, one reading about every 5 ms: seconds from the note's start, hertz.
    public var contour: [PitchPoint]

    public struct PitchPoint: Equatable, Sendable {
        public var time: Double
        public var hertz: Double

        public init(time: Double, hertz: Double) {
            self.time = time
            self.hertz = hertz
        }
    }

    public init(start: Double, length: Double, hertz: Double, velocity: Int, isUncertain: Bool = false, contour: [PitchPoint] = []) {
        self.start = start
        self.length = length
        self.hertz = hertz
        self.velocity = velocity
        self.isUncertain = isUncertain
        self.contour = contour
    }
}

/// What `NoteTranscriber` heard: the notes, rising, and how much of the sounding recording had
/// one clear pitch — low for a chord, a drum loop or noise, where only the leading voice (or
/// nothing) is found.
public struct Transcription: Equatable, Sendable {
    public var notes: [TranscribedNote]
    /// Of the frames loud enough to sound, the share with one pitch, 0 … 1; 0 when nothing sounds.
    public var voicedShare: Double
    /// Tones with a pitch of their own that were left out because they are shorter than a note.
    public var tooShort: Int

    public init(notes: [TranscribedNote], voicedShare: Double, tooShort: Int = 0) {
        self.notes = notes
        self.voicedShare = voicedShare
        self.tooShort = tooShort
    }
}

/// Audio to MIDI for ONE voice (A2M, 2026-11-04): a melody sung, whistled or played on a
/// single-note instrument becomes notes. No model and no dependency — three measurements that
/// already exist, combined by rules:
///
/// - the pitch, frame by frame, from `PitchTracker` (YIN), each reading placed at the middle of
///   the window it measured, so the tracker's latency does not move the notes;
/// - the level of every hop (5 ms) as RMS — it decides where sound starts and stops, with
///   hysteresis (a higher level to start than to keep sounding) so a note's tail does not flutter,
///   and the velocity;
/// - the onsets from `OnsetDetector`, which split a repeated note of the same pitch where it is
///   struck again, and pin a note's start to the millisecond.
///
/// Inside a sounding stretch a note changes pitch only when the new pitch holds for
/// `changeFrames` frames and lies more than `changeSemitones` away from the note's median. A wide
/// vibrato leaves it again and again: pieces that swing to and fro are joined to one note, unless
/// the pitch rests on two steps, which is a trill (`joiningVibrato`). A slide between two notes is
/// time of those notes, not a hole and not a run (`sharingGlides`). Frames without a clear pitch (a consonant, a breath, a
/// chord) are a gap: a short one is bridged, a longer one ends the note. A tone shorter than
/// `minimumLength`, or one a faster line leaves less than that of, is dropped and counted. Pure
/// arithmetic: the same samples always give the same notes.
///
/// Offline only — it allocates. Polyphonic material is not separated; on a chord YIN finds one
/// pitch at best, and `voicedShare` says how little of the recording had one.
public enum NoteTranscriber {
    /// A pitch must leave the note's median by more than this to start a new note …
    public static let changeSemitones = 0.7
    /// … and stay there for this many frames (about 21 ms at 48 kHz).
    public static let changeFrames = 4
    /// A gap without pitch inside sound is bridged up to this long, in seconds.
    public static let maximumGap = 0.05
    /// The shortest note kept, in seconds.
    public static let minimumLength = 0.06
    /// The highest pitch looked for: a piccolo's top, a whistle's.
    public static let maximumHertz = 4_200.0
    /// The fewest frames with a pitch a note must have.
    public static let minimumVoicedFrames = 3
    /// Sound starts this far below the recording's loudest frame, and never below `floorDecibels`.
    public static let startBelowPeak = 40.0
    public static let floorDecibels = -60.0
    /// Sound stops this far below where it starts (the hysteresis).
    public static let stopBelowStart = 8.0
    /// An onset this close to a note's start, in seconds, is where the note starts.
    public static let onsetReach = 0.03
    /// An onset splits a note only where the level rises by this much around it, in dB — a new
    /// stroke, not a wobble of the same tone.
    public static let reattackRise = 6.0
    /// … or by this much within about 20 ms: a string struck again while it still rings. A tremolo
    /// takes longer for the same rise.
    static let sharpRise = 3.0

    /// The widest swing of a vibrato between its turns, in semitones; a whole-tone trill lies past it.
    static let vibratoStep = 1.85
    /// How long half a swing lasts, in seconds: about 3.5 to 14 swings a second.
    static let vibratoHalf = 0.035...0.14
    /// The least share of its time a vibrato spends in the middle half of its way.
    static let vibratoMiddle = 0.27
    /// A short piece whose pitch moves on by this many semitones is on its way, not a note.
    static let glideSemitones = 0.7
    /// So is a piece up to this long, in seconds, that moves on without a rest at this many
    /// semitones a second: a part of a long slide.
    static let longestGlide = 0.5
    static let glideSpeed = 3.0
    /// A pitch that stays within this many semitones for `changeFrames` frames rests.
    static let restSemitones = 0.35
    /// How long it rests at least inside a longer piece, in seconds.
    static let restSeconds = 0.055
    /// A fundamental this far below its strongest partial, in dB, is not in the recording.
    static let fundamentalFloor = -40.0

    /// The velocity of a note whose loudest frame is `decibels` dBFS (RMS): −54 dB and below is 1,
    /// −6 dB and above 127, in proportion between.
    public static func velocity(forDecibels decibels: Double) -> Int {
        guard decibels.isFinite else { return 1 }
        let share = Swift.min(Swift.max((decibels + 54) / 48, 0), 1)
        return Swift.min(Swift.max(1 + Int((126 * share).rounded()), 1), 127)
    }

    /// The notes in `samples`; nil when `isCancelled` returned true (it is asked once per hop).
    public static func transcribe(_ samples: [Float], sampleRate: Double,
                                  isCancelled: () -> Bool = { false }) -> Transcription? {
        let rate = sampleRate.isFinite && sampleRate >= 8_000 ? sampleRate : 48_000
        let tracker = PitchTracker(sampleRate: rate, maximumHertz: maximumHertz, leavesEdgeOut: true)
        let hop = tracker.hop
        let frameCount = samples.count / hop
        guard frameCount > 0 else { return Transcription(notes: [], voicedShare: 0) }

        // The tracker's window in input samples (`PitchTracker`: two periods of its lowest pitch,
        // in averaged samples). A reading describes the window that ends where it is taken.
        let analysedRate = rate / Double(tracker.factor)
        let window = 2 * Int(analysedRate / PitchTracker.minimumHertz) * tracker.factor

        var level = [Double](repeating: -200, count: frameCount)
        var hertz = [Double](repeating: 0, count: frameCount)
        var onsetDetector = OnsetDetector(sampleRate: rate)
        for frame in 0..<frameCount {
            if isCancelled() { return nil }
            let first = frame * hop
            var energy = 0.0
            for index in first..<(first + hop) {
                let raw = samples[index]
                let sample = raw.isFinite ? raw : 0
                energy += Double(sample) * Double(sample)
                if tracker.push(sample) {
                    let centre = index + 1 - window / 2
                    if centre >= 0, tracker.period > 0 {
                        let at = centre / hop
                        if at < frameCount { hertz[at] = tracker.frequency }
                    }
                }
            }
            let rms = (energy / Double(hop)).squareRoot()
            level[frame] = rms > 1e-10 ? 20 * Foundation.log10(rms) : -200
            samples.withUnsafeBufferPointer { buffer in
                if let base = buffer.baseAddress { onsetDetector.process(base + first, count: hop) }
            }
        }
        let onsets = onsetDetector.onsets
        let seconds = Double(hop) / rate

        guard let peak = level.max(), peak > floorDecibels else { return Transcription(notes: [], voicedShare: 0) }
        let startLevel = Swift.max(floorDecibels, peak - startBelowPeak)
        let stopLevel = startLevel - stopBelowStart
        let gapFrames = Swift.max(1, Int((maximumGap / seconds).rounded()))

        var segments: [Segment] = []
        var current: Segment?
        var pending: [(frame: Int, midi: Double)] = []
        var sounding = false
        var soundStart = 0
        var unvoicedRun = 0
        var soundingFrames = 0, voicedFrames = 0

        func close(at end: Int) {
            if var note = current {
                note.end = end
                segments.append(note)
            }
            current = nil
            pending.removeAll()
        }

        for frame in 0..<frameCount {
            if isCancelled() { return nil }
            let wasSounding = sounding
            sounding = wasSounding ? level[frame] >= stopLevel : level[frame] >= startLevel
            if !sounding {
                if wasSounding { close(at: frame) }
                unvoicedRun = 0
                continue
            }
            if !wasSounding { soundStart = frame }
            soundingFrames += 1
            guard hertz[frame] > 0 else {
                unvoicedRun += 1
                if unvoicedRun == gapFrames + 1, let note = current {
                    // The gap is too long to bridge: the note ended where its pitch did.
                    close(at: Swift.max(note.start + 1, frame - gapFrames))
                    soundStart = frame + 1
                }
                continue
            }
            voicedFrames += 1
            unvoicedRun = 0
            let midi = 69 + 12 * Foundation.log2(hertz[frame] / 440)
            guard var note = current else {
                // A note begins where its sound did, if that was only the tracker's latency ago.
                let lead = Int((Double(window) / Double(hop)).rounded()) + 2
                let start = frame - soundStart <= lead ? soundStart : frame
                var first = Segment(start: start)
                first.add(midi, frame: frame, level: level[frame])
                current = first
                continue
            }
            if Swift.abs(midi - note.median) <= changeSemitones {
                pending.removeAll()
                note.add(midi, frame: frame, level: level[frame])
                current = note
                continue
            }
            if let last = pending.last, Swift.abs(midi - last.midi) > changeSemitones { pending.removeAll() }
            pending.append((frame, midi))
            if pending.count >= changeFrames {
                let change = pending[0].frame
                let moved = pending
                close(at: change)
                var next = Segment(start: change)
                for entry in moved { next.add(entry.midi, frame: entry.frame, level: level[entry.frame]) }
                current = next
            }
        }
        close(at: frameCount)

        let pitches = hertz.map { $0 > 0 ? 69 + 12 * Foundation.log2($0 / 440) : nil }
        // Where a note stands beside silence, its edge is the first or last sample past the gate, not the hop it fell in.
        let edges = Edges(samples: samples, hop: hop, level: level, start: startLevel, stop: stopLevel)
        let pieces = joiningVibrato(segments, pitches: pitches, level: level, seconds: seconds)
            .flatMap { split($0, at: onsets, level: level, seconds: seconds) }
        let (kept, tooShort) = sharingGlides(pieces, pitches: pitches, edges: edges, seconds: seconds)
        var notes: [TranscribedNote] = []
        for piece in kept {
            if isCancelled() { return nil }
            var start = edges.start(of: piece) / rate
            let end = edges.end(of: piece) / rate
            if let onset = onsets.min(by: { Swift.abs($0 - start) < Swift.abs($1 - start) }),
               Swift.abs(onset - start) <= onsetReach, onset < end {
                start = onset
            }
            let read = 440 * Foundation.pow(2, (piece.median - 69) / 12)
            let multiple = soundingMultiple(samples, from: Int(start * rate), to: Int(end * rate), hertz: read, rate: rate)
            let factor = Double(multiple ?? 1)
            let hertz = read * factor
            let contour = (piece.start..<piece.end).compactMap { frame in
                pitches[frame].map { TranscribedNote.PitchPoint(time: Swift.max(0, (Double(frame) + 0.5) * seconds - start),
                                                                hertz: factor * 440 * Foundation.pow(2, ($0 - 69) / 12)) }
            }
            let unclear = piece.isMoving || multiple == nil || Double(contour.count) < 0.5 * Double(piece.end - piece.start)
            notes.append(TranscribedNote(start: start, length: end - start, hertz: hertz,
                                         velocity: velocity(forDecibels: piece.loudest), isUncertain: unclear, contour: contour))
        }
        let share = soundingFrames > 0 ? Double(voicedFrames) / Double(soundingFrames) : 0
        return Transcription(notes: notes, voicedShare: share, tooShort: tooShort)
    }

    /// The sample a note beside silence begins and ends on.
    private struct Edges {
        let samples: [Float]
        let hop: Int
        let level: [Double]
        let start: Double
        let stop: Double

        func start(of piece: Segment) -> Double {
            let from = piece.start
            guard from == 0 || level[from - 1] < stop else { return Double(from * hop) }
            let gate = Float(Foundation.pow(10, start / 20))
            let range = Swift.max(0, (from - 1) * hop)..<Swift.min(samples.count, (from + 2) * hop)
            return Double(range.first { Swift.abs(samples[$0]) >= gate } ?? from * hop)
        }

        func end(of piece: Segment) -> Double {
            let to = piece.end
            guard to >= level.count || level[to] < stop else { return Double(to * hop) }
            let gate = Float(Foundation.pow(10, stop / 20))
            let range = Swift.max(piece.start * hop, (to - 2) * hop)..<Swift.min(samples.count, (to + 1) * hop)
            return Double(range.last { Swift.abs(samples[$0]) >= gate }.map { $0 + 1 } ?? to * hop)
        }
    }

    /// Segments that follow one another without a gap, swinging to and fro around one pitch as a
    /// voice's vibrato does, as one. A trill swings too, but rests on its two steps: a sine is in
    /// the middle half of its way a third of the time, a trill only while it changes.
    private static func joiningVibrato(_ segments: [Segment], pitches: [Double?], level: [Double], seconds: Double) -> [Segment] {
        var result: [Segment] = []
        var index = 0
        while index < segments.count {
            var last = index
            while last + 1 < segments.count, segments[last + 1].start == segments[last].end {
                let step = segments[last + 1].median - segments[last].median
                guard Swift.abs(step) <= vibratoStep else { break }
                if last > index {
                    let before = segments[last].median - segments[last - 1].median
                    let length = Double(segments[last].end - segments[last].start) * seconds
                    guard step * before < 0, vibratoHalf.contains(length) else { break }
                }
                last += 1
            }
            if last - index >= 2 {
                let inner = (segments[index + 1].start..<segments[last - 1].end).compactMap { pitches[$0] }.sorted()
                let low = inner[inner.count / 20], high = inner[inner.count - 1 - inner.count / 20]
                let middle = inner.filter { Swift.abs($0 - (low + high) / 2) < (high - low) / 4 }.count
                // A note held before or after the swinging one, away from its middle, stays a note.
                func isApart(_ piece: Segment) -> Bool {
                    rests(piece) && Swift.abs(piece.median - (low + high) / 2) > (high - low) / 4
                }
                if isApart(segments[index]) {
                    result.append(segments[index])
                    index += 1
                    continue
                }
                if last - index > 2, isApart(segments[last]) { last -= 1 }
                if Double(middle) >= vibratoMiddle * Double(inner.count) {
                    var whole = Segment(start: segments[index].start)
                    for frame in segments[index].start..<segments[last].end {
                        if let pitch = pitches[frame] { whole.add(pitch, frame: frame, level: level[frame]) }
                    }
                    whole.end = segments[last].end
                    result.append(whole)
                    index = last + 1
                    continue
                }
            }
            result.append(segments[index])
            index += 1
        }
        // A voice that starts away from the middle of its vibrato: the first half swing stands
        // alone until the median has found the middle. The note after it swings across that pitch.
        var joined: [Segment] = []
        for segment in result {
            if let first = joined.last, first.end == segment.start,
               Double(first.end - first.start) * seconds <= 1.25 * vibratoHalf.upperBound,
               segment.end - segment.start > 2 * (first.end - first.start), !rests(first),
               Swift.abs(first.median - segment.median) <= vibratoStep / 2 {
                let edge = segment.frames.count / 20
                if first.median >= segment.frames[edge] - 0.1, first.median <= segment.frames[segment.frames.count - 1 - edge] + 0.1 {
                    var whole = first
                    for entry in segment.voiced { whole.add(entry.midi, frame: entry.frame, level: entry.level) }
                    whole.end = segment.end
                    joined[joined.count - 1] = whole
                    continue
                }
            }
            joined.append(segment)
        }
        return joined
    }

    /// The pieces long enough to be a note that hold a pitch. One that is too short, or that only
    /// passes through, gives its time to the notes it touches: between two of them the border lies
    /// where the pitch crosses the middle of the way.
    private static func sharingGlides(_ pieces: [Segment], pitches: [Double?], edges: Edges, seconds: Double) -> ([Segment], tooShort: Int) {
        var kept: [Segment] = []
        var waiting: [Segment] = []
        var tooShort = 0
        let rate = Double(edges.hop) / seconds
        /// A tone of its own, not a scrape and not the way from one note to the next.
        func isTone(_ piece: Segment, beside notes: [Segment] = []) -> Bool {
            guard Double(piece.frames.count) * seconds >= 0.02 else { return false }
            if notes.isEmpty { return !glides(piece, seconds: seconds) }
            guard let still = piece.stillest(changeFrames), rests(still, in: piece, count: changeFrames) else { return false }
            return notes.allSatisfy { Swift.abs($0.median - still.pitch) > changeSemitones }
        }
        func dropWaiting() {
            guard let first = waiting.first, let last = waiting.last else { return }
            if let note = kept.last, note.end == first.start {
                tooShort += waiting.filter { isTone($0, beside: [note]) }.count
                kept[kept.count - 1].end = last.end
            } else if let note = settled(waiting) {
                kept.append(note)
            } else {
                tooShort += waiting.filter { isTone($0) }.count
            }
            waiting.removeAll()
        }
        /// Pieces between two silences that no note beside them can take: one short note, at the
        /// pitch it comes to rest on. Nil when they are too short, or several tones.
        func settled(_ pieces: [Segment]) -> Segment? {
            guard let first = pieces.first, let last = pieces.last, pieces.filter({ isTone($0) }).count <= 1,
                  (edges.end(of: last) - edges.start(of: first)) / rate >= minimumLength - 0.000_5 else { return nil }
            var whole = Segment(start: first.start)
            for piece in pieces { for entry in piece.voiced { whole.add(entry.midi, frame: entry.frame, level: entry.level) } }
            whole.end = last.end
            guard whole.voiced.count >= minimumVoicedFrames, 2 * whole.voiced.count >= whole.end - whole.start,
                  let still = whole.stillest(Swift.max(changeFrames, whole.voiced.count / 3)) else { return nil }
            whole.rest = still.pitch
            whole.isMoving = !rests(still, in: whole, count: Swift.max(changeFrames, whole.voiced.count / 3))
            return whole
        }
        for piece in pieces {
            if let last = waiting.last, last.end != piece.start { dropWaiting() }
            let long = (edges.end(of: piece) - edges.start(of: piece)) / rate >= minimumLength - 0.000_5
            guard piece.frames.count >= minimumVoicedFrames, long, !glides(piece, seconds: seconds) else {
                waiting.append(piece)
                continue
            }
            var note = piece
            if let first = waiting.first {
                if let before = kept.last, before.end == first.start {
                    tooShort += waiting.filter { isTone($0, beside: [before, note]) }.count
                    let middle = (before.median + note.median) / 2, rises = note.median > before.median
                    let border = (first.start..<note.start).first { frame in
                        pitches[frame].map { rises ? $0 >= middle : $0 <= middle } ?? false
                    } ?? (first.start + note.start) / 2
                    kept[kept.count - 1].end = border
                    note.start = border
                } else {
                    tooShort += waiting.filter { isTone($0, beside: [note]) }.count
                    note.start = first.start
                }
                waiting.removeAll()
            }
            kept.append(note)
        }
        dropWaiting()
        return (kept, tooShort)
    }

    /// Whether a piece only passes through: its pitch moves on by `glideSemitones` from end to end,
    /// and a longer one moves the same way as fast in both halves and rests nowhere, as a note does
    /// that is reached by one glide and left by the next.
    private static func glides(_ piece: Segment, seconds: Double) -> Bool {
        let length = Double(piece.end - piece.start) * seconds
        guard piece.voiced.count >= 3, length <= longestGlide else { return false }
        let whole = slope(piece.voiced[...])
        guard Swift.abs(whole) * Double(piece.voiced.count) >= glideSemitones else { return false }
        if length <= vibratoHalf.upperBound { return true }
        let half = piece.voiced.count / 2, rest = Swift.max(changeFrames, Int((restSeconds / seconds).rounded()))
        if let still = piece.stillest(rest), rests(still, in: piece, count: rest) { return false }
        return Swift.abs(whole) / seconds >= glideSpeed
            && [slope(piece.voiced[..<half]), slope(piece.voiced[half...])].allSatisfy { $0 * whole > 0 && Swift.abs($0) >= Swift.abs(whole) / 2 }
    }

    /// Whether the stillest `count` readings of a piece are a rest, not a stretch of its slide.
    private static func rests(_ still: (pitch: Double, range: Double), in piece: Segment, count: Int) -> Bool {
        guard still.range <= restSemitones else { return false }
        let way = Swift.abs(slope(piece.voiced[...]))
        return way * Double(piece.voiced.count) < glideSemitones || still.range < way * Double(count - 1) / 2
    }

    /// Semitones a frame, the straight line closest to the readings.
    private static func slope(_ voiced: ArraySlice<(frame: Int, midi: Double, level: Double)>) -> Double {
        let count = Double(voiced.count)
        guard count >= 2 else { return 0 }
        let middleFrame = voiced.reduce(0) { $0 + Double($1.frame) } / count
        let middlePitch = voiced.reduce(0) { $0 + $1.midi } / count
        var across = 0.0, along = 0.0
        for entry in voiced {
            let frame = Double(entry.frame) - middleFrame
            across += frame * (entry.midi - middlePitch)
            along += frame * frame
        }
        return along > 0 ? across / along : 0
    }

    /// Whether the middle half of the readings lies on one pitch: a note, not half a swing.
    private static func rests(_ piece: Segment) -> Bool {
        let count = piece.frames.count
        return count >= changeFrames && piece.frames[count * 3 / 4] - piece.frames[count / 4] < 0.1
    }

    /// What sounds in the middle of the note, as a multiple of the `hertz` read: 1 when the
    /// recording holds that pitch; 2 … 4 when everything it holds is a multiple of that one, so a
    /// longer period was read than was played; nil when the pitch is missing and no single
    /// multiple explains the rest — two tones at once, or a recording without its low end.
    private static func soundingMultiple(_ samples: [Float], from: Int, to: Int, hertz: Double, rate: Double) -> Int? {
        let length = Swift.min(to - from, Int(rate * 0.2))
        guard from >= 0, to <= samples.count, length > 0 else { return 1 }
        let first = from + (to - from - length) / 2
        func power(at frequency: Double) -> Double {
            let turn = 2 * Double.pi * frequency / rate, window = 2 * Double.pi / Double(length)
            var real = 0.0, imaginary = 0.0
            for index in 0..<length {
                let raw = samples[first + index]
                guard raw.isFinite else { continue }
                let value = Double(raw) * (0.5 - 0.5 * Foundation.cos(window * Double(index)))
                real += value * Foundation.cos(turn * Double(index))
                imaginary += value * Foundation.sin(turn * Double(index))
            }
            return real * real + imaginary * imaginary
        }
        let partials = (1...12).filter { Double($0) * hertz < rate / 2 }.map { (number: $0, power: power(at: Double($0) * hertz)) }
        guard let strongest = partials.map(\.power).max(), strongest > 0 else { return 1 }
        let present = partials.filter { 10 * Foundation.log10(Swift.max($0.power, 1e-30) / strongest) >= fundamentalFloor }.map(\.number)
        if present.contains(1) { return 1 }
        return (2...4).first { multiple in present.contains(multiple) && present.allSatisfy { $0 % multiple == 0 } }
    }

    /// A stretch of frames with one pitch: frames `start ..< end`, the pitches of its voiced frames
    /// (MIDI, fractional) kept sorted for the median, and its loudest frame in dB.
    struct Segment {
        var start: Int
        var end: Int
        var frames: [Double] = []
        var loudest = -200.0
        /// Pitches with the frame each came from, for a split.
        var voiced: [(frame: Int, midi: Double, level: Double)] = []
        /// The pitch a short note comes to rest on, in place of its median.
        var rest: Double?
        /// Its pitch never rests.
        var isMoving = false

        init(start: Int) {
            self.start = start
            end = start
        }

        /// A voiced frame: its pitch joins the median, and the stretch reaches past it.
        mutating func add(_ midi: Double, frame: Int, level: Double) {
            let at = frames.firstIndex(where: { $0 > midi }) ?? frames.count
            frames.insert(midi, at: at)
            loudest = Swift.max(loudest, level)
            voiced.append((frame, midi, level))
            end = Swift.max(end, frame + 1)
        }

        /// The `count` readings in a row that move least: their middle pitch and how far they move.
        func stillest(_ count: Int) -> (pitch: Double, range: Double)? {
            guard count > 0, voiced.count >= count else { return nil }
            return (0...(voiced.count - count)).map { first -> (pitch: Double, range: Double) in
                let window = voiced[first..<(first + count)].map(\.midi).sorted()
                return (window[count / 2], window[count - 1] - window[0])
            }.min { $0.range < $1.range }
        }

        var median: Double {
            if let rest { return rest }
            guard !frames.isEmpty else { return 0 }
            let middle = frames.count / 2
            return frames.count % 2 == 1 ? frames[middle] : (frames[middle - 1] + frames[middle]) / 2
        }
    }

    /// `segment` cut where a new stroke of the same pitch begins: an onset at least the shortest
    /// note from either end, where the level rises by `reattackRise` around it, or at once by `sharpRise`.
    static func split(_ segment: Segment, at onsets: [Double], level: [Double], seconds: Double) -> [Segment] {
        let shortest = Int((minimumLength / seconds).rounded(.up))
        var cuts: [Int] = []
        for onset in onsets {
            let frame = Int((onset / seconds).rounded())
            guard frame - segment.start >= shortest, segment.end - frame >= shortest,
                  frame - (cuts.last ?? segment.start) >= shortest else { continue }
            let before = level[Swift.max(segment.start, frame - 4)...frame].min() ?? 0
            let after = level[frame...Swift.min(level.count - 1, frame + 6)].max() ?? 0
            let justBefore = level[Swift.max(segment.start, frame - 2)...frame].min() ?? 0
            let justAfter = level[frame...Swift.min(level.count - 1, frame + 2)].max() ?? 0
            if after - before >= reattackRise || justAfter - justBefore >= sharpRise { cuts.append(frame) }
        }
        guard !cuts.isEmpty else { return [segment] }
        var pieces: [Segment] = []
        var from = segment.start
        for stop in cuts + [segment.end] {
            var piece = Segment(start: from)
            for entry in segment.voiced where entry.frame >= from && entry.frame < stop {
                piece.add(entry.midi, frame: entry.frame, level: entry.level)
            }
            piece.end = stop
            pieces.append(piece)
            from = stop
        }
        return pieces
    }
}
