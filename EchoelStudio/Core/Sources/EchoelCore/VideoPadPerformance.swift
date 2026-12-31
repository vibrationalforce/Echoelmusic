import Foundation

/// A snapshot of one sampler's arranged performance. Compile it once, away from audio.
/// Preview and the editable film use the same cuts. Nothing in a saved song depends on
/// this planner: the result consists solely of ordinary, silent video regions.
public struct VideoPadPerformance: Sendable {
    public enum Failure: LocalizedError, Equatable {
        case missingSource, muted, noNotes, tooManyCuts, tooManyEvents, noTrack, invalidRange

        public var errorDescription: String? {
            switch self {
            case .missingSource: "Select a sampler with video pads and its original movie."
            case .muted: "Unmute the sampler and check which tracks are soloed."
            case .noNotes: "Record pad notes into Arrange or choose a range containing them."
            case .tooManyCuts: "This film needs over 960 edits. Choose a shorter section."
            case .tooManyEvents: "This performance is too dense to edit. Split the sampler arrangement first."
            case .noTrack: "Make room for another video track before creating a film."
            case .invalidRange: "Choose a range inside the song."
            }
        }
    }

    struct Cut: Sendable {
        let start: Tick
        let seconds: Double
        let offset: Int
        let length: Int
    }

    public let media: MediaID
    private let rate: Double
    let cuts: [Cut]
    public var cutCount: Int { cuts.count }

    /// The latest pad takes the picture. At one instant the last attack in PlaybackPlan's
    /// order (highest pitch) wins. Its gate ending reveals the existing film underneath.
    /// A one-shot runs to the next attack or slice boundary, whichever comes first.
    /// With resumeHeldPads, return to a still-running gate or one-shot at its current
    /// position when the latest picture ends. Envelope releases stay audio only.
    public init(track id: TrackID, in project: Project, range: Range<Tick>? = nil,
                resumeHeldPads: Bool = false) throws {
        try Task.checkCancellation()
        guard let track = project.track(id), let video = VideoPadPlan.source(for: track, in: project),
              let sample = track.instrument.sample, let audio = project.mediaFile(sample),
              let pads = track.instrument.slices else { throw Failure.missingSource }
        guard !track.mixer.isMuted, track.mixer.isSoloed || !project.tracks.contains(where: { $0.mixer.isSoloed })
        else { throw Failure.muted }
        let window = range ?? (0..<MusicalTime.maximumTick)
        guard !window.isEmpty, window.lowerBound >= 0, window.upperBound <= MusicalTime.maximumTick
        else { throw Failure.invalidRange }
        let map = project.tempoMap
        let mode = project.automation(for: ParameterAddress(.track(id), SynthParameter.samplerMode.key))
        let defaultMode = track.instrument.value(.samplerMode)
        var edits: [Cut] = []
        // At most the sampler's 16 voices can return. Hidden notes continue to
        // integrate their own bends and the master wheel. Never replay a note-on.
        var active: [Strike] = []
        var visibleFrom = window.lowerBound
        var wheel = 0.0

        func finishPicture(until end: Tick) throws {
            defer { visibleFrom = max(visibleFrom, end) }
            let throughTime = map.seconds(at: end)
            while let voice = active.last, visibleFrom < end {
                let expired = voice.exhaustion <= throughTime
                var boundary = end
                if expired, active.count > 1 {
                    // A region can start only on a tick. Round the return down so an
                    // underlying film never flashes through a sub-tick hole.
                    let returnPoint = map.position(atSeconds: voice.exhaustion)
                    boundary = min(end, MusicalTime.integer((returnPoint + 1e-7).rounded(.down)))
                }
                if visibleFrom < boundary {
                    try voice.append(to: &edits, until: boundary, fromTick: visibleFrom, map: map, video: video)
                }
                if !expired { return }
                active.removeLast()
                visibleFrom = max(visibleFrom, boundary)
            }
        }

        for event in try Self.events(track, in: project) {
            try Task.checkCancellation()
            let at = event.tick + (event.nudge >= 0.5 ? 1 : 0)
            if at >= window.upperBound { break }
            let position = Double(event.tick) + event.nudge
            let now = map.seconds(atPosition: position)
            switch event.kind {
            case .noteOn:
                let i = Int(event.pitch) - SampleSlice.firstNote
                guard pads.indices.contains(i) else { continue }
                let end = i + 1 < pads.count ? pads[i + 1].start : audio.frameCount
                guard end - pads[i].start > 1 else { continue }
                try finishPicture(until: at)
                if resumeHeldPads {
                    active.removeAll { $0.exhaustion <= now }
                    if active.count == SampleSlice.maximumCount { active.removeFirst() }
                } else {
                    active.removeAll(keepingCapacity: true)
                }
                active.append(Strike(pitch: event.pitch, start: at, pad: pads[i], end: end,
                                     rate: audio.sampleRate, now: now, wheel: wheel))
            case .noteOff:
                guard let index = active.lastIndex(where: { $0.pitch == event.pitch && $0.held }) else { continue }
                if (mode?.heldValue(atPosition: position) ?? defaultMode) >= 0.5 {
                    // A released one-shot keeps its current speed. MIDI no longer owns it.
                    active[index].held = false
                } else {
                    if index == active.count - 1 || (active.last?.exhaustion ?? 0) <= map.seconds(at: at) {
                        try finishPicture(until: at)
                    }
                    // A naturally exhausted note was already removed by finishPicture.
                    if active.indices.contains(index) { active.remove(at: index) }
                }
            case .pitchBend(let value):
                wheel = (Double(value) - 8192) * 2 / 8192
                for index in active.indices { active[index].bend(at: now, wheel: wheel) }
            case .notePitchBend(let value, let range):
                guard let index = active.lastIndex(where: { $0.pitch == event.pitch && $0.held }) else { continue }
                let member = (Double(value) - 2_147_483_648) * Double(range == 0 ? 48 : range) / 2_147_483_648
                active[index].bend(at: now, wheel: wheel, member: member)
            default: break
            }
        }
        try finishPicture(until: window.upperBound)
        guard !edits.isEmpty else { throw Failure.noNotes }
        media = video.id
        rate = video.sampleRate
        cuts = edits
    }

