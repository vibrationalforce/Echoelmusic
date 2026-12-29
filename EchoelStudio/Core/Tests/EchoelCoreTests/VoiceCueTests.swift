import Foundation
import XCTest
@testable import EchoelCore

final class VoiceCueTests: XCTestCase {
    func testSpokenProgressionFromTwoLanguages() throws {
        for text in ["Disco chords D minor seven two bars into F major seven into G, bass, 122 BPM",
                     "Disco Akkorde D-Moll sieben zwei Takte dann F Dur sieben dann G Bass 122 BPM"] {
            let cue = try VoiceCue.parse(text, hasHum: false)
            XCTAssertEqual(cue.music.chords, ["Dm7", "Dm7", "Fmaj7", "G"])
            XCTAssertEqual(cue.music.parts, [.chords, .bass])
            XCTAssertEqual(cue.music.bars, 4)
            XCTAssertEqual(cue.music.bpm, 122)
        }
    }

    func testBassHumWithNewMusicIsOneEditableUndoAndNoBioData() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let before = store.project
            let text = "Mach vier Takte Deep Techno Groove bei 150 BPM, gesummte Melodie als Bass, Herzschlag auf Filter, 35 Grad links, Atem für Visuals"
            let cue = try VoiceCue.parse(text, hasHum: true)
            XCTAssertTrue(cue.scene.heartFilter)
            XCTAssertFalse(cue.scene.breathFilter)
            XCTAssertTrue(cue.scene.visuals)
            let tones = [VoiceTone(pitch: 69, velocity: 75, start: 0, duration: 0.19),
                         VoiceTone(pitch: 73, velocity: 90, start: 0.2, duration: 0.3)]
            let plan = try cue.preview(in: store, selected: nil, bar: 2, tones: tones, snap: false)
            XCTAssertEqual(store.project, before)
            let audition = try XCTUnwrap(plan.audition)
            XCTAssertEqual(audition.tracks.count, 3)
            XCTAssertTrue(audition.modRoutes.isEmpty)
            XCTAssertTrue(audition.tracks.allSatisfy { $0.placements.first?.start == 0 })
            try plan.edit.apply(to: store)
            let song = store.project
            XCTAssertEqual(song.tempo, 150)
            XCTAssertEqual(song.tracks.count, 3)
            XCTAssertEqual(song.modRoutes.map(\.source), [.heartRate])
            let hum = try XCTUnwrap(song.tracks.last)
            XCTAssertEqual(hum.spatialObject?.position.azimuth, 35)
            let notes = try XCTUnwrap(hum.clips.first).notes
            XCTAssertEqual(notes.map(\.pitch), [33, 37])
            XCTAssertEqual(notes.map(\.start), [0, 480])
            XCTAssertEqual(hum.placements.first?.start, 3840)
            XCTAssertEqual(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(song)), song)
            XCTAssertEqual(store.undoStack.count, 1)
            store.undo()
            XCTAssertEqual(store.project, before)
        }
    }

    func testNoGuessingWithoutAValidTargetOrStablePhrase() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let cue = try VoiceCue.parse("Herz auf Filter", hasHum: false)
            XCTAssertThrowsError(try cue.preview(in: store, selected: nil, bar: 1, tones: [], snap: false))
            let malformed = VoiceTone(pitch: 60, velocity: 80, start: .nan, duration: 1)
            XCTAssertThrowsError(try VoiceCue().preview(in: store, selected: nil, bar: 1, tones: [malformed], snap: false))
            XCTAssertThrowsError(try VoiceCue.parse("No drums", hasHum: false))
            XCTAssertThrowsError(try VoiceCue.parse("gesummte Melodie als Bass", hasHum: false))
            XCTAssertThrowsError(try VoiceCue.parse("Mach es leiser", hasHum: false))
            XCTAssertThrowsError(try VoiceCue.parse("Spiele 50000 BPM", hasHum: false))
            XCTAssertFalse(store.canUndo)
        }
    }

    func testVisualOnlyDoesNotWriteAndReopenedDocumentRejectsOldProposal() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let local = try VoiceCue.parse("Visuals", hasHum: false)
            let display = try local.preview(in: store, selected: nil, bar: 1, tones: [], snap: false)
            try display.edit.apply(to: store)
            XCTAssertFalse(store.canUndo)
            let music = try VoiceCue.parse("Drums, 126,5 BPM", hasHum: false)
            XCTAssertEqual(music.music.bpm, 126.5)
            let old = try music.preview(in: store, selected: nil, bar: 1, tones: [], snap: true)
            store.open(store.project)
            XCTAssertThrowsError(try old.edit.apply(to: store))
            XCTAssertFalse(store.canUndo)
        }
    }

    func testBoundedModelFieldsAndNormalTools() throws {
        let response = #"{"operation":"Voice Arrangement","arguments":[{"field":"parts","value":"bass,drums"},{"field":"azimuth","value":"-30"},{"field":"filter","value":"both"},{"field":"visuals","value":"on"}]}"#
        let cue = try XCTUnwrap(VoiceCue.decode(response, hasHum: false))
        XCTAssertEqual(cue.scene.azimuth, -30)
        XCTAssertTrue(cue.scene.visuals && cue.scene.heartFilter && cue.scene.breathFilter)
        XCTAssertEqual(cue.music.parts, [.bass, .drums])
        for bad in ["-181", "NaN", "inf"] {
            XCTAssertThrowsError(try VoiceCue.decode(response.replacingOccurrences(of: "-30", with: bad), hasHum: true))
        }
        XCTAssertThrowsError(try VoiceCue.decode(response.replacingOccurrences(of: "filter", with: "openCamera"), hasHum: false))
        XCTAssertThrowsError(try VoiceCue.decode(response.replacingOccurrences(of: "filter", with: "parts"), hasHum: false))
        let ordinary = #"{"operation":"Set Tempo","arguments":[{"field":"BPM","value":"125"}]}"#
        XCTAssertNil(try VoiceCue.decode(ordinary, hasHum: false))
        XCTAssertThrowsError(try VoiceCue.decode("{\"steps\":[\(response),\(ordinary)]}", hasHum: false))
    }

    func testGridAndTempoChangePreserveMonophony() async throws {
        try await MainActor.run {
            let store = ProjectStore(project: Project(tempo: 120, tempoChanges: [TempoChange(tick: 960, bpm: 60)]))
            let tones = [VoiceTone(pitch: 65, velocity: 70, start: 0.01, duration: 0.7),
                         VoiceTone(pitch: 67, velocity: 75, start: 0.49, duration: 0.99)]
            let plan = try VoiceCue().preview(in: store, selected: nil, bar: 1, tones: tones, snap: true)
            try plan.edit.apply(to: store)
            let notes = try XCTUnwrap(store.project.tracks.first?.clips.first).notes
            XCTAssertEqual(notes.map(\.start), [0, 960])
            XCTAssertEqual(notes.map(\.length), [960, 960])
        }
    }
    func testSpokenAccidentalsArticlesAndAxisUnits() throws {
        XCTAssertEqual(try VoiceCue.parse("A drum beat", hasHum: false).music.parts, [.drums])
        XCTAssertEqual(try VoiceCue.parse("Chords Am F G", hasHum: false).music.chords, ["Am", "F", "G"])
        XCTAssertEqual(try VoiceCue.parse("D minor seventh", hasHum: false).music.chords, ["Dm7"])
        let position = try VoiceCue.parse("Azimuth 35° elevation 20 degrees", hasHum: false)
        XCTAssertEqual(position.scene.azimuth, 35)
        XCTAssertEqual(position.scene.elevation, 20)
        for text in ["don’t add drums", "Chords Dm9", "Dm7/F"] {
            XCTAssertThrowsError(try VoiceCue.parse(text, hasHum: false))
        }
    }

    func testUnsnappedFirstNoteAtBarSixteenIsNotOneTickEarly() async throws {
        try await MainActor.run {
            let store = ProjectStore(project: Project(tempo: 150))
            let line = [VoiceTone(pitch: 68, velocity: 72, start: 0, duration: 0.4)]
            let plan = try VoiceCue().preview(in: store, selected: nil, bar: 16, tones: line, snap: false)
            try plan.edit.apply(to: store)
            XCTAssertEqual(store.project.tracks.first?.clips.first?.notes.first?.start, 0)
            XCTAssertEqual(store.project.tracks.first?.placements.first?.start, 57_600)
        }
    }
}
