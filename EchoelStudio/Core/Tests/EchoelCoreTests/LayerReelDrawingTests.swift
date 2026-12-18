import Foundation
import XCTest
@testable import EchoelCore

final class LayerReelDrawingTests: XCTestCase {
    private let end: Tick = 30_720

    private func song() -> Project {
        var song = Project(tempo: 150)
        for i in 0..<4 {
            let note = Note(pitch: 40 + i, start: 0, length: end)
            let clip = Clip(name: "Private clip", length: end, notes: [note])
            song.tracks.append(Track(name: "Private track", kind: .instrument, clips: [clip],
                                     placements: [Placement(clip: clip.id, start: 0)]))
        }
        return song
    }

    func testOverviewAndSpotlightsCountBarsAcrossTempoAndMeterChanges() {
        var project = song()
        project.timeSignatureChanges = [.init(tick: 7_680, signature: TimeSignature(3, 4))]
        project.tempoChanges = [.init(tick: 13_440, bpm: 87, curve: .linear)]
        let span = Tick(0)...project.meterMap.tick(ofBar: 8)
        let drawing = LayerReelDrawing(project: project, range: span, peaks: [])
        for i in 0..<4 {
            let tick = project.meterMap.tick(ofBar: Int64(i * 2 + 1))
            let frame = drawing.frame(at: project.tempoMap.seconds(at: tick))
            XCTAssertEqual(frame.spotlight, i)
            XCTAssertFalse(frame.labels.contains { $0.text.contains("Private") })
        }
    }

    func testSoloMuteAndHalfOpenBoundariesKeepSilentNotesOutOfPicture() {
        var project = song()
        project.tracks[0].mixer.isSoloed = true
        project.tracks[0].mixer.isMuted = true
        project.tracks[1].mixer.isSoloed = true
        project.tracks[1].placements[0].start = end
        let alone = LayerReelDrawing(project: project, range: 0...end, peaks: [])
        XCTAssertEqual(alone.frame(at: 5).spotlight, 0)
        project.tracks[3].mixer.isSoloed = true
        let active = LayerReelDrawing(project: project, range: 0...end, peaks: [])
        let frame = active.frame(at: 5)
        XCTAssertEqual(frame.spotlight, 4)
        XCTAssertTrue(frame.labels.contains { $0.text.contains("04") && $0.text.contains("SYNTH") })
    }

    func testPictureIsIndependentOfRequestOrderAndChangesWithSoundAndSpace() throws {
        var project = song()
        let drawing = LayerReelDrawing(project: project, range: 0...end, peaks: [])
        let before = drawing.frame(at: 5)
        _ = drawing.frame(at: 11)
        XCTAssertEqual(before, drawing.frame(at: 5))
        let filled = LayerReelDrawing(project: project, range: 0...end, peaks: Array(repeating: 0.6, count: 384))
        XCTAssertNotEqual(before.strokes, filled.frame(at: 5).strokes)
        try Command.setSpatialPosition(track: project.tracks[0].id,
                                       position: .init(azimuth: 70, elevation: 25, distance: 0.6)).apply(to: &project)
        let panned = LayerReelDrawing(project: project, range: 0...end, peaks: [])
        XCTAssertNotEqual(before.strokes, panned.frame(at: 5).strokes)
    }

    func testFramesStayBoundedForMalformedPeaksAndTimes() throws {
        let drawing = LayerReelDrawing(project: song(), range: 0...end, peaks: [.nan, .infinity, -1, 100])
        for time in [-Double.infinity, .nan, -1, 0, 3.2, 6.4, 9.6, 12.8, .greatestFiniteMagnitude] {
            let frame = drawing.frame(at: time)
            XCTAssertNoThrow(try JSONEncoder().encode(frame))
            XCTAssertLessThan(frame.strokes.count, 512)
            for stroke in frame.strokes {
                XCTAssertTrue((0...1).contains(stroke.opacity))
                XCTAssertTrue(stroke.points.allSatisfy { (0...1080).contains($0.x) && (0...1920).contains($0.y) })
            }
        }
        XCTAssertEqual(drawing.frame(at: .nan), drawing.frame(at: 0))
    }
}
