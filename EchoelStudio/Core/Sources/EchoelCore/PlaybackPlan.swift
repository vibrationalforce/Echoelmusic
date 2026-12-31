import Foundation

/// What the engine plays: the arrangement flattened into sorted note events per track.
///
/// Compiled on the main thread whenever the project changes, then handed to the render
/// thread whole. The render thread only reads it — it never sees a `Project`, never sorts,
/// never allocates. Mixer state (mute, solo, volume) is NOT baked in, so toggling a mute
/// while playing changes the mix without recompiling the notes.
public struct PlaybackPlan: Equatable, Sendable {
    public var tempoMap: TempoMap
    public var tracks: [TrackEvents]
    /// The end of the last note on any track, or 0 for an empty song.
    public var songEnd: Tick

    public struct TrackEvents: Equatable, Sendable {
        public var track: TrackID
        /// Sorted by tick; at equal ticks every note-off comes first, then bends and controllers,
        /// then note-ons — a note that ends where the next one of the same pitch starts
        /// re-triggers cleanly, and a pedal or bend at a note's tick is in place when it sounds.
        public var events: [NoteEvent] {
            didSet { heldNotes = HeldNotes(events) }
        }
        public private(set) var heldNotes: HeldNotes

        init(track: TrackID, events: [NoteEvent], clips: [ClipEvents]) {
            self.track = track
            self.events = events
            self.clips = clips
            heldNotes = HeldNotes(events)
        }
        /// Every clip of the track on its own, in clip time, for launching from the session.
        public var clips: [ClipEvents] = []
    }

    /// One clip as a loop: events in clip time, sorted like a track's, all before `length`.
    public struct ClipEvents: Equatable, Sendable {
        public var clip: ClipID
        public var length: Tick
        public var events: [NoteEvent] {
            didSet { heldNotes = HeldNotes(events) }
        }
        public private(set) var heldNotes: HeldNotes

        init(clip: ClipID, length: Tick, events: [NoteEvent]) {
            self.clip = clip
            self.length = length
            self.events = events
            heldNotes = HeldNotes(events)
        }
    }

    /// Indexed when the song or clip is compiled. Each pitch has nonoverlapping note intervals
    /// in playback order, so a wrap needs at most one binary search per used MIDI pitch. The wheel,
    /// the pedal and each controller the events move are indexed the same way.
    public struct HeldNotes: Equatable, Sendable {
        private struct Span: Equatable, Sendable { let on: Int, off: Int }
        private struct Pitch: Equatable, Sendable {
            var spans: [Span] = []
            var bends: [Int] = []
        }
        private let pitches: [Pitch]
        /// One list per wheel, pedal or controller moved: its events in playback order.
        private let controls: [[Int]]

        fileprivate init(_ events: [NoteEvent]) {
            guard !events.isEmpty else { (pitches, controls) = ([], []); return }
            var open = Array(repeating: -1, count: 128)
            var indexed = Array(repeating: Pitch(), count: 128)
            var moved: [Int: [Int]] = [:]
            for (index, event) in events.enumerated() {
                let key = Int(event.pitch)
                guard key < 128 else { continue }
                switch event.kind {
                case .pitchBend: moved[-1, default: []].append(index)
                case .control(let number, _): moved[Int(number), default: []].append(index)
                case .noteOn: open[key] = index
                case .notePitchBend where open[key] >= 0: indexed[key].bends.append(index)
                case .noteOff where open[key] >= 0:
                    indexed[key].spans.append(Span(on: open[key], off: index))
                    open[key] = -1
                default: break
                }
            }
            pitches = indexed.filter { !$0.spans.isEmpty }
            controls = moved.sorted { $0.key < $1.key }.map(\.value)
        }

        /// Only notes already attacked before the next event, whose release is strictly after
        /// the wrap sample. Events on the boundary are left to the regular event scheduler.
        public func visit(before cursor: Int, releasingAfter: (Int) -> Bool, attack: (Int) -> Void, bend: (Int) -> Void = { _ in }) {
            guard cursor > 0 else { return }
            for pitch in pitches {
                let spans = pitch.spans
                var low = 0, high = spans.count
                while low < high {
                    let mid = low + (high - low) / 2
                    if spans[mid].on < cursor { low = mid + 1 } else { high = mid }
                }
                guard low > 0 else { continue }
                let span = spans[low - 1]
                guard span.off >= cursor && releasingAfter(span.off) else { continue }
                attack(span.on)
                // Restore just the last bend of this strike. All indices were built outside render.
                if let last = Self.last(of: pitch.bends, before: cursor), last > span.on { bend(last) }
            }
        }

