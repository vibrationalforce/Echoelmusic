import XCTest
#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import EchoelCore

/// The MusicXML file, read back by a reader of its own that knows nothing of `Score`: it follows
/// divisions, durations, backups, chords, ties and transposition as a notation program does.
final class MusicXMLExportTests: XCTestCase {
    private struct Heard: Hashable { let part: String, start: Int, length: Int, pitch: Int }

    private final class Element {
        let name: String, attributes: [String: String]
        var text = "", children: [Element] = []
        init(_ name: String, _ attributes: [String: String]) { self.name = name; self.attributes = attributes }
        func all(_ name: String) -> [Element] { children.filter { $0.name == name } }
        func first(_ path: String...) -> Element? { path.reduce(self as Element?) { $0?.all($1).first } }
        func deep(_ name: String) -> [Element] { children.flatMap { ($0.name == name ? [$0] : []) + $0.deep(name) } }
        var number: Int { Int(text) ?? .min }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var stack = [Element("", [:])]
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            let element = Element(name, attributes)
            stack.last?.children.append(element)
            stack.append(element)
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { stack.removeLast() }
        func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
    }

    private func read(_ data: Data) throws -> Element {
        let reader = Reader(), parser = XMLParser(data: data)
        parser.delegate = reader
        XCTAssertTrue(parser.parse(), "\(String(describing: parser.parserError))")
        return try XCTUnwrap(reader.stack[0].children.first)
    }

