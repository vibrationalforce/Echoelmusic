/// Eight modelled hits, packed once off the render thread into a regular song sample. The
/// ordered slice starts are measured in the original WAV's frames, never in output frames.
public struct WorldKit: Sendable {
    public static let sampleRate = 48_000.0
    public static let voices = 60...67

    public let samples: [Float]
    public let slices: [SampleSlice]

    public init(samples voices: [[Float]]) throws {
        guard voices.count == Self.voices.count, voices.allSatisfy({ hit in
            (2...192_000).contains(hit.count) && hit.allSatisfy { $0.isFinite && abs($0) <= 1 }
                && hit.contains { $0 != 0 }
        }) else {
            throw CommandError.invalidValue(parameter: "samples", reason: "expected eight playable mono hits")
        }
        var frames: [Float] = []
        frames.reserveCapacity(voices.reduce(0) { $0 + $1.count })
        var pads: [SampleSlice] = []
        for hit in voices {
            pads.append(SampleSlice(start: frames.count))
            frames.append(contentsOf: hit)
        }
        samples = frames
        slices = pads
    }

    /// The identity travels with the song. Renaming a track or tuning a pad keeps its behaviour.
    /// An ordinary eight-slice break keeps its original controller behaviour.
    public static func path(audio: MediaID) -> String {
        "\(MediaFile.directory)/wr1-\(audio).wav"
    }

    private static func playable(_ file: MediaFile, slices: [SampleSlice]) -> Bool {
        guard file.kind == .audio, file.path == path(audio: file.id), file.hasUsableFormat,
              file.sampleRate == sampleRate, slices.count == voices.count,
              (try? SampleSlice.validate(slices, frameCount: file.frameCount)) != nil else { return false }
        var end = file.frameCount
        for pad in slices.reversed() {
            guard end - pad.start >= 2 else { return false }
            end = pad.start
        }
        return true
    }

    public static func isExpressive(track: Track, in project: Project) -> Bool {
        guard track.kind == .instrument, track.instrument.device == .sampler,
              let media = track.instrument.sample, let file = project.mediaFile(media),
              let slices = track.instrument.slices else { return false }
        return playable(file, slices: slices)
    }

    /// Convert a rhythm proposal to actual pad notes. Preserve its identity, timing, dynamics
    /// and any existing per-note edits. The shaker has no pitched membrane to flex.
    public static func padClip(_ clip: Clip, expression: Bool) throws -> Clip {
        try Command.validateLength(clip.length)
        try Command.requireExposedMIDI(clip)
        guard clip.audio == nil, clip.controls.isEmpty, !clip.notes.isEmpty else {
            throw CommandError.invalidValue(parameter: "clip", reason: "expected a rhythm with notes only")
        }
        var result = clip
        var seen = Set<NoteID>()
        result.notes = try clip.notes.map { note in
            try Command.validate(note, in: clip)
            guard seen.insert(note.id).inserted else { throw CommandError.duplicateID(note.id.description) }
            guard voices.contains(note.pitch) else {
                throw CommandError.invalidValue(parameter: "pitch", reason: "no pad for this voice")
            }
            var hit = note
            hit.pitch = SampleSlice.firstNote + (note.pitch - voices.lowerBound)
            if expression, note.pitch != 65, note.pitchBends == nil {
                // Velocity-dependent attack falling back to centre in at most a 32nd note.
                // Per-note full scale in the pad player is 48 semitones, i.e. 4800 cents.
                let duration = min(note.length, clip.length - note.start)
                let settle = min(duration - 1, MusicalTime.ticksPerQuarter / 8)
                if settle >= 2 {
                    let cents = 25.0 * Double(note.velocity) / 127
                    let shift = UInt32((cents / 4_800 * Double(Int32.max)).rounded())
                    hit.pitchBends = [
                        .init(offset: 0, value: 0x8000_0000 + shift),
                        .init(offset: settle / 2, value: 0x8000_0000 + shift / 3),
                        .init(offset: settle, value: 0x8000_0000)
                    ]
                }
            }
            return hit
        }.sorted(by: Command.noteOrder)
        return result
    }