        /// The last event before the next one of the wheel, the pedal and every controller: where
        /// each stands once the song has played up to here. One not moved yet is left out.
        public func visitControls(before cursor: Int, _ body: (Int) -> Void) {
            guard cursor > 0 else { return }
            for events in controls {
                if let last = Self.last(of: events, before: cursor) { body(last) }
            }
        }

        private static func last(of sorted: [Int], before cursor: Int) -> Int? {
            var low = 0, high = sorted.count
            while low < high {
                let mid = low + (high - low) / 2
                if sorted[mid] < cursor { low = mid + 1 } else { high = mid }
            }
            return low > 0 ? sorted[low - 1] : nil
        }
    }

    public struct NoteEvent: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case noteOn(velocity: UInt8)
            case noteOff
            /// A controller 0…119; `pitch` is unused.
            case control(number: UInt8, value: UInt8)
            /// 14-bit, centre 8192; `pitch` is unused.
            case pitchBend(UInt16)
            /// For this sounding pitch only. Full MIDI 2.0 precision, midway at 0x80000000.
            /// A note's own bend; `range` is the semitones of full scale, 0 the instrument's own.
            case notePitchBend(UInt32, range: UInt8 = 0)
        }

        public var tick: Tick
        public var pitch: UInt8
        public var kind: Kind
        /// How far past `tick` the event sounds, in ticks, 0 ≤ nudge < 1: the part of the song's
        /// swing finer than one tick, so a swung note lands on its own sample rather than on the
        /// nearest tick (`TimeConversion.sample(at:nudge:)`). Zero without swing.
        public var nudge: Double = 0
        /// Only on the off paired with an overlapping note-on at the same tick and pitch.
        /// Keep both messages for MIDI, recording, note chasing and every other instrument.
        public internal(set) var continuesIntoOverlap = false
    }

    /// Everything `init(compiling:)` reads, and nothing else: the tempo map and each instrument
    /// track's clips and placements, in track order. A fader, a pan, a mute, a send, a rename or
    /// a synth parameter leaves it equal, and an equal source compiles to an equal plan — so the
    /// engine keeps the plan it has instead of compiling the whole song again for every step of
    /// a fader drag (ultra-audit E6). Comparing two is cheap while nothing changed: the arrays
    /// share their storage with the song, and equal storage compares in one step.
    public struct Source: Equatable, Sendable {
        let tempoMap: TempoMap
        let tracks: [TrackSource]
        /// The song's swing moves every event, so a new amount compiles again.
        let swing: Double
        /// The bars the arpeggiator's steps count in; nil while no track arpeggiates, so a change of
        /// signature compiles again only where it moves a step.
        let meter: MeterMap?

        struct TrackSource: Equatable, Sendable {
            let id: TrackID
            let clips: [Clip]
            let placements: [Placement]
            let arpeggio: Arpeggio?
            /// The comp chooses which takes' notes play (Recovery 4).
            let takes: [TakeGroup]
        }

        public init(_ project: Project) {
            tempoMap = project.tempoMap
            swing = project.context.swing
            tracks = project.tracks.compactMap { track in
                track.kind == .instrument
                    ? TrackSource(id: track.id, clips: track.clips, placements: track.placements, arpeggio: track.playingArpeggio,
                                takes: track.takeGroups)
                    : nil
            }
            meter = project.tracks.contains { $0.playingArpeggio != nil } ? project.meterMap : nil
        }
    }

    /// The nonzero origin is only for an isolated, rebased arrangement audition.
    /// A session clip always swings from its own zero; normal song compilation keeps zero.
    public init(compiling project: Project, arrangementSwingOrigin: Tick = 0) {
        tempoMap = project.tempoMap
        let swing = Swing(project.context.swing)
        let pair = Swing.pairTicks
        let phase = ((arrangementSwingOrigin % pair) + pair) % pair
        var end: Tick = 0
        tracks = project.tracks.compactMap { track in
            guard track.kind == .instrument else { return nil }
            let arp = track.playingArpeggio
            var intervals = Self.noteIntervals(of: track)
            // The arpeggiator plays the held notes one after another (EDIT-2); the export compiles
            // this same plan, so it plays the same steps.
            if let arp { intervals = Self.arpeggiate(intervals, arp, meter: project.meterMap) }
            end = intervals.reduce(end) { Swift.max($0, swing.lastTick(of: $1.end, originPhase: phase)) }
            return TrackEvents(track: track.id,
                               events: swing.apply(to: Self.events(from: intervals, controls: Self.controls(of: track)),
                                                    originPhase: phase),
                               clips: track.clips.map { clip in
                                   Self.loop(clip, swing: swing, arpeggio: arp, meter: arp == nil ? nil : project.clipMeter(clip.id))
                               })
        }
        songEnd = end
    }

    /// Index of the first event at or after `tick`, by binary search. Allocation-free, so the
    /// render thread may call it when the playhead jumps.
    public static func firstIndex(in events: [NoteEvent], atOrAfter tick: Tick) -> Int {
        var low = 0
        var high = events.count
        while low < high {
            let mid = (low + high) / 2
            if events[mid].tick < tick { low = mid + 1 } else { high = mid }
        }
        return low
    }

    // MARK: - Compilation

    struct Interval {
        var start: Tick
        var end: Tick
        var pitch: Int
        var velocity: Int
        /// Where the placement playing this note ends: a latched arpeggio holds its keys no further.
        var limit: Tick = .max
        var bends: [Note.PitchBend]?
        var continuesIntoOverlap = false
    }

    /// Every note of every placement in song time. A note is cut at its clip's end, as in
    /// any DAW: a placement plays one clip length and no further.
    ///
    /// A placement that is a take of a folder plays only where the comp chooses it (Recovery 4): a
    /// note that starts inside a stretch of its take sounds, ended at the stretch's end; the rest
    /// of the take is silent.
    static func noteIntervals(of track: Track) -> [Interval] {
        resolvingOverlaps(placedNotes(of: track).map(\.interval))
    }

    /// The same notes before overlaps of one pitch are resolved, each with the note it comes from: what
    /// the score writes, where two fingers on one pitch are two notes.
    static func placedNotes(of track: Track) -> [(interval: Interval, note: NoteID)] {
        let windows = takeWindows(of: track)
        var intervals: [(interval: Interval, note: NoteID)] = []
        for placement in track.placements {
            guard let clip = track.clips.first(where: { $0.id == placement.clip }) else { continue }
            let chosen = windows[placement.id.rawValue]
            for note in clip.notes where note.start < clip.length {
                let end = Swift.min(note.start + note.length, clip.length)
                var interval = Interval(start: placement.start + note.start, end: placement.start + end,
                                        pitch: note.pitch, velocity: note.velocity,
                                        limit: placement.start + clip.length, bends: note.pitchBends)
                if let chosen {
                    guard let window = chosen.first(where: { $0.contains(interval.start) }) else { continue }
                    interval.end = Swift.min(interval.end, window.upperBound)
                    interval.limit = Swift.min(interval.limit, window.upperBound)
                }
                intervals.append((interval, note.id))
            }
        }
        return intervals
    }

    /// For each placement that is a take of a folder that plays, the stretches its comp chooses it
    /// for; a placement outside every folder is absent and plays whole.
    static func takeWindows(of track: Track) -> [UUID: [Range<Tick>]] {
        guard track.kind == .instrument else { return [:] }
        var windows: [UUID: [Range<Tick>]] = [:]
        for group in track.playingTakeGroups {
            for take in group.takes { windows[take] = [] }
            for segment in group.comp where segment.start < segment.end {
                windows[segment.take, default: []].append(segment.start..<segment.end)
            }
        }
        return windows
    }

    struct Control {
        var tick: Tick
        var kind: NoteEvent.Kind
    }

    /// Every audible bend and controller in song time, plus a return to rest — wheel centred,
    /// pedal up — where the placement or chosen stretch that moved them ends. Returns come first in the
    /// list, so where a placement ends on the tick the next one starts, the next one's own value
    /// at that tick wins.
    static func controls(of track: Track) -> [Control] {
        var returns: [Control] = []
        var changes: [Control] = []
        let windows = takeWindows(of: track)
        for placement in track.placements {
            guard let clip = track.clips.first(where: { $0.id == placement.clip }), !clip.controls.isEmpty else { continue }
            let chosen = windows[placement.id.rawValue]
            var returned: [Tick: Set<ControlChange.Kind>] = [:]
            for control in clip.controls where control.start < clip.length {
                let tick = placement.start + control.start
                if let chosen {
                    guard let window = chosen.first(where: { $0.contains(tick) }) else { continue }
                    // A hidden take must not reset a different take's wheel or pedal.
                    let end = Swift.min(window.upperBound, placement.start + clip.length)
                    if let rest = control.rest, returned[end, default: []].insert(control.kind).inserted {
                        returns.append(Control(tick: end, kind: event(control.kind, rest)))
                    }
                }
                changes.append(Control(tick: tick, kind: event(control.kind, control.value)))
            }
            if chosen != nil { continue }
            for rest in rests(of: clip) {
                returns.append(Control(tick: placement.start + clip.length, kind: rest))
            }
        }
        return returns + changes
    }

    /// The returns to rest a clip needs, once per kind it moves, in a fixed order.
    static func rests(of clip: Clip) -> [NoteEvent.Kind] {
        var kinds: [ControlChange.Kind] = []
        for control in clip.controls where control.start < clip.length && !kinds.contains(control.kind) {
            kinds.append(control.kind)
        }
        return kinds.compactMap { kind in
            ControlChange(kind: kind, start: 0, value: 0).rest.map { event(kind, $0) }
        }
    }

    static func event(_ kind: ControlChange.Kind, _ value: Int) -> NoteEvent.Kind {
        switch kind {
        case .pitchBend: .pitchBend(UInt16(clamping: Swift.min(Swift.max(value, 0), ControlChange.bendRange.upperBound)))
        case .controller(let number): .control(number: UInt8(clamping: number), value: UInt8(clamping: Swift.min(Swift.max(value, 0), 127)))
        }
    }

    /// A clip's notes in clip time, each cut at the clip's end so the loop never carries a note
    /// into its next pass. A clip that bends or holds the pedal starts every pass from rest.
    static func loop(_ clip: Clip, swing: Swing = Swing(0), arpeggio: Arpeggio? = nil, meter: MeterMap? = nil) -> ClipEvents {
        var intervals = clip.notes.compactMap { note -> Interval? in
            guard note.start < clip.length else { return nil }
            return Interval(start: note.start, end: Swift.min(note.start + note.length, clip.length),
                            pitch: note.pitch, velocity: note.velocity, limit: clip.length, bends: note.pitchBends)
        }
        intervals = resolvingOverlaps(intervals)
        // A launched clip arpeggiates in its own time; every pass starts its phrase again.
        if let arpeggio, let meter { intervals = arpeggiate(intervals, arpeggio, meter: meter, cap: clip.length) }
        let changes = rests(of: clip).map { Control(tick: 0, kind: $0) }
            + clip.controls.filter { $0.start < clip.length }.map { Control(tick: $0.start, kind: event($0.kind, $0.value)) }
        // Swing moves a note's end on an off-beat past a clip that ends there: the next pass would wait for it.
        let swung = swing.apply(to: events(from: intervals, controls: changes)).map { event in
            guard event.tick >= clip.length else { return event }
            var last = event
            (last.tick, last.nudge) = (clip.length, 0)
            return last
        }
        return ClipEvents(clip: clip.id, length: clip.length, events: swung)
    }

    /// One pitch can sound only once on a monophonic MIDI key. Where two notes of the same
    /// pitch overlap (stacked placements, a duplicated note), the earlier one ends where the
    /// later one starts; of two that start together the longer plays and the shorter, swallowed
    /// by it, is dropped. (Until 2026-10-22 the longer was dropped: a take's one-tick remnant
    /// beside a held note played as a click and the held note vanished.)
    static func resolvingOverlaps(_ intervals: [Interval]) -> [Interval] {
        let byPitch = Dictionary(grouping: intervals, by: \.pitch)
        var result: [Interval] = []
        for pitch in byPitch.keys.sorted() {
            let sorted = (byPitch[pitch] ?? []).sorted {
                $0.start != $1.start ? $0.start < $1.start : $0.end < $1.end
            }
            for (i, var interval) in sorted.enumerated() {
                if i + 1 < sorted.count {
                    let next = sorted[i + 1].start
                    interval.continuesIntoOverlap = interval.end > next
                    interval.end = Swift.min(interval.end, next)
                }
                if interval.end > interval.start {
                    result.append(interval)
                }
            }
        }
        return result
    }

    static func events(from intervals: [Interval], controls: [Control] = []) -> [NoteEvent] {
        var events: [NoteEvent] = []
        events.reserveCapacity(intervals.count * 2 + controls.count)
        for interval in intervals {
            events.append(NoteEvent(tick: interval.start, pitch: UInt8(interval.pitch),
                                    kind: .noteOn(velocity: UInt8(interval.velocity))))
            if let bends = interval.bends {
                for point in bends where point.offset < interval.end - interval.start {
                    events.append(NoteEvent(tick: interval.start + point.offset, pitch: UInt8(interval.pitch),
                                            kind: .notePitchBend(point.value, range: UInt8(clamping: point.range ?? 0))))
                }
            }
            var off = NoteEvent(tick: interval.end, pitch: UInt8(interval.pitch), kind: .noteOff)
            off.continuesIntoOverlap = interval.continuesIntoOverlap
            events.append(off)
        }
        for control in controls {
            events.append(NoteEvent(tick: control.tick, pitch: 0, kind: control.kind))
        }
        // Controllers keep their list order at one tick (a return to rest before a new value).
        return events.enumerated().sorted { a, b in
            if a.element.tick != b.element.tick { return a.element.tick < b.element.tick }
            if a.element.kind.rank != b.element.kind.rank { return a.element.kind.rank < b.element.kind.rank }
            if a.element.kind.rank == 1 { return a.offset < b.offset }
            return a.element.pitch < b.element.pitch
        }.map(\.element)
    }
}

