import Foundation
import XCTest
@testable import EchoelCore

final class StageMonitorTests: XCTestCase {
    func testGuestFollowsThePlayedMeterWithoutChangingTheSongOrTheWireFormat() throws {
        let session = UUID(), song = Project(tempo: 120)
        let downbeat = 4 * MusicalTime.ticksPerQuarter
        let local = StageMonitorSnapshot(session: session, sequence: 1, project: song,
                                         tick: downbeat, bpm: 120, playing: true)
        let guest = StageMonitorSnapshot(session: session, sequence: 2, project: song,
                                         tick: downbeat, bpm: 137, playing: true,
                                         playedMeter: MeterMap(signature: TimeSignature(3, 4)))
        XCTAssertEqual([local.bar, local.beat], [2, 1])
        XCTAssertEqual([guest.bar, guest.beat], [2, 2])
        XCTAssertEqual(guest.version, local.version)
        let data = try JSONEncoder().encode(guest)
        XCTAssertEqual(try JSONDecoder().decode(StageMonitorSnapshot.self, from: data), guest)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("playedMeter"))
    }

    func testStageShowsTheCurrentSongAndRejectsStaleCallbacksAcrossReconnects() throws {
        let session = UUID(), secondSession = UUID(), link = UUID(), nextLink = UUID()
        let song = Project(name: "Stage reference", tempo: 137)
        func state(_ epoch: UUID, _ seq: UInt64, _ playing: Bool) -> StageMonitorSnapshot {
            StageMonitorSnapshot(session: epoch, sequence: seq, project: song, tick: 5 * MusicalTime.ticksPerQuarter,
                                 bpm: 137, playing: playing)
        }
        var feed = StageMonitorFeed()
        let bytes = try JSONEncoder().encode(state(session, 2, true))
        let decoded = try JSONDecoder().decode(StageMonitorSnapshot.self, from: bytes)
        XCTAssertFalse(feed.receive(decoded, on: link))
        feed.connect(link)
        XCTAssertTrue(feed.receive(decoded, on: link))
        XCTAssertEqual(feed.snapshot?.title, "Stage reference")
        XCTAssertEqual(feed.snapshot?.bar, 2)
        XCTAssertEqual(feed.snapshot?.beat, 2)
        XCTAssertEqual(feed.snapshot?.bpm, 137)
        XCTAssertFalse(feed.receive(state(session, 1, false), on: link))
        XCTAssertFalse(feed.receive(state(secondSession, 3, false), on: link))
        XCTAssertEqual(feed.snapshot?.playing, true)
        let oldFilm = try XCTUnwrap(StageMovieTransfer(session: session, sequence: 3, bytes: 100))
        XCTAssertFalse(feed.receive(oldFilm, actualBytes: 99, on: link))
        XCTAssertTrue(feed.receive(oldFilm, actualBytes: 100, on: link))
        XCTAssertFalse(feed.receive(oldFilm, actualBytes: 100, on: link))
        XCTAssertTrue(feed.disconnect(link))
        XCTAssertNil(feed.snapshot)
        feed.connect(nextLink)
        XCTAssertFalse(feed.receive(state(session, 4, true), on: link))
        XCTAssertTrue(feed.receive(state(secondSession, 1, false), on: nextLink))
        XCTAssertFalse(feed.disconnect(link))
        XCTAssertFalse(feed.receive(oldFilm, actualBytes: 100, on: nextLink))
        XCTAssertEqual(feed.snapshot?.playing, false)
    }

    func testTransferNamesAreBoundedAndCannotChooseAPath() throws {
        let file = try XCTUnwrap(StageMovieTransfer(session: UUID(), sequence: 4, bytes: 4096))
        XCTAssertEqual(file, StageMovieTransfer(name: file.name))
        XCTAssertNil(StageMovieTransfer(name: "../" + file.name))
        XCTAssertNil(StageMovieTransfer(session: UUID(), sequence: 0, bytes: 1))
        XCTAssertNil(StageMovieTransfer(session: UUID(), sequence: 1, bytes: StageMovieTransfer.maximumBytes + 1))
    }

    func testMP4RequiresSelfContainedTrackDataAndRejectsRenamedPlaylists() throws {
        func word(_ n: Int) -> Data {
            var value = UInt32(n).bigEndian
            return withUnsafeBytes(of: &value) { Data($0) }
        }
        func box(_ name: String, _ value: Data) -> Data { word(value.count + 8) + Data(name.utf8) + value }
        func movie(_ entry: Data) -> Data {
            var track = box("dref", word(0) + word(1) + entry)
            for name in ["dinf", "minf", "mdia", "trak", "moov"] { track = box(name, track) }
            return box("ftyp", Data("mp42".utf8) + word(0)) + box("mdat", Data([1])) + track
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let local = movie(box("url ", word(1)))
        try local.write(to: file)
        XCTAssertTrue(StageMovieFileFormat.accepts(file, bytes: local.count))
        XCTAssertFalse(StageMovieFileFormat.accepts(file, bytes: local.count + 1))
        for invalid in [movie(box("url ", word(0) + Data("outside.mov".utf8))),
                        movie(box("urn ", word(1))), Data("#EXTM3U".utf8), Data(local.dropLast())] {
            try invalid.write(to: file)
            XCTAssertFalse(StageMovieFileFormat.accepts(file, bytes: invalid.count))
        }
    }
}
