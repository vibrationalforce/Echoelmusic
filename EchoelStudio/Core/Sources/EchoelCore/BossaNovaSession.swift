/// An editable example song, separate from the note-free StarterProject choices.
/// Nothing is installed or played by the factory. Every invocation owns fresh IDs.
public enum BossaNovaSession {
    public static let title = "Bossa Nova"
    private static let step = MusicalTime.ticksPerQuarter / 4
    private static let meter = TimeSignature(2, 4)

    private struct Chord {
        let root: Int
        let voices: [Int]

        init(_ root: Int, _ voices: [Int]) {
            self.root = root
            self.voices = voices
        }
    }

    // The bass supplies the root. Keep the four inner voices close between changes.
    private static let f9 = Chord(41, [57, 60, 64, 67])     // Fmaj9
    private static let f6 = Chord(41, [57, 60, 62, 67])     // F6/9
    private static let am = Chord(45, [55, 59, 60, 64])     // Am9
    private static let d7 = Chord(38, [54, 57, 60, 63])     // D7 flat 9
    private static let gm = Chord(43, [53, 57, 58, 62])     // Gm9
    private static let c7 = Chord(36, [52, 57, 58, 62])     // C13
    private static let cm = Chord(36, [55, 58, 62, 63])     // Cm9
    private static let f7 = Chord(41, [57, 62, 63, 67])     // F13
    private static let bb = Chord(46, [53, 57, 60, 62])     // B flat maj9
    private static let bm6 = Chord(46, [53, 55, 60, 61])    // B flat minor 6/9

    // Start and duration in sixteenths, local to the scene. The rests leave room to play.
    private typealias Tone = (at: Int, pitch: Int, duration: Int, velocity: Int)
    private struct Section {
        let name: String
        let harmony: [Chord]
        let melody: [Tone]
    }

    private static let sections = [
        Section(name: "A · Praia", harmony: [f9, f6, am, d7, gm, c7, f6, c7], melody: [
            (3, 72, 2, 65), (6, 76, 4, 76), (11, 74, 2, 62), (14, 72, 5, 70),
            (21, 71, 2, 61), (24, 69, 3, 72), (29, 66, 2, 58), (32, 67, 6, 72),
            (39, 69, 3, 60), (43, 70, 2, 68), (46, 69, 6, 75), (59, 67, 3, 58)
        ]),
        Section(name: "A2 · Brisa", harmony: [f9, f6, am, d7, gm, c7, cm, f7], melody: [
            (2, 69, 1, 53), (3, 72, 2, 67), (6, 79, 5, 77), (12, 77, 2, 63),
            (15, 76, 4, 71), (21, 72, 2, 62), (24, 75, 3, 69), (28, 72, 2, 58),
            (31, 74, 5, 77), (38, 70, 2, 60), (41, 69, 4, 68), (46, 67, 4, 60),
            (52, 70, 2, 62), (55, 72, 3, 68), (60, 75, 3, 74)
        ]),
        Section(name: "B · Maré", harmony: [bb, bb, bm6, bm6, am, d7, gm, c7], melody: [
            (0, 74, 6, 73), (7, 77, 3, 62), (12, 81, 3, 71), (16, 79, 5, 75),
            (22, 77, 3, 63), (27, 73, 4, 67), (32, 72, 5, 72), (38, 71, 2, 59),
            (41, 69, 3, 66), (46, 66, 2, 58), (48, 67, 5, 71), (55, 70, 3, 62),
            (60, 76, 3, 70)
        ]),
        Section(name: "A3 · Volta", harmony: [f9, d7, gm, c7, am, d7, gm, f6], melody: [
            (0, 77, 3, 73), (4, 76, 2, 57), (7, 72, 4, 67), (13, 69, 2, 57),
            (16, 70, 6, 69), (23, 74, 3, 63), (28, 72, 3, 67), (35, 71, 2, 56),
            (38, 72, 4, 69), (44, 69, 2, 61), (48, 67, 4, 64), (53, 70, 2, 57),
            (56, 69, 5, 67)
        ])
    ]