    /// Compile only this instrument, using the same comp, arpeggio, bend ordering, overlaps
    /// and swing as the engine. A repeated placement can greatly expand a small MIDI file.
    private static func events(_ track: Track, in project: Project) throws -> [PlaybackPlan.NoteEvent] {
        let limit = 65_536
        var budget = limit
        var costs: [ClipID: Int] = [:]
        for clip in track.clips {
            try Task.checkCancellation()
            try Command.validateLength(clip.length)
            for note in clip.notes { try Command.validate(note, in: clip) }
            for control in clip.controls { try Command.validate(control, in: clip) }
            costs[clip.id] = clip.notes.reduce(clip.controls.count + 1) { $0 + 2 + ($1.pitchBends?.count ?? 0) }
        }
        for placement in track.placements {
            try Command.validateStart(placement.start)
            budget -= costs[placement.clip] ?? 1
            if budget < 0 { throw Failure.tooManyEvents }
        }
        try Task.checkCancellation()
        var notes = PlaybackPlan.noteIntervals(of: track)
        if let arp = track.playingArpeggio {
            var steps: Tick = 0
            for note in notes {
                steps += ((arp.latch ? note.limit : note.end) - note.start) / arp.stepTicks + 1
                if steps > Tick(limit) { throw Failure.tooManyEvents }
            }
            notes = PlaybackPlan.arpeggiate(notes, arp, meter: project.meterMap)
        }
        try Task.checkCancellation()
        let events = PlaybackPlan.events(from: notes, controls: PlaybackPlan.controls(of: track))
        return Swing(project.context.swing).apply(to: events)
    }