extension PlaybackPlan.NoteEvent {
    /// An event the engine makes itself — a live arpeggio's step — to play through the same path.
    public init(tick: Tick, pitch: UInt8, kind: Kind) {
        self.init(tick: tick, pitch: pitch, kind: kind, nudge: 0)
    }
}

extension PlaybackPlan.NoteEvent.Kind {
    var isOff: Bool {
        if case .noteOff = self { return true }
        return false
    }

    /// The order at one tick: offs, then bends and controllers, then ons.
    var rank: Int {
        switch self {
        case .noteOff: 0
        case .control, .pitchBend: 1
        case .noteOn: 2
        case .notePitchBend: 3
        }
    }
}

/// Converting between musical time and samples, through the project's tempo map.
public struct TimeConversion: Equatable, Sendable {
    public let tempoMap: TempoMap
    /// Samples per second; a rate that is not a positive number reads as 48 kHz, so no conversion
    /// below divides by zero or multiplies into a trap (review 2026-10-28, 2.3).
    public let sampleRate: Double

    public init(tempoMap: TempoMap, sampleRate: Double) {
        self.tempoMap = tempoMap
        self.sampleRate = sampleRate.isFinite && sampleRate > 0 ? sampleRate : 48_000
    }

    /// A constant tempo.
    public init(bpm: Double, sampleRate: Double) {
        self.init(tempoMap: TempoMap(bpm: bpm), sampleRate: sampleRate)
    }