    /// What a program would play: every struck note in 960ths of a quarter, ties joined, at sounding pitch.
    private func heard(_ root: Element) -> [Heard] {
        var result: [Heard] = []
        for part in root.all("part") {
            let id = part.attributes["id"] ?? ""
            var divisions = 1, transpose = 0, barStart = 0
            var held: [String: (start: Int, end: Int, pitch: Int)] = [:]
            for measure in part.all("measure") {
                var at = 0, last = 0, longest = 0
                for element in measure.children {
                    switch element.name {
                    case "attributes":
                        if let value = element.first("divisions") { divisions = value.number }
                        if let value = element.first("transpose") {
                            transpose = (value.first("chromatic")?.number ?? 0) + 12 * (value.first("octave-change")?.number ?? 0)
                        }
                    case "backup": at -= element.first("duration")?.number ?? 0
                    case "forward": at += element.first("duration")?.number ?? 0
                    case "note":
                        let duration = element.first("duration")?.number ?? 0
                        let start = element.first("chord") == nil ? at : last
                        if element.first("chord") == nil { last = at; at += duration }
                        longest = max(longest, at)
                        var pitch: Int?
                        if let written = element.first("pitch"), let step = written.first("step")?.text, let octave = written.first("octave")?.number {
                            let natural = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][step] ?? 0
                            pitch = 12 * (octave + 1) + natural + (written.first("alter")?.number ?? 0) + transpose
                        } else if element.first("unpitched") != nil {
                            let sound = element.first("instrument")?.attributes["id"]
                            pitch = root.deep("midi-instrument").first { $0.attributes["id"] == sound }?.first("midi-unpitched").map { $0.number - 1 }
                        }
                        guard let pitch else { continue }
                        let ties = element.all("tie").compactMap { $0.attributes["type"] }
                        XCTAssertEqual(ties, element.first("notations")?.all("tied").compactMap { $0.attributes["type"] } ?? [])
                        let key = "\(element.first("voice")?.text ?? "") \(pitch)"
                        let begin = barStart + start, end = begin + duration
                        if ties.contains("stop") {
                            guard let open = held[key], open.end == begin else { XCTFail("a tie from nowhere"); continue }
                            held[key] = (open.start, end, pitch)
                        } else {
                            XCTAssertNil(held[key])
                            held[key] = (begin, end, pitch)
                        }
                        if !ties.contains("start"), let done = held.removeValue(forKey: key) {
                            result.append(Heard(part: id, start: done.start * 960 / divisions, length: (done.end - done.start) * 960 / divisions, pitch: done.pitch))
                        }
                    default: break
                    }
                }
                barStart += longest
            }
            XCTAssertTrue(held.isEmpty, "a tie that never ends")
        }
        return result.sorted { ($0.part, $0.start, $0.pitch, $0.length) < ($1.part, $1.start, $1.pitch, $1.length) }
    }

    private func track(_ name: String, _ notes: [Note], length: Tick, device: InstrumentDevice = .synth) -> Track {
        let clip = Clip(name: name, length: length, notes: notes)
        var track = Track(name: name, kind: .instrument, clips: [clip], placements: [Placement(clip: clip.id, start: 0)])
        track.instrument.device = device
        return track
    }

    /// Clarinet, piano and drums over 4/4 → 3/4 → 6/8, triplets, syncopation, unison, ties and a ramp.
    private func suite() -> Project {
        func n(_ pitch: Int, _ start: Tick, _ length: Tick, _ velocity: Int = 90) -> Note { Note(pitch: pitch, velocity: velocity, start: start, length: length) }
        let melody = [n(60, 0, 320), n(62, 320, 320), n(64, 640, 320), n(61, 960, 960), n(70, 2880, 1920), n(63, 4800, 480), n(66, 5760, 1920, 127), n(67, 7680, 720)]
        let piano = [n(36, 0, 3840), n(48, 0, 3840), n(76, 480, 960), n(79, 480, 960), n(76, 1920, 1920), n(76, 1920, 480), n(41, 3840, 5760), n(84, 6720, 1440)]
        let drums = (0..<16).map { n(42, Tick($0) * 480, 40) } + [n(36, 0, 40), n(38, 960, 40), n(36, 1920, 40), n(38, 2880, 40), n(49, 3840, 40)]
        var project = Project(name: "Suite <&> \"Eins\"", tempo: 119.88, tempoChanges: [TempoChange(tick: 3840, bpm: 90, curve: .linear), TempoChange(tick: 6720, bpm: 120)],
                              tracks: [track("Clarinet & Co", melody, length: 9600), track("Piano", piano, length: 9600), track("Kit", drums, length: 9600, device: .drums)],
                              context: MusicalContext(root: 3, scale: .major, swing: 0.5),
                              timeSignatureChanges: [TimeSignatureChange(tick: 3840, signature: TimeSignature(3, 4)), TimeSignatureChange(tick: 6720, signature: TimeSignature(6, 8))],
                              markers: [Marker(tick: 0, name: "Intro"), Marker(tick: 4900, name: "Tür")])
        project.tracks[1].mixer.pan = -1
        return project
    }

    func testEveryNoteSoundsWhereTheSongPlaysIt() throws {
        var project = suite()
        for version in MusicXMLExport.Version.allCases {
            for transposition in [0, -2, -14, 3, 12] {
                try Command.setNotation(project.tracks[0].id, PartNotation(transposition: transposition)).apply(to: &project)
                let score = try Score(project)
                let root = try read(MusicXMLExport.data(for: score, of: project, version: version))
                XCTAssertEqual(root.attributes["version"], version.rawValue)
                let heard = heard(root)
                for (index, track) in project.tracks.enumerated() {
                    let notes = track.clips[0].notes
                    let own = heard.filter { $0.part == "P\(index + 1)" }
                    if track.instrument.device == .drums {
                        XCTAssertEqual(own.map { [$0.start, $0.pitch] }, notes.map { [Int($0.start), $0.pitch] }.sorted { ($0[0], $0[1]) < ($1[0], $1[1]) })
                    } else {
                        XCTAssertEqual(own.map { [$0.start, $0.pitch, $0.length] },
                                       notes.map { [Int($0.start), $0.pitch, Int($0.length)] }.sorted { ($0[0], $0[1], $0[2]) < ($1[0], $1[1], $1[2]) }, "transposed \(transposition)")
                    }
                }
            }
        }
    }

    func testEveryMeasureOfEveryVoiceIsFull() throws {
        let project = suite()
        let root = try read(MusicXMLExport.data(for: Score(project), of: project))
        for part in root.all("part") {
            XCTAssertEqual(part.all("measure").map { $0.first("attributes", "time") != nil }, [true, true, true])
            for (measure, length) in zip(part.all("measure"), [3840, 2880, 2880]) {
                let voices = Dictionary(grouping: measure.all("note").filter { $0.first("chord") == nil }) { $0.first("voice")?.text ?? "" }
                for (voice, notes) in voices { XCTAssertEqual(notes.reduce(0) { $0 + ($1.first("duration")?.number ?? 0) }, length, "voice \(voice)") }
                XCTAssertEqual(measure.all("backup").count, voices.count - 1)
            }
        }
    }

    func testAWrittenD4SoundsC4OnABFlatClarinet() throws {
        var project = suite()
        project.tracks = [track("Clarinet", [Note(pitch: 60, start: 0, length: 960)], length: 3840)]
        project.context = MusicalContext(root: 0, scale: .major)
        try Command.setNotation(project.tracks[0].id, PartNotation(transposition: -2)).apply(to: &project)
        let root = try read(MusicXMLExport.data(for: Score(project), of: project))
        let note = try XCTUnwrap(root.deep("note").first)
        XCTAssertEqual(note.first("pitch", "step")?.text, "D")
        XCTAssertEqual(note.first("pitch", "octave")?.text, "4")
        XCTAssertNil(note.first("pitch", "alter"))
        XCTAssertEqual(root.deep("transpose").first?.children.map { [$0.name, $0.text] }, [["diatonic", "-1"], ["chromatic", "-2"]])
        XCTAssertEqual(root.deep("fifths").map(\.text), ["2"])
        XCTAssertEqual(heard(root).map(\.pitch), [60])
    }

    /// ADM counts degrees to the left and MusicXML to the right; up is up in both.
    func testNinetyDegreesLeftIsMinusNinetyInTheFile() throws {
        var project = suite()
        project.tracks[0].spatialObject = SpatialObject(number: 1, position: SpatialPosition(azimuth: 90, elevation: 30, distance: 1))
        let midi = try read(MusicXMLExport.data(for: Score(project), of: project)).deep("midi-instrument")
        XCTAssertEqual([midi[0].first("pan")?.text, midi[0].first("elevation")?.text], ["-90", "30"])
        // The stereo pan at full left is the same place; a centred part stands straight ahead.
        XCTAssertEqual([midi[1].first("pan")?.text, midi[2].first("pan")?.text], ["-90", "0"])
    }

    func testTempoMarkersAndSwing() throws {
        let project = suite()
        let score = try Score(project)
        let root = try read(MusicXMLExport.data(for: score, of: project))
        XCTAssertEqual(root.deep("per-minute").map(\.text), ["119.88", "90", "120"])
        XCTAssertEqual(root.deep("rehearsal").map(\.text), ["Intro", "Tür"])
        let door = try XCTUnwrap(root.deep("direction").first { !$0.deep("rehearsal").isEmpty && $0.first("offset") != nil })
        XCTAssertEqual(door.first("offset")?.text, "1060")
        XCTAssertEqual(root.deep("swing").first?.children.map(\.text), ["58", "42", "16th"])
        XCTAssertTrue(MusicXMLExport.leftOut(of: score, in: project).isEmpty)
        let old = try read(MusicXMLExport.data(for: score, of: project, version: .v3))
        XCTAssertTrue(old.deep("swing").isEmpty)
        XCTAssertEqual(MusicXMLExport.leftOut(of: score, in: project, version: .v3).count, 1)
        // The ramp's steps last as long as the ramp: the bar from 3840 to 6720 takes the song's own time.
        var tempos: [(tick: Int, bpm: Double)] = []
        for sound in root.all("part")[0].all("measure")[1].deep("sound") {
            guard let bpm = sound.attributes["tempo"].flatMap(Double.init) else { continue }
            tempos.append((sound.first("offset")?.number ?? 0, bpm))
        }
        var seconds = 0.0
        for (index, step) in tempos.enumerated() {
            let next = index + 1 < tempos.count ? tempos[index + 1].tick : 2880
            seconds += Double(next - step.tick) / 960 * 60 / step.bpm
        }
        XCTAssertEqual(seconds, project.tempoMap.seconds(at: 6720) - project.tempoMap.seconds(at: 3840), accuracy: 1e-6)
    }

    func testWhatTheFileCannotHoldIsSaid() throws {
        var project = suite()
        project.tracks[0].clips[0].notes[0].pitchBends = [Note.PitchBend(offset: 0, value: 0x9000_0000)]
        project.tracks[1].clips[0].controls = [ControlChange(kind: .controller(number: 64), start: 0, value: 127)]
        project.markers.append(Marker(tick: 38_400, name: "After"))
        let lines = MusicXMLExport.leftOut(of: try Score(project), in: project)
        XCTAssertEqual(lines.count, 3, "\(lines)")
        XCTAssertTrue(lines[0].hasPrefix("One note is written without its own pitch bend"))
    }

    func testTripletsCarryTheirBracketAndTimes() throws {
        let project = suite()
        let first = try read(MusicXMLExport.data(for: Score(project), of: project)).all("part")[0].all("measure")[0].all("note").prefix(3)
        XCTAssertEqual(first.map { $0.first("duration")?.text }, ["320", "320", "320"])
        XCTAssertEqual(first.map { $0.first("type")?.text }, ["eighth", "eighth", "eighth"])
        XCTAssertEqual(first.map { $0.first("time-modification")?.children.map(\.text) }, Array(repeating: ["3", "2", "eighth"], count: 3))
        XCTAssertEqual(first.map { $0.deep("tuplet").compactMap { $0.attributes["type"] } }, [["start"], [], ["stop"]])
    }
}
