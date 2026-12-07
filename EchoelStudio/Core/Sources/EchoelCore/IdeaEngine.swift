import Foundation

/// A sketch of chords for the song's key, proposed and never written by itself (TH-6, its first
/// part: chords and an optional bass line). The musician asks for an idea, reads its chord names,
/// asks for another, and only an accept sends it through the one door as one undo step; the song's
/// key, scale, tempo and sound stay theirs. No model runs here, which is why the app calls it an
/// Idea: a seed picks among the chords `ChordSuggest` ranks, so the same seed gives the same idea
/// on every device.
///
/// How an idea is made. One chord a bar, each a chord the scale holds (never a borrowed one, so
/// every note lies in the scale). The first bar is the tonic's chord where the scale has one. Each
/// next bar takes one of the three chords `ChordSuggest.ranked` puts first after the chord before,
/// the seed choosing which, voiced close to it (`ChordSuggest.voicing`). An idea of four bars or
/// more ends on a chord of dominant function where the scale holds one, so the loop turns back to
/// its start. The bass, when asked for, plays each chord's root two octaves down in one of three
/// figures the seed picks: one long note, a note on every beat, or root then fifth where the chord
/// has a perfect fifth.
///
/// Limits, said plainly: bars are counted in the meter the request names, one chord a bar; there is
/// no melody and no drum part yet; a song without a key (chromatic), or a scale that holds fewer
/// than two chords, gets no notes and a remark that says why.
public enum IdeaEngine {
    /// What the musician asks for.
    public struct Request: Equatable, Sendable {
        /// The song's key, scale and tone system; read, never changed.
        public var context: MusicalContext
        /// The meter the bars are counted in.
        public var meter: TimeSignature
        /// How many bars, 1 … `maximumBars`; out of range is brought into it.
        public var bars: Int
        /// Which idea: the same seed is the same idea, the next seed another one.
        public var seed: UInt64
        /// Whether a bass line plays under the chords.
        public var bass: Bool
        /// Four chord strikes per bar, accented by a simulated two-qubit circuit.
        public var interferencePulse: Bool
        /// Optional MIDI kick clip. Its original onset ticks repeat from the start of the idea.
        public var kickClip: Clip?

        public init(context: MusicalContext, meter: TimeSignature, bars: Int = 4, seed: UInt64 = 0, bass: Bool = false,
                    interferencePulse: Bool = false, kickClip: Clip? = nil) {
            self.context = context
            self.meter = meter
            self.bars = bars
            self.seed = seed
            self.bass = bass
            self.interferencePulse = interferencePulse
            self.kickClip = kickClip
        }
    }

    /// One note of an idea, before it has an id: where it starts in the idea, in ticks from its
    /// first bar, and how long it sounds.
    public struct Sketch: Equatable, Sendable {
        public let pitch: Int
        public let velocity: Int
        public let start: Tick
        public let length: Tick
    }

    /// Why an idea holds no notes.
    public enum Remark: Hashable, Sendable {
        /// The song names no key (the chromatic scale), so no chord belongs to it.
        case noKey
        /// The scale holds fewer than two chords the vocabulary names.
        case tooFewChords
        case noKick, kickTooDense

        /// The sentence the page shows.
        public var sentence: String {
            switch self {
            case .noKey: "The song has no key yet (its scale is Chromatic). Choose a key and scale in the Song menu, and ideas follow it."
            case .tooFewChords: "This scale holds too few chords for a progression."
            case .noKick: "The selected clip contains no kick notes (MIDI 36). Choose another clip or the seeded rhythm."
            case .kickTooDense: "This kick pattern exceeds 4,096 bass notes. Choose fewer bars or a longer kick loop."
            }
        }
    }

    /// An idea: its chords, one a bar, and the notes that play them. A value; nothing is written
    /// until `commands(on:in:)` goes through the door.
    public struct Proposal: Equatable, Sendable {
        /// One chord a bar, in order.
        public let chords: [ChordSuggest.Chord]
        /// The chords' notes and, where asked for, the bass line's.
        public let notes: [Sketch]
        /// The idea's length in ticks: its bars in the request's meter.
        public let length: Tick
        public let remarks: [Remark]
        /// One chord note from each of the first bar’s four strikes, to audition its accents.
        public let firstBarPulses: [Sketch]
        /// Bass strikes from the selected kick loop in bar one, with the exact MIDI onset and accent.
        public fileprivate(set) var firstBarKicks: [Sketch] = []

