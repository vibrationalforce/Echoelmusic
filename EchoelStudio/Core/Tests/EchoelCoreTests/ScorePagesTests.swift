import XCTest
@testable import EchoelCore

/// The printed page holds every note of the score once, inside its margins, whatever is played.
final class ScorePagesTests: XCTestCase {
    private func track(_ name: String, _ notes: [Note], bars: Tick, device: InstrumentDevice = .synth) -> Track {
        let clip = Clip(name: name, length: bars * 3840, notes: notes)
        var track = Track(name: name, kind: .instrument, clips: [clip], placements: [Placement(clip: clip.id, start: 0)])
        track.instrument.device = device
        return track
    }

    /// Seeded lines in every length and place, so chords, seconds, ties, triplets and voices all occur.
    private func busy(parts: Int, bars: Tick, seed start: UInt64 = 3) -> Project {
        var seed = start
        func random(_ range: Range<Int>) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + Int((seed >> 33) % UInt64(range.count))
        }
        let tracks = (0..<parts).map { part in
            track("Part \(part + 1)", (0..<Int(bars) * 7).map { _ in
                let step = [120, 160, 240, 320, 480, 960][random(0..<6)]
                return Note(pitch: random(36..<96), start: Tick(random(0..<Int(bars) * 3840 / step) * step), length: Tick(random(1..<5) * step))
            }, bars: bars, device: part % 4 == 3 ? .drums : .synth)
        }
        return Project(name: "Busy", tracks: tracks, context: MusicalContext(root: 9, scale: .major),
                       timeSignatureChanges: [TimeSignatureChange(tick: 3840, signature: TimeSignature(3, 4)), TimeSignatureChange(tick: 6720, signature: TimeSignature(7, 8))],
                       markers: [Marker(tick: 0, name: "Intro"), Marker(tick: 3900, name: "A long name for a part of the song")])
    }

    private func check(_ pages: ScorePages, _ score: Score, file: StaticString = #filePath, line: UInt = #line) {
        let systems = pages.pages.flatMap(\.systems)
        XCTAssertEqual(systems.flatMap { Array($0.bars) }, Array(score.bars.indices), "every bar once, in order", file: file, line: line)
        let heads = score.parts.reduce(0) { $0 + $1.staves.reduce(0) { $0 + $1.bars.reduce(0) { $0 + $1.reduce(0) { $0 + $1.items.reduce(0) { $0 + $1.heads.count } } } } }
        XCTAssertEqual(pages.pages.reduce(0) { $0 + $1.heads.count }, heads, "every head once", file: file, line: line)
        let layout = pages.layout
        for page in pages.pages {
            let points = page.shapes.flatMap { $0.elements.flatMap(\.points) }
            XCTAssertTrue(points.allSatisfy { $0.x.isFinite && $0.y.isFinite }, file: file, line: line)
            XCTAssertGreaterThanOrEqual(points.map(\.x).min() ?? 0, 0, file: file, line: line)
            XCTAssertLessThanOrEqual(points.map(\.x).max() ?? 0, layout.width, file: file, line: line)
            XCTAssertGreaterThanOrEqual(points.map(\.y).min() ?? 0, layout.margin - 1, file: file, line: line)
            XCTAssertLessThanOrEqual(points.map(\.y).max() ?? 0, layout.height - layout.margin + 1, file: file, line: line)
            for system in page.systems {
                XCTAssertTrue(zip(system.columns, system.columns.dropFirst()).allSatisfy { $0.tick <= $1.tick && $0.x <= $1.x }, file: file, line: line)
            }
            for spot in page.heads {
                XCTAssertTrue(page.systems.contains { $0.top <= spot.y && spot.y <= $0.bottom && $0.x(at: spot.tick) != nil }, file: file, line: line)
            }
        }
    }

    func testEveryNoteIsOnThePageOnce() throws {
        for (parts, bars) in [(1, 1), (1, 40), (3, 12), (12, 8)] {
            for seed in 1...4 {
                let project = busy(parts: parts, bars: Tick(bars), seed: UInt64(seed))
                let score = try Score(project)
                check(try ScorePages(score, of: project), score)
                check(try ScorePages(score, of: project, layout: .init(width: 390, height: 700, margin: 16, staffSpace: 7)), score)
            }
        }
    }

    func testALargeScoreShrinksUntilALineFitsThePage() throws {
        let project = busy(parts: 28, bars: 3)
        let score = try Score(project)
        let pages = try ScorePages(score, of: project)
        XCTAssertLessThan(pages.staffSpace, 5)
        check(pages, score)
        XCTAssertEqual(try ScorePages(score, of: project, layout: .init(width: .nan, height: 10)).layout, .a4)
    }

    func testAPartIsPrintedAloneWithItsName() throws {
        let project = busy(parts: 2, bars: 4)
        let score = try Score(project, track: project.tracks[1].id)
        let pages = try ScorePages(score, of: project)
        XCTAssertEqual(Set(pages.pages.flatMap(\.heads).map(\.track)), [project.tracks[1].id])
        XCTAssertTrue(pages.pages[0].labels.contains { $0.text == "Part 2" })
        XCTAssertTrue(pages.pages[0].labels.contains { $0.text == "= 120" })
        XCTAssertTrue(pages.pages[0].labels.contains { $0.text == "Intro" })
    }

    /// C4 stands on the first ledger line under a treble staff; a step up is half a staff space.
    func testHeadsStandOnTheirLines() throws {
        let project = Project(name: "Steps", tracks: [track("Line", [Note(pitch: 60, start: 0, length: 960), Note(pitch: 62, start: 960, length: 960), Note(pitch: 77, start: 1920, length: 960)], bars: 1)],
                              context: MusicalContext(root: 0, scale: .major))
        let pages = try ScorePages(Score(project), of: project)
        let ys = pages.pages[0].heads.map(\.y)
        XCTAssertEqual(ys[0] - ys[1], 2.5, accuracy: 1e-9)
        XCTAssertEqual(ys[0] - ys[2], 25, accuracy: 1e-9)
        let staff = pages.pages[0].shapes.compactMap { shape -> Double? in
            guard shape.lineWidth != nil, shape.elements.count == 2, let a = shape.elements[0].points.first, let b = shape.elements[1].points.first, a.y == b.y, b.x - a.x > 60 else { return nil }
            return a.y
        }.sorted()
        XCTAssertEqual(staff.count, 5)
        XCTAssertEqual(ys[2], staff[0], accuracy: 1e-9)
    }
}
