import Foundation

/// An audio clip's loop points, chosen in Session: where in its file a pass starts, how much of
/// the file a pass plays and how long the loop is, and whether the clip follows the song's tempo
/// from the tempo its file was played at. The clip plays at the file's own speed unless it
/// follows, so a part shorter than the loop leaves silence until the next pass and a longer one
/// is cut at the loop. Pure: the sheet edits a copy and performs `commands(for:)` as one undo
/// step when it is confirmed, so a clip that is playing takes them all at once.
public struct LoopPoints: Equatable, Sendable {
    /// First frame of the file a pass plays.
    public private(set) var offset: Int
    /// How many frames of the file a pass plays.
    public private(set) var frames: Int
    /// The loop's length.
    public private(set) var length: Tick
    /// The tempo the file was played at, within `AudioRegion.nativeBPMRange`; nil when none is known.
    public private(set) var nativeBPM: Double?
    /// Whether the clip follows the song's tempo, stretched from `nativeBPM`; never without one.
    public private(set) var followsTempo: Bool
    /// The part's length as it was last chosen, which `frames` shows as far as the file reaches
    /// after the start: a start dragged toward the file's end and back gives the part its length
    /// again instead of keeping what the end left of it.
    private var asked: Int
    /// The tempo is the song's, taken when Follow Song Tempo was turned on with none known, and
    /// none has been typed since: a guess, which is not stored while the clip does not follow.
    private var guessed = false

    /// The points `clip` has; nil for a note clip.
    public init?(_ clip: Clip) {
        guard let audio = clip.audio else { return nil }
        offset = audio.offset
        frames = audio.length
        asked = audio.length
        length = clip.length
        // What plays: a stored tempo no clip may follow is shown as none, and the clip as not
        // following, as the engine plays it.
        nativeBPM = audio.nativeBPM.flatMap { AudioRegion.nativeBPMRange.contains($0) ? $0 : nil }
        followsTempo = audio.warpBPM != nil
    }

    /// Starts each pass at `frame` of a file `fileFrames` long. The part keeps its chosen length
    /// where the file has that much left after the new start, and ends with the file where it
    /// has not.
    public mutating func setStart(_ frame: Int, fileFrames: Int) {
        guard fileFrames >= 1 else { return }
        offset = Swift.min(Swift.max(frame, 0), fileFrames - 1)
        frames = Swift.min(Swift.max(asked, 1), fileFrames - offset)
    }

    /// Plays `count` frames in each pass: at least one, at most what the file has after the start.
    public mutating func setFrames(_ count: Int, fileFrames: Int) {
        guard fileFrames >= 1, offset < fileFrames else { return }
        frames = Swift.min(Swift.max(count, 1), fileFrames - offset)
        asked = frames
    }

    /// Makes the loop `ticks` long: at least one tick, at most what a song holds.
    public mutating func setLength(_ ticks: Tick) {
        length = Swift.min(Swift.max(ticks, 1), MusicalTime.maximumTick)
    }

    /// Sets the tempo the file was played at, held to `AudioRegion.nativeBPMRange`; a value that
    /// is no number changes nothing.
    public mutating func setNativeBPM(_ bpm: Double) {
        guard bpm.isFinite else { return }
        let range = AudioRegion.nativeBPMRange
        nativeBPM = Swift.min(Swift.max(bpm, range.lowerBound), range.upperBound)
        guessed = false
    }

    /// Follows the song's tempo or plays the file at its own speed. Turned on with no tempo
    /// known, the file is taken to have been played at `songBPM`, so nothing moves until one of
    /// the two tempos does.
    public mutating func setFollowsTempo(_ on: Bool, songBPM: Double) {
        if on, nativeBPM == nil {
            setNativeBPM(songBPM.isFinite ? songBPM : Tempo.defaultBPM)
            guessed = true
        }
        followsTempo = on && nativeBPM != nil
    }

    /// The commands that give `clip` these points; empty when it has them or is a note clip. The
    /// tempo is stored when the following changes, or when it differs from the stored one and is
    /// not a guess the clip leaves unfollowed: such a guess changes nothing that plays, so Follow
    /// Song Tempo turned on and off again stores nothing and makes no undo step, while a tempo
    /// typed in between is kept for switching back on.
    public func commands(for clip: Clip) -> [Command] {
        guard let audio = clip.audio else { return [] }
        var steps: [Command] = []
        if audio.offset != offset || audio.length != frames {
            steps.append(.setClipAudio(clip.id, offset: offset, length: frames))
        }
        if clip.length != length { steps.append(.setClipLength(clip.id, length: length)) }
        let follows = followsTempo != (audio.warpBPM != nil)
        if let nativeBPM, follows || (nativeBPM != audio.nativeBPM && (followsTempo || !guessed)) {
            steps.append(.setClipWarp(clip.id, nativeBPM: nativeBPM, followsTempo: followsTempo))
        }
        return steps
    }

