import EchoelCore
import Foundation
import XCTest

final class VoiceCompositionTests: XCTestCase {
    func testSpokenAndWrittenChordsKeepEveryRequestedExtension() {
        for (request, symbol) in [
            ("D-Moll sieben", "Dm7"), ("D minor seventh", "Dm7"), ("F Dur 7", "Fmaj7"),
            ("F major seven", "Fmaj7"), ("G", "G"), ("B♭7", "Bb7"), ("H moll", "Bm"),
            ("F sharp minor", "F#m"), ("Fism7", "F#m7"), ("Es", "Eb"), ("Asus4", "Asus4"),
            ("CM7", "Cmaj7"), ("Cm7b5", "Cø7"), ("Gsus2", "Gsus2"), ("C diminished", "C°")
        ] {
            XCTAssertEqual(VoiceComposition.chordSymbol(request), symbol, request)
            XCTAssertEqual(VoiceComposition.chordSymbol(symbol), symbol)
        }
        for bad in ["", "Drums", "Dm7/F", "Dm9", "Gm7 C7", "G 7 turn on", String(repeating: "D", count: 100)] {
            XCTAssertNil(VoiceComposition.chordSymbol(bad))
        }
    }

    @MainActor func testCombinedDiscoSketchCreatesEditableClipsInOneUndo() async throws {
        let baseline = try StarterProject.empty.project()
        let store = ProjectStore(project: baseline)
        let request = VoiceComposition(chords: ["Dm7", "Dm7", "Fmaj7", "G"], bpm: 122,
                                       parts: [.chords, .bass, .drums, .arp], style: .disco)
        let draft = try request.build(in: store.project, startBar: 2)
        XCTAssertEqual(store.project, baseline)
        XCTAssertFalse(store.canUndo)
        XCTAssertTrue(draft.detail.contains("Song base tempo from bar 1"))
        try store.perform(draft.commands, title: "Voice")
        let applied = store.project
        XCTAssertEqual(applied.tempo, 122)
        XCTAssertEqual(applied.context, baseline.context)
        XCTAssertEqual(applied.tracks.first, baseline.tracks.first)
        let added = Array(applied.tracks.dropFirst())
        XCTAssertEqual(added.map(\.name), ["Voice Chords", "Voice Bass", "Voice Arp", "Voice Drums"])
        XCTAssertEqual(added.first?.id, draft.target)
        XCTAssertEqual(added.last?.instrument.device, .drums)
        let ticks = MusicalTime.ticksPerBar(.common)
        for track in added {
            let clip = try XCTUnwrap(track.clips.first)
            XCTAssertEqual(clip.length, 4 * ticks)
            XCTAssertEqual(track.placements.first?.clip, clip.id)
            XCTAssertEqual(track.placements.first?.start, ticks)
            XCTAssertLessThanOrEqual(track.mixer.volumeDB, -18)
            XCTAssertFalse(clip.notes.isEmpty)
        }
        let notes = try XCTUnwrap(applied.track(draft.target)?.clips.first).notes
        let expected = [[0, 2, 5, 9], [0, 2, 5, 9], [0, 4, 5, 9], [2, 7, 11]]
        for (bar, classes) in expected.enumerated() {
            let voiced = notes.filter { $0.start / ticks == Tick(bar) }.map { $0.pitch % 12 }
            XCTAssertEqual(Set(voiced).sorted(), classes)
        }
        let roundTrip = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(applied))
        XCTAssertEqual(roundTrip, applied)
        XCTAssertEqual(store.undoStack.count, 1)
        store.undo()
        XCTAssertEqual(store.project, baseline)
    }

    func testTechnoBassLeavesTheKickSpaceAndPreservesTheMeterAndTempoMaps() throws {
        let initialBar = MusicalTime.ticksPerBar(.common)
        let change = TimeSignatureChange(tick: initialBar, signature: TimeSignature(7, 8))
        var song = Project(timeSignatureChanges: [change])
        try Command.setTempoChange(at: initialBar, bpm: 132).apply(to: &song)
        let original = song
        let request = VoiceComposition(chords: ["Dm7", "Fmaj7"], bars: 2, bpm: 150,
                                       parts: [.drums, .bass], style: .techno)
        let draft = try request.build(in: song)
        for command in draft.commands { try command.apply(to: &song) }
        XCTAssertEqual(song.timeSignatureChanges, original.timeSignatureChanges)
        XCTAssertEqual(song.tempoChanges, original.tempoChanges)
        XCTAssertEqual(song.tempo, 150)
        let bass = try XCTUnwrap(song.track(draft.target)?.clips.first)
        let kit = try XCTUnwrap(song.tracks.last?.clips.first)
        let kicks = kit.notes.filter { $0.pitch == 36 }.map(\.start)
        XCTAssertEqual(kicks.count, 11)
        XCTAssertEqual(bass.length, initialBar + 7 * 480)
        XCTAssertEqual(bass.notes.first?.start, 480)
        XCTAssertEqual(bass.notes.first?.pitch, 38)
        XCTAssertEqual(bass.notes.first(where: { $0.start >= initialBar })?.start, initialBar + 240)
        XCTAssertEqual(bass.notes.first(where: { $0.start >= initialBar })?.pitch, 41)
        XCTAssertTrue(Set(kicks).isDisjoint(with: bass.notes.map(\.start)))
    }

    func testAutomaticIdeaKeepsScaleAndTuningAcrossRepeatedRequests() throws {
        let context = MusicalContext(root: 2, scale: .dorian, concertPitch: 432, swing: 0.13)
        var song = Project(context: context)
        let request = VoiceComposition(bars: 8, parts: [.chords, .arp])
        for _ in 0..<2 {
            let draft = try request.build(in: song)
            for command in draft.commands { try command.apply(to: &song) }
        }
        XCTAssertEqual(song.context, context)
        XCTAssertEqual(Set(song.tracks.map(\.name)).count, 4)
        for track in song.tracks {
            let clip = try XCTUnwrap(track.clips.first)
            XCTAssertFalse(clip.notes.isEmpty)
            XCTAssertTrue(clip.notes.allSatisfy { context.contains($0.pitch) })
        }
    }

    func testEveryStyleFitsEveryBeatDivisionIncludingSingleBeatBars() throws {
        for style in VoiceComposition.Style.allCases {
            for denominator in TimeSignature.allowedDenominators {
                var song = Project(timeSignature: TimeSignature(1, denominator))
                let request = VoiceComposition(chords: ["B♭7", "C#dim", "G7sus4"], bars: 4,
                                               parts: Set(VoiceComposition.Part.allCases), style: style)
                let draft = try request.build(in: song)
                for command in draft.commands { try command.apply(to: &song) }
                for track in song.tracks {
                    let clip = try XCTUnwrap(track.clips.first)
                    XCTAssertFalse(clip.notes.isEmpty)
                    XCTAssertTrue(clip.notes.allSatisfy { $0.length > 0 && $0.start >= 0 && $0.start + $0.length <= clip.length })
                }
            }
        }
    }

    func testRefusesTruncationUnknownChordsInvalidNumbersAndOverfullSong() throws {
        let song = Project()
        let bad: [VoiceComposition] = [
            .init(chords: ["Dm7", "F"], bars: 1), .init(chords: ["Dm7", "bad"]), .init(parts: []),
            .init(bars: .max), .init(bars: 0), .init(bpm: .infinity), .init(bpm: .nan), .init(bpm: -2)
        ]
        for request in bad { XCTAssertThrowsError(try request.build(in: song)) }
        XCTAssertThrowsError(try VoiceComposition().build(in: song, startBar: .max))
        XCTAssertThrowsError(try VoiceComposition().build(in: song, startBar: 9_999))
        var full = Project()
        for index in 1...Track.limit(for: .instrument) {
            try Command.addTrack(id: TrackID(), name: "Track \(index)", kind: .instrument, index: nil).apply(to: &full)
        }
        XCTAssertThrowsError(try VoiceComposition().build(in: full))
    }
}
