extension Genesis {
    /// An independent editable drum sketch. It never changes a melodic score or its saved DNA.
    public struct StarterBeat: Equatable, Sendable {
        public let meter: TimeSignature
        public let length: Tick
        public let events: [Event]
    }

    /// Make a small rhythmic starting point, not a genre template. Two steps per denominator
    /// beat: a kick anchors every bar, a snare marks alternate beats, and seeded hats and fills
    /// leave room to edit. The same seed, density and meter produce the same prefix if more bars
    /// are requested. Invalid meters and bar counts are refused rather than silently changed.
    public static func starterBeat(seed: UInt64, bars: Int, density: Density, meter: TimeSignature) -> StarterBeat? {
        guard meter.isValid, (1...maximumBars).contains(bars) else { return nil }
        let beats = meter.numerator
        let steps = 2 * beats
        let stepTicks = MusicalTime.ticksPerBeat(meter) / 2
        let barTicks = MusicalTime.ticksPerBar(meter)
        let hatHits: Int
        switch density {
        case .sparse: hatHits = max(1, beats / 2)
        case .balanced: hatHits = beats
        case .driving: hatHits = beats + max(1, beats / 2)
        }
        // Separate from the melodic seed streams. Every bar consumes the same two choices.
        var random = SplitMix64(seed: seed ^ 0x4245_4154_424C_4F43)
        var events: [Event] = []
        for bar in 0..<bars {
            let at = Tick(bar) * barTicks
            let turn = Int(random.next() % 2)
            let fill = 2 * Int(random.next() % UInt64(beats)) + 1
            guard let hats = StepEditing.euclidean(hits: hatHits, steps: steps, rotation: turn) else { return nil }
            for step in 0..<steps {
                let start = at + Tick(step) * stepTicks
                if step == 0 || (beats >= 4 && step == (beats / 2) * 2) || (density == .driving && step == fill) {
                    events.append(Event(pitch: DrumLane.kick.pitch, velocity: step == 0 ? 110 : 96, start: start, length: stepTicks))
                }
                if step % 4 == 2 {
                    events.append(Event(pitch: DrumLane.snare.pitch, velocity: 96, start: start, length: stepTicks))
                }
                if hats[step] {
                    events.append(Event(pitch: DrumLane.closedHat.pitch, velocity: step % 2 == 0 ? 74 : 62, start: start, length: stepTicks))
                }
            }
        }
        return StarterBeat(meter: meter, length: Tick(bars) * barTicks, events: events)
    }

    /// Open a new ordinary MIDI clip on an existing built-in drum track; the step sequencer and
    /// piano roll see the same notes. Nothing is written here. Apply these commands together for
    /// one undo. The first free bar line on this track must hold the whole beat in the same meter.
    public static func commands(placing beat: StarterBeat, on trackID: TrackID, in project: Project) -> [Command] {
        guard let track = project.track(trackID), track.kind == .instrument, track.instrument.device == .drums else { return [] }
        let end = track.placements.compactMap { Arranging.end(of: $0, in: track) }.max() ?? 0
        let meter = project.meterMap
        let start = meter.nextBarLine(atOrAfter: end)
        guard (0...MusicalTime.maximumTick).contains(start), meter.signature(at: start) == beat.meter,
              beat.length <= MusicalTime.maximumTick - start,
              !meter.segments.contains(where: { $0.startTick > start && $0.startTick < start + beat.length }) else { return [] }
        let clip = ClipID()
        let notes = beat.events.map { Note(pitch: $0.pitch, velocity: $0.velocity, start: $0.start, length: $0.length) }
        return [
            .createClip(track: trackID, id: clip, name: Names.unique("Genesis Beat", taken: track.clips.map(\.name)), length: beat.length),
            .addNotes(clip, notes),
            .placeClip(track: trackID, id: PlacementID(), clip: clip, start: start),
        ]
    }
}