        public var isEmpty: Bool { notes.isEmpty }

        /// The commands that put the idea on `track` as a new clip, placed on the first bar line
        /// after everything the track's arrangement holds, so it covers nothing: create the clip,
        /// add its notes, place it. One undo step when sent together. Empty for an idea without
        /// notes and for a track that is not an instrument track. Bar lines are counted in the
        /// song's first meter.
        public func commands(on track: TrackID, in project: Project) -> [Command] {
            guard !notes.isEmpty, length > 0, let target = project.track(track), target.kind == .instrument else { return [] }
            let clip = ClipID()
            let written = notes.map { (sketch: Sketch) -> Note in
                Note(pitch: sketch.pitch, velocity: sketch.velocity, start: sketch.start, length: sketch.length)
            }
            let first = IdeaEngine.firstFreeBar(on: target, barTicks: MusicalTime.ticksPerBar(project.timeSignature))
            return [.createClip(track: track, id: clip, name: Names.unique("Idea", taken: target.clips.map(\.name)), length: length),
                    .addNotes(clip, written),
                    .placeClip(track: track, id: PlacementID(), clip: clip, start: first)]
        }
    }

    /// The most bars an idea holds.
    public static let maximumBars = 16
    /// How hard the chords and the bass play: under the kit's accent, so an idea sits in a mix.
    static let chordVelocity = 80
    static let bassVelocity = 96
    /// The bass plays in the octave from C2.
    static let bassFloor = 36

    /// The idea `request` asks for. The same request always gives the same idea.
    public static func propose(_ request: Request) -> Proposal {
        let bars = Swift.min(Swift.max(request.bars, 1), maximumBars)
        let barTicks = MusicalTime.ticksPerBar(request.meter)
        guard request.context.scale != .chromatic else {
            return Proposal(chords: [], notes: [], length: 0, remarks: [.noKey], firstBarPulses: [])
        }
        let own = ChordSuggest.candidates(in: request.context).filter { !$0.borrowed }
        guard own.count >= 2, barTicks > 0 else {
            return Proposal(chords: [], notes: [], length: 0, remarks: [.tooFewChords], firstBarPulses: [])
        }
        var kickBars: [[(tick: Tick, velocity: Int)]]?
        if request.bass, let clip = request.kickClip {
            // Preserve played timing, including off-grid notes. Song swing is applied by normal
            // MIDI playback to both clips. Do not bake an additional swing offset into the bass.
            let kicks = clip.notes.filter { $0.pitch == 36 && $0.start >= 0 && $0.start < clip.length }
            guard !kicks.isEmpty else {
                return Proposal(chords: [], notes: [], length: 0, remarks: [.noKick], firstBarPulses: [])
            }
            var accents: [Tick: Int] = [:]
            for kick in kicks { accents[kick.start] = max(accents[kick.start] ?? 0, kick.velocity) }
            let offsets = accents.sorted { $0.key < $1.key }
            let end = Tick(bars) * barTicks
            var grouped = Array(repeating: [(tick: Tick, velocity: Int)](), count: bars)
            var count = 0
            var cycle: Tick = 0
            while cycle < end {
                for (offset, velocity) in offsets {
                    guard offset < end - cycle else { break }
                    count += 1
                    guard count <= 4096 else {
                        return Proposal(chords: [], notes: [], length: 0, remarks: [.kickTooDense], firstBarPulses: [])
                    }
                    let tick = cycle + offset
                    grouped[Int(tick / barTicks)].append((tick, velocity))
                }
                if clip.length >= end - cycle { break }
                cycle += clip.length
            }
            kickBars = grouped
        }
        var chords: [ChordSuggest.Chord] = []
        var notes: [Sketch] = []
        var sounding: [Int] = []
        var firstBarPulses: [Sketch] = []
        var firstBarKicks: [Sketch] = []
        for bar in 0..<bars {
            let ranked = ChordSuggest.ranked(after: chords.last, sounding: sounding, in: request.context).filter { !$0.borrowed }
            guard let chord = pick(bar: bar, of: bars, from: ranked, own: own, after: chords.last, seed: request.seed) else { break }
            let start = Tick(bar) * barTicks
            let voiced = ChordSuggest.voicing(of: chord, after: sounding)
            let velocities = request.interferencePulse ? InterferencePulse.velocities(seed: request.seed, bar: bar) : [chordVelocity]
            let slot = barTicks / Tick(velocities.count)
            let length = request.interferencePulse ? max(1, slot * 3 / 4) : barTicks
            for (index, velocity) in velocities.enumerated() {
                let onset = start + Tick(index) * slot
                let strike = voiced.map { Sketch(pitch: $0, velocity: velocity, start: onset, length: length) }
                notes.append(contentsOf: strike)
                if request.interferencePulse, bar == 0, let note = strike.first { firstBarPulses.append(note) }
            }
            if let kickBars, let root = chord.pitchClasses.first {
                let hits = kickBars[bar]
                let low = bassFloor + ChordSuggest.pitchClass(root)
                for (index, hit) in hits.enumerated() {
                    let next = index + 1 < hits.count ? hits[index + 1].tick : start + barTicks
                    let duration = min(next - hit.tick, MusicalTime.ticksPerQuarter)
                    let bass = Sketch(pitch: low, velocity: hit.velocity, start: hit.tick, length: duration)
                    notes.append(bass)
                    if bar == 0 { firstBarKicks.append(bass) }
                }
            } else if request.bass {
                notes.append(contentsOf: bassLine(under: chord, from: start, barTicks: barTicks, meter: request.meter, seed: request.seed))
            }
            chords.append(chord)
            sounding = voiced
        }
        return Proposal(chords: chords, notes: notes, length: Tick(chords.count) * barTicks, remarks: [],
                        firstBarPulses: firstBarPulses, firstBarKicks: firstBarKicks)
    }

