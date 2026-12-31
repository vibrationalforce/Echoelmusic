import EchoelCore
import EchoelDSP
import Foundation
import XCTest
#if canImport(FoundationXML)
import FoundationXML
#endif

/// The whole way a player takes: a recorded line and an MPE performance become notes that can be
/// edited, a score with its parts, a film cue and a file for another program — and nothing on
/// that way touches what was played.
final class ScorePathTests: XCTestCase {
    private let rate = 48_000.0
    private let bar: Tick = 3_840

    /// A sung line at 120 BPM: a quarter each, 60 ms of breath between them. Three partials.
    private func recording(_ pitches: [Int]) -> [Float] {
        var samples: [Float] = []
        for pitch in pitches {
            let hertz = 440 * pow(2, Double(pitch - 69) / 12)
            for i in 0..<24_000 {
                let t = Double(i) / rate, sounding = t < 0.44
                let edge = min(1, min(t, max(0, 0.44 - t)) / 0.005)
                let wave = (1...3).reduce(0.0) { $0 + sin(2 * .pi * hertz * Double($1) * t) / Double($1 * $1) }
                samples.append(sounding ? Float(0.4 * edge * wave) : 0)
            }
        }
        return samples
    }

    /// Two fingers of an MPE keyboard on one key, on channels 2 and 10; the second bends a whole tone up.
    private func performance() -> Data {
        func chunk(_ tag: String, _ body: [UInt8]) -> [UInt8] {
            let n = UInt32(body.count)
            return Array(tag.utf8) + [UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] + body
        }
        let zone: [UInt8] = [0, 0xB0, 101, 0, 0, 0xB0, 100, 6, 0, 0xB0, 6, 15]
        let wheel = 8_192 + 8_192 * 2 / 48 + 1
        func delta(_ ticks: Int) -> [UInt8] { [UInt8(ticks >> 7) | 0x80, UInt8(ticks & 127)] }
        var notes: [UInt8] = [0, 0x91, 60, 90, 0, 0x99, 60, 70]
        notes += delta(960) + [0xE9, UInt8(wheel & 127), UInt8(wheel >> 7)]
        notes += delta(960) + [0x91, 60, 0]
        notes += delta(1_920) + [0x99, 60, 0, 0, 0xFF, 0x2F, 0]
        return Data(chunk("MThd", [0, 0, 0, 1, 0x03, 0xC0]) + chunk("MTrk", zone + notes))
    }

