import Foundation

/// A song as a Standard MIDI File (format 1), for any other DAW or notation program: a first
/// track with the song name, its tempo map, every time signature and the markers, then one track per instrument
/// track with what the arrangement plays — the same notes the engine plays, overlaps resolved
/// the same way and a track's arpeggiator played out, since no other program has it. Muted tracks
/// are written too, as every DAW does; the receiver decides. The song's swing is NOT applied: the
/// file holds the notes as written, so a file read back into a song with swing is not swung twice
/// (the audio export plays it).
public enum MIDIFile {
    /// Ticks per quarter note in the file: the document's own resolution, so nothing is rounded.
    public static let division = UInt16(MusicalTime.ticksPerQuarter)

    public static func data(for project: Project) -> Data {
        let instrumentTracks = project.tracks.filter { $0.kind == .instrument }
        let meter = project.meterMap
        let meterChanges = meter.segments.contains { $0.signature != meter.signature(at: 0) }
        var out = header(format: 1, tracks: UInt16(clamping: instrumentTracks.count + 1))
        chunk(conductor(project), to: &out)
        for (track, channel) in zip(instrumentTracks.prefix(Int(UInt16.max) - 1), channels(for: instrumentTracks)) {
            let events = Self.events(of: track, channel: channel, meter: meter), end = Self.end(of: track)
            if meterChanges && !meter.isBarLine(end) {
                // Open: in a song of several meters a clip read back ends on a bar line (`MeterMapTests`), so an end
                // between two of them stays unwritten there. The file ends with its last event.
                chunk(events, to: &out)
            } else {
                chunk(closing(events, at: end), to: &out, endingAt: end)
            }
        }
        return out
    }

    /// What the arrangement plays and the file cannot hold, as a line for the musician; nil when the file
    /// holds all of it. Each track has one MIDI channel there, and a channel bends all its notes at once.
    public static func leftOut(of project: Project) -> String? {
        let meter = project.meterMap
        let bent = project.tracks.filter { $0.kind == .instrument }.reduce(0) { count, track in
            var intervals = PlaybackPlan.noteIntervals(of: track)
            if let arpeggio = track.playingArpeggio { intervals = PlaybackPlan.arpeggiate(intervals, arpeggio, meter: meter) }
            return count + intervals.filter { interval in
                (interval.bends ?? []).contains { $0.value != 0x8000_0000 && $0.offset < interval.end - interval.start }
            }.count
        }
        guard bent > 0 else { return nil }
        return bent == 1 ? "The MIDI file holds one note without its own pitch bend, which stays in the song."
            : "The MIDI file holds \(bent) notes without their own pitch bends, which stay in the song."
    }

    /// Where the arrangement of `track` ends: with its last placed clip, and with a take only as far as
    /// the comp chooses it. A clip that only waits in the session plays nowhere.
    private static func end(of track: Track) -> Tick {
        let windows = PlaybackPlan.takeWindows(of: track)
        var last: Tick = 0
        for placement in track.placements {
            guard let end = Arranging.end(of: placement, in: track), end > placement.start else { continue }
            let span = placement.start..<end
            for window in windows[placement.id.rawValue] ?? [span] {
                let played = window.clamped(to: span)
                if !played.isEmpty { last = Swift.max(last, played.upperBound) }
            }
        }
        return last
    }

    /// `events` with the returns to rest on the track's `end` as an import reads them, and none the song does not play.
    /// It knows that end by the silence before it, or by every wheel and pedal that moved returning there. If all of
    /// them rest earlier and no note reaches the end, the silence is enough. Returns there would change nothing and
    /// stay out: a song read back is one clip, which returns where the clips it came from did not. Otherwise
    /// each return is written once, in the order its wheel or pedal first moved.
    private static func closing(_ events: [Event], at end: Tick) -> [Event] {
        var played: [Event] = [], returns: [[UInt8]] = [], moved: [[UInt8]] = [], held: [[UInt8]] = []
        for event in events {
            guard let rest = rest(of: event) else { played.append(event); continue }
            guard event.tick < end else { returns.append(rest); continue }
            played.append(event)
            if !moved.contains(rest) { moved.append(rest) }
            held.removeAll { $0 == rest }
            if event.bytes != rest { held.append(rest) }
        }
        if held.isEmpty, played.allSatisfy({ $0.tick < end }) { return played }
        return played + moved.filter(returns.contains).map { Event(tick: end, bytes: $0) }
    }

    /// The message that takes back what `event` moved: the wheel centred, the sustain pedal up.
    private static func rest(of event: Event) -> [UInt8]? {
        let status = event.bytes[0]
        switch status & 0xF0 {
        case 0xE0:
            return ControlChange(kind: .pitchBend, start: 0, value: 0).rest.map { [status, UInt8($0 & 0x7F), UInt8($0 >> 7 & 0x7F)] }
        case 0xB0:
            let number = event.bytes[1]
            return ControlChange(kind: .controller(number: Int(number)), start: 0, value: 0).rest.map { [status, number, UInt8($0 & 0x7F)] }
        default:
            return nil
        }
    }