    /// Samples per tick at the tempo sounding at `tick` — inside a ramp, the tempo at that tick,
    /// which is the slope of the clock there, not the length of any whole stretch.
    public func samplesPerTick(at tick: Tick) -> Double {
        sampleRate * 60 / (tempoMap.bpm(at: tick) * Double(MusicalTime.ticksPerQuarter))
    }

    public func seconds(at tick: Tick) -> Double {
        tempoMap.seconds(at: tick)
    }

    /// The sample on which `tick` falls, rounded down, counted from tick 0. A tick past what any
    /// song holds saturates instead of overflowing (`MusicalTime.integer`).
    public func sample(at tick: Tick) -> Int64 {
        MusicalTime.integer((tempoMap.seconds(at: tick) * sampleRate).rounded(.down))
    }

    /// Where `sample` falls in musical time, in fractional ticks.
    public func position(atSample sample: Int64) -> Double {
        tempoMap.position(atSeconds: Double(sample) / sampleRate)
    }

    /// The sample on which an event at `tick` plus `nudge` (0 ≤ nudge < 1) falls, rounded down
    /// like `sample(at:)`, which it is exactly when `nudge` is 0. A tempo changes only on a whole
    /// tick, so the fraction lies in the segment of `tick`; in a constant one it is the plain
    /// product (bit-identical to the map before ramps), in a ramp the segment integrates it.
    /// Arithmetic only: render-safe.
    public func sample(at tick: Tick, nudge: Double) -> Int64 {
        guard nudge > 0, nudge < 1 else { return sample(at: tick) }
        let seconds = tempoMap.isRamp(at: tick)
            ? tempoMap.seconds(atPosition: Double(tick) + nudge)
            : tempoMap.seconds(at: tick) + nudge * 60 / (tempoMap.bpm(at: tick) * Double(MusicalTime.ticksPerQuarter))
        return MusicalTime.integer((seconds * sampleRate).rounded(.down))
    }