    public static func project() throws -> Project {
        var song = Project(name: title, tempo: 120, timeSignature: meter, context: MusicalContext(root: 5, scale: .major))
        try Command.setVolume(.master, db: StarterProject.masterVolumeDB).apply(to: &song)
        let keys = TrackID(), nylon = TrackID(), bass = TrackID(), drums = TrackID()
        for (track, name) in [(keys, "Keys"), (nylon, "Nylon"), (bass, "Bass"), (drums, "Drums")] {
            try Command.addTrack(id: track, name: name, kind: .instrument, index: nil).apply(to: &song)
        }
        try Command.loadInstrumentPreset(keys, name: "Soft Keys").apply(to: &song)
        try Command.setPan(.track(keys), pan: 0.12).apply(to: &song)
        try Command.setInstrumentSound(nylon, preset: "Nylon", values: [
            "synth.engine": 8, "synth.character": 0.42, "synth.cutoff": 3400, "synth.resonance": 0.1,
            "synth.filterAmount": 0.3, "synth.attack": 0.002, "synth.decay": 0.22, "synth.sustain": 0.28,
            "synth.release": 0.09, "synth.level": 0.26
        ]).apply(to: &song)
        try Command.setPan(.track(nylon), pan: -0.16).apply(to: &song)
        try Command.loadInstrumentPreset(bass, name: "Sub Bass").apply(to: &song)
        try Command.setInstrumentParameter(bass, key: "synth.waveform", value: 3).apply(to: &song)
        try Command.setInstrumentParameter(bass, key: "synth.sustain", value: 0.52).apply(to: &song)
        try Command.setInstrumentDevice(drums, .drums).apply(to: &song)
        try Command.setInstrumentSound(drums, preset: "Bossa Rim", values: [
            "drums.sideStick": 1, "drums.kickGlide": 0.45, "drums.kick.decay": 0.57,
            "drums.rim.decay": 0.8, "drums.closedHat.level": 0.65, "drums.closedHat.decay": 0.55
        ]).apply(to: &song)
        try Command.setVolume(.track(drums), db: -5).apply(to: &song)

        var start: Tick = 0
        for section in sections {
            let scene = SceneID()
            let length = Tick(section.harmony.count) * MusicalTime.ticksPerBar(meter)
            try Command.addScene(id: scene, name: section.name, index: nil).apply(to: &song)
            try Command.addMarker(at: start, name: section.name).apply(to: &song)
            let lead = section.melody.map { tone in
                Note(pitch: tone.pitch, velocity: tone.velocity, start: Tick(tone.at) * step, length: Tick(tone.duration) * step)
            }
            let band = backing(for: section)
            for (track, notes) in [(keys, lead), (nylon, band.chords), (bass, band.bass), (drums, band.drums)] {
                let clip = ClipID()
                try Command.createClip(track: track, id: clip, name: section.name, length: length).apply(to: &song)
                try Command.addNotes(clip, notes).apply(to: &song)
                try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: start).apply(to: &song)
                try Command.setSlot(track: track, scene: scene, clip: clip).apply(to: &song)
            }
            start += length
        }
        return song
    }

    private static func backing(for section: Section) -> (chords: [Note], bass: [Note], drums: [Note]) {
        var chords: [Note] = [], bass: [Note] = [], drums: [Note] = []
        let hats = [40, 24, 34, 26, 46, 25, 36, 28]
        for (bar, chord) in section.harmony.enumerated() {
            let down = Tick(bar) * 8 * step
            let even = bar.isMultiple(of: 2)
            let ending = bar == section.harmony.count - 1
            let fifth = chord.root > 41 ? chord.root - 5 : chord.root + 7
            bass.append(Note(pitch: chord.root, velocity: 83, start: down, length: 3 * step))
            bass.append(Note(pitch: fifth, velocity: 70, start: down + 4 * step, length: ending ? 2 * step : 3 * step))
            // A two-bar 3+3+4+3+3 rim figure. The guitar answers ahead of the second downbeat.
            for pulse in (even ? [0, 3, 6] : [2, 5]) {
                let onset = down + Tick(pulse) * step
                drums.append(Note(pitch: 37, velocity: pulse == 3 || pulse == 5 ? 66 : 53, start: onset, length: 90))
            }
            for pulse in (even ? [0, 3, 6] : [0, 2, 5]) {
                let velocity = (pulse == 0 ? (even ? 66 : 44) : 57) + (ending ? -5 : 0)
                for (finger, pitch) in chord.voices.enumerated() {
                    let onset = down + Tick(pulse) * step + Tick(finger) * 7
                    chords.append(Note(pitch: pitch, velocity: velocity - 2 * finger, start: onset, length: 390))
                }
            }
            for pulse in (ending ? [0, 4, 7] : [0, 4]) {
                let velocity = pulse == 7 ? 35 : (pulse == 0 ? 59 : 49)
                drums.append(Note(pitch: 36, velocity: velocity, start: down + Tick(pulse) * step, length: 120))
            }
            // Closed noise hat instead of the GM shaker, which the built-in kit does not map.
            for (pulse, velocity) in hats.enumerated() where !ending || pulse < 7 {
                let lag: Tick = pulse.isMultiple(of: 2) ? 0 : 11
                drums.append(Note(pitch: 42, velocity: velocity, start: down + Tick(pulse) * step + lag, length: 80))
            }
        }
        return (chords, bass, drums)
    }
}