    /// Preserve an imported channel. Native melodic tracks take the remaining channels in
    /// song order, leaving channel 10 for drums, even when sharing just one of those tracks.
    static func channels(for tracks: [Track]) -> [UInt8] {
        let reserved = Set(tracks.compactMap(\.midiFileChannel))
        let melodic = (UInt8(0)...15).filter { $0 != 9 }
        let free = melodic.filter { !reserved.contains($0) }
        let automatic = free.isEmpty ? melodic : free
        var next = 0
        return tracks.map { track in
            // Channel 10 is the drum kit everywhere else, so a track that plays the synth by now leaves it.
            if let original = track.midiFileChannel, original != 9 || track.instrument.device != .synth { return original }
            if track.instrument.device == .drums { return 9 }
            defer { next += 1 }
            return automatic[next % automatic.count]
        }
    }

    /// A single performance for a MIDI instrument or another DAW, including a clip that
    /// only lives in Session. Notes and controllers are written on the clip's own grid, the notes
    /// as they stand in it: the arpeggiator is the track's, not the clip's.
    /// Its earliest placement supplies the conductor. Session-only clips use song time zero.
    public static func data(forClip id: ClipID, in project: Project) -> Data? {
        guard let location = project.clipLocation(id) else { return nil }
        let owner = project.tracks[location.track]
        let clip = owner.clips[location.clip]
        guard owner.kind == .instrument, clip.audio == nil, clip.length > 0 else { return nil }
        let anchor = owner.placements.filter { $0.clip == id }.map(\.start).min() ?? 0
        let end = anchor + clip.length
        let tempoMap = project.tempoMap
        var changes = project.tempoChanges.filter { $0.tick > anchor && $0.tick <= end }
            .map { TempoChange(tick: $0.tick - anchor, bpm: $0.bpm, curve: $0.curve) }
        // A clip can end inside a ramp. Its final fractional ramp still needs an endpoint.
        if let next = project.tempoChanges.first(where: { $0.tick > end }),
           next.curve == .linear, changes.last?.tick != clip.length {
            changes.append(TempoChange(tick: clip.length, bpm: tempoMap.bpm(at: end), curve: .linear))
        }
        let meter = project.meterMap
        let conductorSong = Project(name: clip.name, tempo: tempoMap.bpm(at: anchor), tempoChanges: changes,
                                    timeSignature: meter.signature(at: anchor))
        var events = conductor(conductorSong).filter { $0.tick < clip.length }
        // A clip may begin between song barlines. Keep each meter change at its exact
        // relative tick, even when that tick is not a barline measured from the clip start.
        for segment in meter.segments where segment.startTick > anchor && segment.startTick < end {
            events.append(meterEvent(segment.signature, at: segment.startTick - anchor))
        }
        let isolated = Track(name: clip.name, kind: .instrument, clips: [clip],
                             placements: [Placement(clip: id, start: 0)])
        let tracks = project.tracks.filter { $0.kind == .instrument }
        guard let index = tracks.firstIndex(where: { $0.id == owner.id }) else { return nil }
        let channel = channels(for: tracks)[index]
        events.append(contentsOf: Self.events(of: isolated, channel: channel, meter: meter).dropFirst())
        var out = header(format: 0, tracks: 1)
        chunk(events, to: &out, endingAt: clip.length)
        return out
    }

    private static func header(format: UInt16, tracks: UInt16) -> Data {
        var out = Data("MThd".utf8)
        append32(6, to: &out)
        append16(format, to: &out)
        append16(tracks, to: &out)
        append16(division, to: &out)
        return out
    }

    /// One timed event before it is written: its tick and its bytes after the delta time.
    struct Event {
        let tick: Tick
        let bytes: [UInt8]
    }

    static func conductor(_ project: Project) -> [Event] {
        var events = [Event(tick: 0, bytes: meta(0x03, Array(project.name.utf8)))]
        for segment in project.meterMap.segments {
            events.append(meterEvent(segment.signature, at: segment.startTick))
        }
        events += tempoSteps(of: project).map { tempo($0.bpm, at: $0.tick) }
        // The song's markers as Marker meta events (FF 06), where every DAW shows them on its ruler.
        for marker in project.allMarkers {
            events.append(Event(tick: marker.tick, bytes: meta(0x06, Array(marker.name.utf8))))
        }
        return events
    }