    /// Every sounding pitch of a MusicXML file, tied notes once, per part.
    private final class Pitches: NSObject, XMLParserDelegate {
        var parts: [[Int]] = [], text = "", step = "", alter = 0, octave = 0, transpose = 0, stops = false, isNote = false, pitched = false
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            text = ""
            switch name {
            case "part": parts.append([]); transpose = 0
            case "note": (alter, stops, pitched) = (0, false, false)
            case "pitch": pitched = true
            case "tie": stops = stops || attributes["type"] == "stop"
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let number = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            switch name {
            case "step": step = text
            case "alter": alter = number
            case "octave": octave = number
            case "chromatic": transpose = number
            case "note" where pitched && !stops:
                let natural = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][step] ?? 0
                parts[parts.count - 1].append(12 * (octave + 1) + natural + alter + transpose)
            default: break
            }
        }
    }

    private func pitches(_ data: Data) throws -> [[Int]] {
        let parser = XMLParser(data: data), reader = Pitches()
        parser.delegate = reader
        XCTAssertTrue(parser.parse())
        return reader.parts
    }

    @MainActor func testARecordingAndAPerformanceBecomeAScoreForAFilm() async throws {
        let sung = [62, 64, 66, 69, 67, 66, 64, 62]
        let samples = recording(sung), file = performance()
        let media = MediaFile(name: "Voice", path: "Media/voice.wav", frameCount: samples.count, sampleRate: rate)
        let voice = TrackID(), region = RegionID()
        let store = ProjectStore(project: Project(name: "Cue", tempo: 120))
        try store.perform([.addMedia(media), .addTrack(id: voice, name: "Voice", kind: .audio, index: nil),
                           .placeAudio(track: voice, id: region, media: media.id, start: 0)], title: "Record")
        let recorded = store.project

        // The recording is heard, and the notes land in one step beside it.
        let heard = try XCTUnwrap(NoteTranscriber.transcribe(samples, sampleRate: rate))
        XCTAssertEqual(heard.notes.count, sung.count)
        XCTAssertFalse(heard.notes.contains(where: \.isUncertain))
        let melody = TrackID(), melodyClip = ClipID()
        let notes = heard.notes.map { HeardNote(start: $0.start, length: $0.length, hertz: $0.hertz, velocity: $0.velocity) }
        try store.perform(try XCTUnwrap(AudioToMIDI.commands(heard: notes, region: region, on: voice, in: store.project,
                                                             destination: .newTrack(melody), clip: melodyClip)), title: "Convert to MIDI")
        XCTAssertEqual(store.project.track(melody)?.clips.first?.notes.map(\.pitch), sung)
        XCTAssertEqual(store.project.track(voice), recorded.track(voice), "the recording stays as it was")
        let converted = store.project
        store.undo()
        XCTAssertEqual(store.project, recorded)
        store.redo()
        XCTAssertEqual(store.project, converted)

        // The performance comes in as one instrument, each finger with its own bend.
        let content = try MIDIFileImport.read(file)
        try store.perform(try MIDIFileImport.commands(for: content, fileName: "Keys", in: store.project), title: "Import")
        let keys = try XCTUnwrap(store.project.tracks.last)
        let played = try XCTUnwrap(keys.clips.first).notes
        XCTAssertEqual(keys.instrument.device, .synth)
        XCTAssertEqual(played.map(\.pitch), [60, 60])
        XCTAssertEqual(played.map(\.length).sorted(), [1_920, 3_840])
        XCTAssertEqual(played.compactMap { $0.pitchBends?.last?.semitones(own: 2) }.first ?? 0, 2, accuracy: 0.01)

        // One note is edited; the score reads the edit, the clarinet reads a tone higher than it sounds.
        var edited = try XCTUnwrap(store.project.track(melody)?.clips.first?.notes.last)
        edited.pitch = 74
        try store.perform([.updateNotes(melodyClip, [edited]), .setNotation(melody, PartNotation(transposition: -2))], title: "Edit")
        let beforeScore = store.project
        let score = try Score(store.project)
        XCTAssertEqual(score.parts.map(\.track), [melody, keys.id])
        let sounding = [Array(sung.dropLast()) + [74], [60, 60]]
        for version in [MusicXMLExport.Version.v3, .v4] {
            let read = try pitches(MusicXMLExport.data(for: score, of: store.project, version: version))
            XCTAssertEqual(read[0], sounding[0])
            XCTAssertEqual(read[1].sorted(), sounding[1])
        }
        let part = try Score(store.project, track: melody)
        XCTAssertEqual(part.bars, score.bars, "a part has the bars of the whole score")
        XCTAssertEqual(try pitches(MusicXMLExport.data(for: part, of: store.project)), [sounding[0]])
        XCTAssertEqual(store.project, beforeScore, "reading a score changes nothing")

        // Bar 17 lands on the door at frame 780 of a 25 fps film: sample 1,497,600.
        let door = FilmPoint(frame: 780, name: "Door")
        try store.perform([.setFilm(Film(points: [door]))], title: "Film")
        try store.perform(try XCTUnwrap(store.project.landingCommands(for: door)), title: "Land")
        XCTAssertEqual(store.project.tick(of: door), 16 * bar)
        XCTAssertEqual(store.project.tempoMap.seconds(at: 16 * bar) * rate, 1_497_600, accuracy: 1e-3)
        XCTAssertTrue(EDLExport.text(for: store.project, title: "Cue", rate: .fps25).contains("01:00:31:05 YELLOW Door"))
        XCTAssertEqual(try pitches(MusicXMLExport.data(for: Score(store.project), of: store.project))[0], sounding[0],
                       "the tempo moves the picture, not the notes")

        // Saved and opened again it is the same song, and what was played is untouched.
        let opened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
        XCTAssertEqual(opened, store.project)
        XCTAssertEqual(opened.mediaFile(media.id), media)
        XCTAssertEqual(opened.track(keys.id)?.clips.first?.notes, played, "the score never writes back into the performance")
        XCTAssertEqual(samples, recording(sung))
        XCTAssertEqual(file, performance())
        while store.canUndo { store.undo() }
        XCTAssertEqual(store.project.tracks, [])
    }
}