    /// The chord of one bar: the tonic's first, a turn back on the last bar of four or more, else
    /// one of the three best ranked, as the seed picks.
    private static func pick(bar: Int, of bars: Int, from ranked: [ChordSuggest.Chord], own: [ChordSuggest.Chord],
                             after previous: ChordSuggest.Chord?, seed: UInt64) -> ChordSuggest.Chord? {
        if bar == 0, let tonic = own.first(where: { $0.rootDegree == 0 }) { return tonic }
        guard !ranked.isEmpty else { return nil }
        if bar == bars - 1, bars >= 4,
           let turn = ranked.first(where: { $0.function == .dominant && $0.pitchClasses != previous?.pitchClasses }) {
            return turn
        }
        let width = UInt64(Swift.min(3, ranked.count))
        let roll = ArpPattern.mix(seed &+ UInt64(bar) &* 0x9E37_79B9_7F4A_7C15) % width
        return ranked[Int(roll)]
    }

    /// The bass under one chord: its root from `bassFloor`, in the figure the seed picks for the
    /// whole idea.
    private static func bassLine(under chord: ChordSuggest.Chord, from start: Tick, barTicks: Tick, meter: TimeSignature,
                                 seed: UInt64) -> [Sketch] {
        guard let root = chord.pitchClasses.first else { return [] }
        let low = bassFloor + ChordSuggest.pitchClass(root)
        let hasFifth = chord.pitchClasses.contains(ChordSuggest.pitchClass(root + 7))
        switch ArpPattern.mix(seed ^ 0xB455_11E5) % 3 {
        case 0:
            return [Sketch(pitch: low, velocity: bassVelocity, start: start, length: barTicks)]
        case 1:
            let beats = Swift.max(meter.numerator, 1)
            let beat = barTicks / Tick(beats)
            guard beat > 0 else { return [Sketch(pitch: low, velocity: bassVelocity, start: start, length: barTicks)] }
            return (0..<beats).map { (index: Int) -> Sketch in
                Sketch(pitch: low, velocity: bassVelocity, start: start + Tick(index) * beat, length: beat)
            }
        default:
            let half = barTicks / 2
            guard half > 0 else { return [Sketch(pitch: low, velocity: bassVelocity, start: start, length: barTicks)] }
            return [Sketch(pitch: low, velocity: bassVelocity, start: start, length: half),
                    Sketch(pitch: hasFifth ? low + 7 : low, velocity: bassVelocity, start: start + half, length: barTicks - half)]
        }
    }

    /// The first bar line at or after the end of everything `track`'s arrangement holds: where an
    /// accepted idea is placed.
    public static func firstFreeBar(on track: Track, barTicks: Tick) -> Tick {
        let end = track.placements.compactMap { (placement: Placement) -> Tick? in
            guard let clip = track.clips.first(where: { $0.id == placement.clip }) else { return nil }
            return placement.start + clip.length
        }.max() ?? 0
        guard barTicks > 0, end > 0 else { return 0 }
        return (end + barTicks - 1) / barTicks * barTicks
    }
}
