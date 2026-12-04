import Foundation

/// Idea on the chosen notes, the note editor's dice: new pitches, a new rhythm, or both, from a
/// seed. The same seed on the same notes gives the same result on every device, so Again is the
/// next seed and a test sees exactly one result. No model runs here, which is why the app calls it
/// an Idea, as it does the chord sketch (`IdeaEngine`).
///
/// The notes keep their ids, their count and their velocities, so the edit goes through the one
/// door as one undo step (`updateNotes`) and an undo brings back exactly what was there. What the
/// musician did not choose stays: the choice is the lock.
///
/// Pitch: each note takes a pitch of the song's scale (any pitch in a song without a key) between
/// the lowest and the highest chosen pitch, widened to an octave around their middle when they span
/// less, so a single note or a narrow phrase still has room. Notes that start together keep
/// distinct pitches while the range holds enough.
///
/// Rhythm: the notes that start together move together (a chord stays a chord). The groups, in
/// time order, take distinct steps of the magnet, chosen at random, between the first chosen start
/// and the last chosen end, also in time order; each note keeps its length, up to the clip's end.
public enum NoteDice {
    /// What the dice change.
    public enum Part: String, CaseIterable, Sendable {
        case pitch, rhythm, both
    }

    /// The chosen notes with what `part` names rolled anew from `seed`, in the song's `context`,
    /// on steps of `step` ticks inside `clip`. Nil when there is nothing to roll, the rhythm has
    /// fewer steps in its span than the notes have starts, or no draw changes anything.
    public static func rolled(_ notes: [Note], part: Part, seed: UInt64, context: MusicalContext, step: Tick,
                              in clip: Clip) -> [Note]? {
        guard !notes.isEmpty, clip.length > 0 else { return nil }
        var random = SplitMix64(seed: seed)
        // A draw can land on exactly the notes there were; the dice then draw again from the same
        // stream, so the seed still decides, and give up only when every draw is the same.
        for _ in 0..<attempts {
            var result = notes
            if part != .pitch {
                guard let timed = newRhythm(result, step: step, in: clip, random: &random) else { return nil }
                result = timed
            }
            if part != .rhythm {
                result = newPitches(result, context: context, random: &random)
            }
            if result != notes { return result }
        }
        return nil
    }

    /// How often the dice draw before they say the notes cannot change.
    static let attempts = 8

    /// The pitches a roll may take: the scale's between the chosen notes' lowest and highest pitch,
    /// widened to an octave (12 semitones) around their middle when they span less, inside 0…127.
    static func pitchRange(of notes: [Note], context: MusicalContext) -> [Int] {
        guard let lowest = notes.map(\.pitch).min(), let highest = notes.map(\.pitch).max() else { return [] }
        var low = lowest, high = highest
        if high - low < 12 {
            let middle = (low + high) / 2
            low = middle - 6
            high = middle + 6
        }
        if low < Note.pitchRange.lowerBound {
            high += Note.pitchRange.lowerBound - low
            low = Note.pitchRange.lowerBound
        }
        if high > Note.pitchRange.upperBound {
            low = Swift.max(Note.pitchRange.lowerBound, low - (high - Note.pitchRange.upperBound))
            high = Note.pitchRange.upperBound
        }
        return (low...high).filter { context.contains($0) }
    }

    private static func newPitches(_ notes: [Note], context: MusicalContext, random: inout SplitMix64) -> [Note] {
        let range = pitchRange(of: notes, context: context)
        guard !range.isEmpty else { return notes }
        var result = notes
        // Notes that start together draw without putting back, while the range lasts.
        var taken: [Tick: Set<Int>] = [:]
        for index in result.indices {
            let start = result[index].start
            var free = range.filter { !(taken[start]?.contains($0) ?? false) }
            if free.isEmpty { free = range }
            let pitch = free[pick(free.count, &random)]
            taken[start, default: []].insert(pitch)
            result[index].pitch = pitch
        }
        return result
    }

    private static func newRhythm(_ notes: [Note], step: Tick, in clip: Clip, random: inout SplitMix64) -> [Note]? {
        guard step > 0, let first = notes.map(\.start).min() else { return nil }
        let last = Swift.min(notes.map { $0.start + $0.length }.max() ?? first, clip.length)
        let starts = Set(notes.map(\.start)).sorted()
        // The slots are the magnet's steps from the first one at or after the earliest note, so a
        // take that starts off the grid still lands on it.
        let (rounded, roundedOverflow) = first.addingReportingOverflow(step - 1)
        guard !roundedOverflow else { return nil }
        let anchor = rounded / step * step
        guard last > anchor else { return nil }
        let (span, overflow) = (last - anchor).addingReportingOverflow(step - 1)
        guard !overflow else { return nil }
        let slots = Int(span / step)
        guard slots >= starts.count, slots > 0 else { return nil }
        // A partial shuffle picks `starts.count` distinct slots; sorted, they keep the time order.
        var indices = Array(0..<slots)
        for i in 0..<starts.count {
            let j = i + pick(slots - i, &random)
            indices.swapAt(i, j)
        }
        let chosen = indices.prefix(starts.count).sorted()
        var newStart: [Tick: Tick] = [:]
        for (start, slot) in zip(starts, chosen) {
            newStart[start] = anchor + Tick(slot) * step
        }
        return notes.map { note in
            var timed = note
            let start = newStart[note.start] ?? note.start
            timed.start = start
            timed.length = Swift.max(1, Swift.min(note.length, clip.length - start))
            return timed
        }
    }

    /// A whole number in 0..<count from the generator; 0 when there is nothing to choose.
    private static func pick(_ count: Int, _ random: inout SplitMix64) -> Int {
        guard count > 1 else { return 0 }
        return Int(random.next() % UInt64(count))
    }
}
