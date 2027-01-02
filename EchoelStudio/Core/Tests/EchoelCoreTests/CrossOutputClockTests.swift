import Foundation
import XCTest
@testable import EchoelCore

final class CrossOutputClockTests: XCTestCase {
    func testReopenedSongSharesMarkerTimeAcrossMidiAndFractionalFilmTimeline() throws {
        // Four quarters at 120 BPM + 598 quarters at 60 BPM = exactly 600 seconds.
        // At 30000/1001 fps this rounds to frame 17982, not integer-30 frame 18000.
        var project = Project(name: "Clock check", tempo: 120)
        let quarter = MusicalTime.ticksPerQuarter
        try Command.setTempoChange(at: 4 * quarter, bpm: 60).apply(to: &project)
        try Command.addMarker(at: 5 * quarter, name: "First").apply(to: &project)
        try Command.addMarker(at: 602 * quarter, name: "Ten minutes").apply(to: &project)
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(project))
        XCTAssertEqual(reopened, project)

        let data = [UInt8](MIDIFile.data(for: reopened))
        XCTAssertEqual(String(decoding: data[0..<4], as: UTF8.self), "MThd")
        XCTAssertEqual(String(decoding: data[14..<18], as: UTF8.self), "MTrk")
        let ppq = Int(data[12]) * 256 + Int(data[13])
        XCTAssertGreaterThan(ppq, 0)
        let size = data[18..<22].reduce(0) { $0 * 256 + Int($1) }
        let limit = 22 + size
        guard limit <= data.count, ppq > 0 else { return XCTFail("invalid tempo track") }
        var cursor = 22, elapsedNumerator = 0, microsPerQuarter = 500_000
        var markers: [String: Int] = [:]
        func vlq() throws -> Int {
            var value = 0
            for _ in 0..<4 {
                guard cursor < limit else { throw CocoaError(.fileReadCorruptFile) }
                let byte = data[cursor]; cursor += 1
                value = value * 128 + Int(byte & 0x7f)
                if byte < 128 { return value }
            }
            throw CocoaError(.fileReadCorruptFile)
        }
        // Decode the format-1 conductor track independently; do not query Echoel's tempo map.
        while cursor < limit {
            elapsedNumerator += try vlq() * microsPerQuarter
            guard cursor + 2 <= limit, data[cursor] == 0xff else { return XCTFail("unexpected conductor event") }
            let kind = data[cursor + 1]; cursor += 2
            let count = try vlq()
            guard cursor + count <= limit else { return XCTFail("truncated conductor event") }
            let bytes = data[cursor..<(cursor + count)]
            if kind == 0x51 {
                XCTAssertEqual(count, 3)
                microsPerQuarter = bytes.reduce(0) { $0 * 256 + Int($1) }
            }
            if kind == 0x06 { markers[String(decoding: bytes, as: UTF8.self)] = elapsedNumerator }
            cursor += count
        }
        XCTAssertEqual(markers, ["First": 3_000_000 * ppq, "Ten minutes": 600_000_000 * ppq])
        let edl = EDLExport.text(for: reopened, title: "Clock check", rate: .fps29_97, fileNames: [:])
        let timecode = edl.components(separatedBy: "\r\n").filter { $0.hasPrefix("* LOC:") }
        XCTAssertEqual(timecode, ["* LOC: 01:00:03:00 YELLOW First", "* LOC: 01:09:59:12 YELLOW Ten minutes"])
        let conversion = TimeConversion(tempoMap: PlaybackPlan(compiling: reopened).tempoMap, sampleRate: 48_000)
        XCTAssertEqual(conversion.sample(at: 5 * quarter), 144_000)
        XCTAssertEqual(conversion.sample(at: 602 * quarter), 28_800_000)
    }
}