    /// The tempo map in steps, for formats that hold no ramp; `written` is the tempo the song itself names there, nil inside a ramp.
    static func tempoSteps(of project: Project) -> [(tick: Tick, bpm: Double, written: Double?)] {
        var steps: [(tick: Tick, bpm: Double, written: Double?)] = []
        let map = project.tempoMap
        for (index, segment) in map.segments.enumerated() {
            guard segment.isRamp, index + 1 < map.segments.count else {
                steps.append((segment.startTick, segment.bpm, segment.bpm))
                continue
            }
            // A step on every sixteenth note, each at the tempo that lasts as long as the ramp's own
            // sixteenth, so every step lands where the song plays it (`docs/FORMAT.md`, tempo change).
            let end = map.segments[index + 1].startTick
            var tick = segment.startTick
            while tick < end {
                let next = Swift.min(tick + rampStep, end)
                let seconds = map.seconds(at: next) - map.seconds(at: tick)
                let bpm = seconds > 0 ? Double(next - tick) * 60 / (seconds * Double(MusicalTime.ticksPerQuarter)) : segment.bpm
                steps.append((tick, bpm, tick == segment.startTick ? segment.bpm : nil))
                tick = next
            }
        }
        return steps
    }

    /// The length of one tempo step a ramp is written as: a sixteenth note.
    static let rampStep: Tick = MusicalTime.ticksPerQuarter / 4

    private static func meterEvent(_ signature: TimeSignature, at tick: Tick) -> Event {
        let power = UInt8(Swift.max(0, Int(Foundation.log2(Double(Swift.max(1, signature.denominator))).rounded())))
        return Event(tick: tick, bytes: meta(0x58, [UInt8(clamping: signature.numerator), power, 24, 8]))
    }

    static func tempo(_ bpm: Double, at tick: Tick) -> Event {
        let micros = UInt32(Swift.min(Swift.max((60_000_000 / bpm).rounded(), 1), 0xFF_FFFF))
        return Event(tick: tick, bytes: meta(0x51, [UInt8(micros >> 16 & 0xFF), UInt8(micros >> 8 & 0xFF), UInt8(micros & 0xFF)]))
    }

    /// `meter` holds the bars the arpeggiator's steps count in, as in the plan the engine plays.
    static func events(of track: Track, channel: UInt8, meter: MeterMap) -> [Event] {
        var events = [Event(tick: 0, bytes: meta(0x03, Array(track.name.utf8)))]
        var intervals = PlaybackPlan.noteIntervals(of: track)
        if let arpeggio = track.playingArpeggio { intervals = PlaybackPlan.arpeggiate(intervals, arpeggio, meter: meter) }
        for event in PlaybackPlan.events(from: intervals, controls: PlaybackPlan.controls(of: track)) {
            let pitch = event.pitch & 0x7F
            switch event.kind {
            case .noteOn(let velocity):
                events.append(Event(tick: event.tick, bytes: [0x90 | channel, pitch, Swift.max(1, velocity & 0x7F)]))
            case .noteOff:
                events.append(Event(tick: event.tick, bytes: [0x80 | channel, pitch, 0x40]))
            case let .control(number, value):
                events.append(Event(tick: event.tick, bytes: [0xB0 | channel, number & 0x7F, value & 0x7F]))
            case .notePitchBend: break // A single-channel MIDI 1 track cannot address a bend to one note.
            case .pitchBend(let value):
                events.append(Event(tick: event.tick, bytes: [0xE0 | channel, UInt8(value & 0x7F), UInt8(value >> 7 & 0x7F)]))
            }
        }
        return events
    }

    /// Writes `events` as one MTrk chunk in tick order (stable, so a meta event stays before a
    /// note at the same tick), closed with End of Track.
    static func chunk(_ events: [Event], to out: inout Data, endingAt end: Tick = 0) {
        let ordered = events.enumerated().sorted {
            $0.element.tick != $1.element.tick ? $0.element.tick < $1.element.tick : $0.offset < $1.offset
        }
        var body: [UInt8] = []
        var last: Tick = 0
        for (_, event) in ordered {
            let tick = Swift.max(event.tick, last)
            body += variableLength(UInt32(clamping: tick - last))
            body += event.bytes
            last = tick
        }
        body += variableLength(UInt32(clamping: Swift.max(0, end - last)))
        body += [0xFF, 0x2F, 0x00]
        out.append(contentsOf: Array("MTrk".utf8))
        append32(UInt32(clamping: body.count), to: &out)
        out.append(contentsOf: body)
    }

    static func meta(_ type: UInt8, _ payload: [UInt8]) -> [UInt8] {
        [0xFF, type] + variableLength(UInt32(clamping: payload.count)) + payload
    }

    /// A MIDI variable-length quantity: seven bits per byte, most significant first, every byte
    /// but the last with its top bit set. The format holds at most 28 bits.
    static func variableLength(_ value: UInt32) -> [UInt8] {
        var value = Swift.min(value, 0x0FFF_FFFF)
        var bytes = [UInt8(value & 0x7F)]
        value >>= 7
        while value > 0 {
            bytes.insert(UInt8(value & 0x7F) | 0x80, at: 0)
            value >>= 7
        }
        return bytes
    }

    private static func append32(_ value: UInt32, to out: inout Data) {
        out.append(contentsOf: [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }

    private static func append16(_ value: UInt16, to out: inout Data) {
        out.append(contentsOf: [UInt8(value >> 8), UInt8(value & 0xFF)])
    }
}
