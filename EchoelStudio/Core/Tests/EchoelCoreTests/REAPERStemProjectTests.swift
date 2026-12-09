import Foundation
import XCTest
@testable import EchoelCore

final class REAPERStemProjectTests: XCTestCase {
    func testRulersAudioAndGuidePreserveTheArrangement() throws {
        let q = MusicalTime.ticksPerQuarter
        let track = TrackID(), clip = ClipID()
        var project = Project(name: "Handoff", tempo: 150)
        let commands: [Command] = [
            .addTrack(id: track, name: "Keys", kind: .instrument, index: nil, midiFileChannel: 6),
            .createClip(track: track, id: clip, name: "Take", length: 8*q),
            .addNotes(clip, [Note(pitch: 72, velocity: 100, start: q/2, length: q)]),
            .setControls(clip, [ControlChange(kind: .controller(number: 74), start: 2*q, value: 99),
                                ControlChange(kind: .pitchBend, start: 3*q, value: 12001)]),
            .placeClip(track: track, id: PlacementID(), clip: clip, start: 2*q),
            .setTempoChange(at: 6*q, bpm: 100),
            .setTimeSignatureChange(at: 4*q, TimeSignature(3, 4)),
            .addMarker(at: 6*q, name: "Song \"cue\"")
        ]
        for command in commands { try command.apply(to: &project) }
        let rpp = REAPERStemProject.text(for: project, stemFiles: [(track, "01 Keys.wav")],
                                         frameCount: 288_000, sampleRate: 48_000)
        let lines = rpp.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertEqual(lines.filter { $0 == "<TRACK" }.count, 2)
        XCTAssertEqual(lines.filter { $0 == "MUTESOLO 1 0 0" }.count, 1)
        XCTAssertTrue(lines.contains("FILE \"01 Keys.wav\""))
        XCTAssertEqual(lines.filter { $0 == "POSITION 0" }.count, 2)
        XCTAssertTrue(lines.contains("LENGTH 6.0"))
        let marker = try XCTUnwrap(lines.first { $0.hasPrefix("MARKER ") })
        XCTAssertTrue(marker.hasSuffix("'Song \"cue\"' 0"))
        XCTAssertEqual(try XCTUnwrap(Double(marker.split(separator: " ")[2])), 2.4, accuracy: 1e-9)
        let points = lines.filter { $0.hasPrefix("PT ") }.map { $0.split(separator: " ") }
        XCTAssertEqual(points.count, 3)
        XCTAssertEqual(try XCTUnwrap(Double(points[1][1])), 1.6, accuracy: 1e-9)
        XCTAssertEqual(Array(points[1].suffix(3)), ["262147", "0", "1"])
        XCTAssertEqual(try XCTUnwrap(Double(points[2][1])), 2.4, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(Double(points[2][2])), 100)
        var tick = 0
        var events = [Int: [String]]()
        for event in lines where event.hasPrefix("E ") {
            let fields = event.split(separator: " ")
            tick += try XCTUnwrap(Int(fields[1]))
            events[tick, default: []].append(fields.dropFirst(2).joined(separator: " "))
        }
        XCTAssertEqual(events[Int(2*q+q/2)], ["96 48 64"])
        XCTAssertEqual(events[Int(3*q+q/2)], ["86 48 40"])
        XCTAssertEqual(events[Int(4*q)], ["b6 4a 63"])
        XCTAssertEqual(events[Int(5*q)], ["e6 61 5d"])
    }

    func testRampBeatDistancesAndOneTickIntervals() throws {
        let q = MusicalTime.ticksPerQuarter
        let track = TrackID(), clip = ClipID()
        var project = Project(name: "Ramp", tempo: 72)
        let commands: [Command] = [
            .addTrack(id: track, name: "Keys", kind: .instrument, index: nil),
            .createClip(track: track, id: clip, name: "Pickup", length: 8*q),
            .addNotes(clip, [Note(pitch: 61, velocity: 100, start: 315, length: 1)]),
            .placeClip(track: track, id: PlacementID(), clip: clip, start: 0),
            .setTempoChange(at: 4*q, bpm: 139), .setTempoCurve(at: 4*q, curve: .linear),
            .addMarker(at: 319, name: "Guard\n>\n<TRACK")
        ]
        for command in commands { try command.apply(to: &project) }
        let rpp = REAPERStemProject.text(for: project, stemFiles: [], frameCount: 240_000, sampleRate: 48_000)
        let lines = rpp.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertEqual(lines.filter { $0 == "<TRACK" }.count, 1)
        let tempo = try lines.filter { $0.hasPrefix("PT ") }.map { line -> (Double, Double) in
            let columns = line.split(separator: " ")
            return (try XCTUnwrap(Double(columns[1])), try XCTUnwrap(Double(columns[2])))
        }
        var quarter = 0.0
        for (point, next) in zip(tempo, tempo.dropFirst()) {
            quarter += (next.0 - point.0) * point.1 / 60
            XCTAssertEqual(quarter * Double(q), project.tempoMap.position(atSeconds: next.0), accuracy: 1e-8)
        }
        for tick: Tick in [315, 316, 319] {
            XCTAssertTrue(tempo.contains { abs($0.0 - project.tempoMap.seconds(at: tick)) < 1e-12 })
        }
    }
}