    /// Binary search for a cached preview. Gaps leave the regular song monitor visible.
    public func fileSeconds(atSongSeconds now: Double) -> Double? {
        guard now.isFinite else { return nil }
        var lo = 0, hi = cuts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if cuts[mid].seconds <= now { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0 else { return nil }
        let cut = cuts[lo - 1]
        let elapsed = now - cut.seconds
        guard elapsed < Double(cut.length) / rate else { return nil }
        return Double(cut.offset) / rate + elapsed
    }

    /// Apply as a single ProjectStore transaction. Keep the sampler and every existing
    /// film track intact. A section retains song position and the original source offset.
    public static func commands(for id: TrackID, in project: Project, range: Range<Tick>? = nil,
                                resumeHeldPads: Bool = false) throws -> [Command] {
        guard project.canAddTrack(.video) else { throw Failure.noTrack }
        let plan = try Self(track: id, in: project, range: range, resumeHeldPads: resumeHeldPads)
        let film = TrackID()
        let name = Names.unique("Pad Film", taken: project.tracks.map(\.name))
        let top = project.tracks.firstIndex { $0.kind == .video }
        var commands: [Command] = [.addTrack(id: film, name: name, kind: .video, index: top)]
        for cut in plan.cuts {
            try Task.checkCancellation()
            let region = RegionID()
            commands.append(.placeVideo(track: film, id: region, media: plan.media, start: cut.start))
            commands.append(.trimRegion(track: film, region, offset: cut.offset, length: cut.length))
        }
        return commands
    }

    /// Integrate the member bend and master wheel at their event times. Store source
    /// distance, so a change in pitch never jumps to a new point in the movie.
    private struct Strike {
        struct Point {
            let time: Double
            let distance: Double
            let speed: Double

            func travel(to t: Double) -> Double { distance + max(0, t - time) * speed }
        }

        let pitch: UInt8
        let start: Tick
        let from: Double
        let to: Double
        let pad: SampleSlice
        var held = true
        var member = 0.0
        var points: [Point]

        init(pitch: UInt8, start: Tick, pad: SampleSlice, end: Int, rate: Double, now: Double, wheel: Double) {
            self.pitch = pitch
            self.start = start
            self.pad = pad
            from = Double(pad.start) / rate
            to = Double(end) / rate
            points = [Point(time: now, distance: 0, speed: exp2((pad.tune + wheel) / 12))]
        }

        var exhaustion: Double {
            guard let last = points.last else { return 0 }
            return last.time + (to - from - last.distance) / last.speed
        }

        mutating func bend(at now: Double, wheel: Double, member: Double? = nil) {
            guard held, let last = points.last else { return }
            if let member { self.member = member }
            let speed = exp2((pad.tune + wheel + self.member) / 12)
            guard last.speed != speed else { return }
            let distance = last.travel(to: now)
            guard distance < to - from else { return }
            if now <= last.time { points.removeLast() }
            points.append(Point(time: max(now, last.time), distance: distance, speed: speed))
        }

        /// A forward pad at its native rate takes one edit. Reverse and variable rate use
        /// short forward grains centred on their source positions, at Studio's 30 fps.
        /// Round absolute boundaries to ticks, never add up rounded frame lengths.
        func append(to edits: inout [Cut], until end: Tick, fromTick: Tick,
                    map: TempoMap, video: MediaFile) throws {
            let first = max(start, fromTick)
            guard first < end, !points.isEmpty else { return }
            let begin = map.seconds(at: first)
            let stop = min(map.seconds(at: end), exhaustion)
            guard stop > begin, stop.isFinite else { return }
            let rate = video.sampleRate
            let lower = Int((from * rate).rounded())
            let upper = min(video.frameCount, Int((to * rate).rounded()))
            guard upper > lower else { return }
            let grain = min(1.0 / 30, Double(upper - lower) / rate)
            var tick = first, cursor = 0
            // A previously hidden note may already contain thousands of bend points.
            var high = points.count
            while cursor + 1 < high {
                let middle = (cursor + high) / 2
                if points[middle].time <= begin { cursor = middle } else { high = middle }
            }
            while tick < end {
                let t = map.seconds(at: tick)
                guard t < stop else { break }
                guard edits.count < 960 else { throw Failure.tooManyCuts }
                try Task.checkCancellation()
                while cursor + 1 < points.count, points[cursor + 1].time <= t { cursor += 1 }
                // A short pitch gesture should not fragment the whole take into
                // 30 edits per second. Keep forward, unbent stretches as one region.
                let nextGrain = begin + (((t - begin) / grain).rounded() + 1) * grain
                var time = min(stop, nextGrain)
                if !pad.reverse, points[cursor].speed == 1 {
                    let change = cursor + 1 < points.count ? points[cursor + 1].time : stop
                    time = min(stop, max(time, change))
                }
                let next = time >= stop ? end : min(end, max(tick + 1, MusicalTime.integer(map.position(atSeconds: time).rounded())))
                let finish = min(stop, map.seconds(at: next))
                // Cover fractional media samples at a cut. The next region takes priority
                // immediately, so no sub-sample sliver of an underlying take can reappear.
                let length = min(upper - lower, Int(((finish - t) * rate - 1e-7).rounded(.up)))
                if length > 0 {
                    let middle = (t + finish) * 0.5
                    while cursor + 1 < points.count, points[cursor + 1].time <= middle { cursor += 1 }
                    let travelled = points[cursor].travel(to: middle)
                    let centre = pad.reverse ? to - travelled : from + travelled
                    let raw = Int(((centre - (finish - t) * 0.5) * rate).rounded())
                    let offset = min(max(lower, raw), upper - length)
                    edits.append(Cut(start: tick, seconds: t, offset: offset, length: length))
                }
                tick = next
            }
        }
    }
}