    /// The sample nearest a fractional tick.
    public func sample(atPosition position: Double) -> Int64 {
        let seconds = tempoMap.seconds(atPosition: position)
        guard seconds.isFinite else { return 0 }
        return MusicalTime.integer((seconds * sampleRate).rounded())
    }

    /// The tick that is sounding at `sample`, rounded down.
    public func tick(atSample sample: Int64) -> Tick {
        tempoMap.tick(atSeconds: Double(sample) / sampleRate)
    }

    /// The tick a playhead at `sample` stands on, when the transport last rested on `rest`: `rest`
    /// itself while the playhead has not left its sample. That one is rounded down, so read back
    /// alone it falls a tick before the line at most tempos.
    public func tick(atSample sample: Int64, restingAt rest: Tick) -> Tick {
        self.sample(at: rest) == sample ? rest : tick(atSample: sample)
    }
}

/// The song's swing as the plan plays it (`MusicalContext.swing`): every second sixteenth note
/// falls late, by up to a third of a sixteenth — at 1 the pair of sixteenths sounds as a triplet,
/// 2 : 1. The grid is the eighth note from the start of the song (a session clip: from its own
/// start), whatever the time signature. Everything between moves in proportion, so a note's length
/// and the order of events stay as they were: the first sixteenth of a pair stretches by what the
/// second one loses. A note on an eighth does not move.
///
/// Applied when the plan is compiled — the export and the live engine compile the same plan, so
/// they swing alike. The part finer than one tick goes into `NoteEvent.nudge`, so a swung note
/// lands on its own sample.
public struct Swing: Equatable, Sendable {
    /// 0 straight … 1 triplet; a value that is not a number counts as straight.
    public let amount: Double