    /// Commit only after the WAV and the in-memory buffer exist. These commands create a
    /// separate track. They never replace a musician's sound or change the project's meter.
    public static func commands(file: MediaFile, slices: [SampleSlice], clip: Clip, at start: Tick,
                                track: TrackID, body: Bool, spatial: Bool, expression: Bool) throws -> [Command] {
        guard playable(file, slices: slices), slices.first?.start == 0 else {
            throw CommandError.invalidValue(parameter: "file", reason: "the file does not match the eight pads")
        }
        let pads = try padClip(clip, expression: expression)
        try validatePlacement(pads, start: start)
        var batch: [Command] = [
            .addMedia(file),
            .addTrack(id: track, name: Names.derived(clip.name, suffix: "Pads"), kind: .instrument, index: nil),
            .setInstrumentDevice(track, .sampler),
            .setInstrumentSample(track, file.id),
            .setSamplerSlices(track, slices),
            .setInstrumentParameter(track, key: SynthParameter.samplerMode.key.rawValue, value: 1),
            .setVolume(.track(track), db: -4)
        ]
        batch += placement(pads, at: start, on: track)
        if spatial {
            batch += motion(track: track, start: start, length: pads.length)
        }
        if body {
            // A missing breath reading contributes exactly zero. The normal mix engine smooths
            // this small fader movement. No sensor is started and no reading enters the clip.
            batch.append(.setModRoute(ModulationRoute(source: .breath, target: .volume(track), depth: 0.06)))
        }
        return batch
    }

    /// The musician may also play the pattern with the first eight pads of a personal sample.
    public static func canAppend(to track: Track) -> Bool {
        track.kind == .instrument && track.instrument.device == .sampler && track.instrument.sample != nil
            && (track.instrument.slices?.count ?? 0) >= voices.count
    }

    /// Make a separate editable take, without changing any existing pads, mappings or lanes.
    public static func append(clip: Clip, at start: Tick, to track: Track, expression: Bool) throws -> [Command] {
        guard canAppend(to: track) else {
            throw CommandError.invalidValue(parameter: "track", reason: "choose a sampler with at least eight pads")
        }
        var pads = try padClip(clip, expression: expression)
        try validatePlacement(pads, start: start)
        for part in track.placements {
            guard let index = track.clipIndex(part.clip) else { throw CommandError.unknownClip(part.clip) }
            let (end, overflow) = part.start.addingReportingOverflow(track.clips[index].length)
            guard !overflow, end <= start || part.start >= start + pads.length else {
                throw CommandError.invalidValue(parameter: "start", reason: "another clip already plays there")
            }
        }
        pads.id = ClipID()
        pads.notes = pads.notes.map { original in
            var copy = original
            copy.id = NoteID()
            return copy
        }
        return placement(pads, at: start, on: track.id)
    }

    private static func validatePlacement(_ clip: Clip, start: Tick) throws {
        try Command.validateStart(start)
        guard start <= MusicalTime.maximumTick - clip.length else {
            throw CommandError.invalidValue(parameter: "start", reason: "the rhythm would extend past the song limit")
        }
    }

    private static func placement(_ clip: Clip, at start: Tick, on track: TrackID) -> [Command] {
        [.createClip(track: track, id: clip.id, name: clip.name, length: clip.length),
         .addNotes(clip.id, clip.notes),
         .placeClip(track: track, id: PlacementID(), clip: clip.id, start: start)]
    }

    /// A shallow arc returns to its starting pose, with mirrored pan for stereo monitoring.
    /// The four curves live on the arrangement timeline and remain editable independently.
    private static func motion(track: TrackID, start: Tick, length: Tick) -> [Command] {
        let home = SpatialPosition(azimuth: 0, elevation: 0, distance: 0.9)
        let poses = [home, SpatialPosition(azimuth: 35, elevation: 12, distance: 0.8),
                     SpatialPosition(azimuth: 0, elevation: 22, distance: 0.75),
                     SpatialPosition(azimuth: -35, elevation: 12, distance: 0.8), home]
        var changes: [Command] = [.setSpatialPosition(track: track, position: home)]
        guard length >= 4 else { return changes }
        func points(_ read: (SpatialPosition) -> Double) -> [AutomationPoint] {
            poses.enumerated().map { index, pose in
                AutomationPoint(tick: start + Tick(index) * length / 4, value: read(pose))
            }
        }
        for axis in SpatialAxis.allCases {
            let address = ParameterAddress(.track(track), axis.key)
            changes.append(.setAutomation(address, points: points { axis.value(in: $0) }))
        }
        changes.append(.setAutomation(.pan(track), points: points { -$0.azimuth / 90 }))
        return changes
    }
}