    /// The tempo the part's beats are counted at: the file's own where the clip follows the
    /// song's tempo — it then lasts that many beats at any tempo — and `songBPM` where it does not.
    public func countingBPM(songBPM: Double) -> Double {
        guard followsTempo, let nativeBPM else { return songBPM }
        return nativeBPM
    }

    /// How many quarter notes the part lasts in a file recorded at `rate`, played at `bpm`; nil
    /// when either is no usable number.
    public func beats(rate: Double, bpm: Double) -> Double? {
        guard rate.isFinite, rate > 0, bpm.isFinite, bpm > 0 else { return nil }
        return Double(frames) / rate * bpm / 60
    }

    // MARK: What the sheet's fields show and take

    /// Sixty-four four-beat bars in hundredths of a beat. Longer imported loops may be shortened.
    public static let loopLimit = 25_600

    public enum Adjustment: Sendable { case start, frames, length, nativeBPM }

    /// Move from the stored point, rounding only the size of the swipe. A millisecond or a
    /// hundredth of a beat on screen can represent several different frames or ticks.
    public mutating func adjust(_ field: Adjustment, increment: Bool, fileFrames: Int, rate: Double) {
        switch field {
        case .start, .frames:
            guard rate.isFinite, rate > 0, offset >= 0, offset < fileFrames else { return }
            let step = Swift.max(Self.frames(milliseconds: 10, rate: rate), 1)
            let value = field == .start ? offset : frames
            let lower = field == .start ? 0 : 1
            let upper = field == .start ? fileFrames - 1 : fileFrames - offset
            guard (lower...upper).contains(value) else { return }
            let next = increment ? value + Swift.min(step, upper - value)
                                 : value - Swift.min(step, value - lower)
            // At the file end a redundant swipe must not replace the chosen part length.
            guard next != value else { return }
            if field == .start { setStart(next, fileFrames: fileFrames) }
            else { setFrames(next, fileFrames: fileFrames) }
        case .length:
            let limit = Self.ticks(hundredthBeats: Self.loopLimit)
            if increment {
                guard length < limit else { return }
                setLength(Swift.min(limit, length + MusicalTime.ticksPerQuarter))
            } else if length > 1 {
                setLength(length - MusicalTime.ticksPerQuarter)
            }
        case .nativeBPM:
            guard followsTempo, let nativeBPM else { return }
            let range = AudioRegion.nativeBPMRange
            guard increment ? nativeBPM < range.upperBound : nativeBPM > range.lowerBound else { return }
            setNativeBPM(nativeBPM + (increment ? 1 : -1))
        }
    }

    /// `frames` of a file at `rate` in whole milliseconds; 0 when the rate is no usable number.
    public static func milliseconds(_ frames: Int, rate: Double) -> Int {
        guard rate.isFinite, rate > 0 else { return 0 }
        let value = (Double(frames) / rate * 1_000).rounded()
        return value < Double(Int.max) ? Int(Swift.max(value, 0)) : Int.max
    }

    /// `milliseconds` in frames of a file at `rate`; 0 when the rate is no usable number.
    public static func frames(milliseconds: Int, rate: Double) -> Int {
        guard rate.isFinite, rate > 0 else { return 0 }
        let value = (Double(milliseconds) / 1_000 * rate).rounded()
        return value < Double(Int.max) ? Int(Swift.max(value, 0)) : Int.max
    }

    /// A length in hundredths of a quarter note, as the loop field shows it.
    public static func hundredthBeats(_ ticks: Tick) -> Int {
        let value = (Double(ticks) * 100 / Double(MusicalTime.ticksPerQuarter)).rounded()
        return value < Double(Int.max) ? Int(Swift.max(value, 0)) : Int.max
    }

    /// Hundredths of a quarter note in ticks, at least one.
    public static func ticks(hundredthBeats: Int) -> Tick {
        let value = (Double(hundredthBeats) * Double(MusicalTime.ticksPerQuarter) / 100).rounded()
        // Both ends before the conversion: `Tick(_:)` traps on a value below `Tick.min`.
        guard value >= 1 else { return 1 }
        guard value < Double(MusicalTime.maximumTick) else { return MusicalTime.maximumTick }
        return Tick(value)
    }
}