    /// The eighth note: one pair of sixteenths.
    public static let pairTicks: Tick = MusicalTime.ticksPerQuarter / 2

    public init(_ amount: Double) {
        self.amount = amount.isFinite ? Swift.min(Swift.max(amount, 0), 1) : 0
    }

    /// Where `tick` sounds, in fractional ticks.
    public func position(of tick: Tick) -> Double {
        guard amount > 0 else { return Double(tick) }
        let pair = Self.pairTicks
        let into = ((tick % pair) + pair) % pair
        let start = Double(tick - into)
        let half = Double(pair / 2)
        // The off-beat sixteenth moves from half way to two thirds of the pair.
        let offbeat = half + amount * half / 3
        let within = Double(into)
        let moved = within <= half ? within * offbeat / half
            : offbeat + (within - half) * (Double(pair) - offbeat) / half
        return start + moved
    }

    /// Where a note has to be written to sound on `position` — the inverse of `position(of:)`.
    public func written(at position: Double) -> Double {
        guard amount > 0, position.isFinite else { return position }
        let pair = Double(Self.pairTicks), half = pair / 2
        let start = (position / pair).rounded(.down) * pair
        let offbeat = half + amount * half / 3, within = position - start
        return start + (within <= offbeat ? within * half / offbeat : half + (within - offbeat) * half / (pair - offbeat))
    }

    /// The whole tick and the fraction an event at `tick` sounds on.
    func split(_ tick: Tick, originPhase: Tick = 0) -> (tick: Tick, nudge: Double) {
        // The compiler supplies a phase in 0..<pairTicks; valid song ticks are bounded.
        let position = position(of: tick + originPhase) - Double(originPhase)
        let whole = position.rounded(.down)
        let fraction = position - whole
        // A product that should be whole (320 at full swing) is not left a hair short of it.
        if fraction > 1 - 1e-9 { return (Tick(whole) + 1, 0) }
        return (Tick(whole), fraction < 1e-9 ? 0 : fraction)
    }

    /// The first whole tick at or after where `tick` sounds: a song's end.
    func lastTick(of tick: Tick, originPhase: Tick = 0) -> Tick {
        let (whole, nudge) = split(tick, originPhase: originPhase)
        return nudge > 0 ? whole + 1 : whole
    }

    /// Sorted events, swung. The map never reverses two events, so they stay sorted.
    func apply(to events: [PlaybackPlan.NoteEvent], originPhase: Tick = 0) -> [PlaybackPlan.NoteEvent] {
        guard amount > 0 else { return events }
        return events.map { event in
            var swung = event
            (swung.tick, swung.nudge) = split(event.tick, originPhase: originPhase)
            return swung
        }
    }
}
