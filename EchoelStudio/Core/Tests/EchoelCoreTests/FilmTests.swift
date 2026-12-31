import XCTest
@testable import EchoelCore

/// The picture a song is written to: its timecode, points that keep their frame, and the tempo that lands a bar line on one.
final class FilmTests: XCTestCase {
    private let bar: Tick = 3_840

    func testTimecodeCountsAsSMPTEDoes() {
        let ntsc = FilmRate(30_000, 1_001), double = FilmRate(60_000, 1_001)
        for (rate, frame, label) in [(ntsc, 1_799, "00:00:59;29"), (ntsc, 1_800, "00:01:00;02"), (ntsc, 17_981, "00:09:59;29"),
                                     (ntsc, 17_982, "00:10:00;00"), (ntsc, 107_892, "01:00:00;00"), (ntsc, 2_589_408, "00:00:00;00"),
                                     (double, 3_599, "00:00:59;59"), (double, 3_600, "00:01:00;04"), (double, 35_964, "00:10:00;00"),
                                     (double, 215_784, "01:00:00;00")] {
            XCTAssertEqual(rate.timecode(frame, dropFrame: true), label)
        }
        for rate in FilmRate.standard {
            for drops in [false, true] {
                var last = ""
                for frame in stride(from: 0, to: 130_000, by: 7) {
                    let label = rate.timecode(frame, dropFrame: drops)
                    XCTAssertNotEqual(label, last)
                    XCTAssertEqual(rate.frame(ofTimecode: label, dropFrame: drops), frame, "\(rate.title) \(label)")
                    last = label
                }
            }
        }
        // An hour of drop-frame is an hour of the clock to a tenth of a second a day.
        XCTAssertEqual(ntsc.seconds(atFrame: 107_892), 3_600, accuracy: 0.004)
        for wrong in ["00:01:00;00", "00:01:00;01", "24:00:00;00", "00:60:00;00", "00:00:00;30", "1:2:3", "00:00:00;-1", "", "a:b:c:d"] {
            XCTAssertNil(ntsc.frame(ofTimecode: wrong, dropFrame: true), wrong)
        }
        XCTAssertEqual(ntsc.frame(ofTimecode: "0:10:0:0", dropFrame: true), 17_982)
        XCTAssertEqual(FilmRate.standard.map(\.title), ["23.976 fps", "24 fps", "25 fps", "29.97 fps", "30 fps", "50 fps", "59.94 fps", "60 fps"])
    }

    /// Frame to nearest tick and back is the same frame at every rate, tempo and hour.
    func testAPointKeepsItsFrameAtEveryTempo() throws {
        for rate in FilmRate.standard {
            for tempo in [20, 59.94, 97.3, 119.88, 123.076923, 200, 400] {
                var project = Project(tempo: tempo)
                project.film = Film(rate: rate, points: [0, 1, 780, 936, 107_892, 1_000_003].map { FilmPoint(frame: $0, name: "P\($0)") })
                for point in try XCTUnwrap(project.film).points {
                    guard let tick = project.tick(of: point) else { continue }
                    XCTAssertEqual(rate.frame(nearest: project.tempoMap.seconds(at: tick)), point.frame, "\(rate.title) \(tempo)")
                }
            }
        }
    }

    func testAMarkerKeepsItsBarAndAPointItsFrame() throws {
        var project = Project(tempo: 120)
        try Command.addMarker(at: 32 * bar, name: "Theme").apply(to: &project)
        try Command.setFilm(Film(points: [FilmPoint(frame: 1_600, name: "Door")])).apply(to: &project)
        XCTAssertEqual(project.allMarkers.map(\.tick), [32 * bar, 32 * bar])
        try Command.setTempo(bpm: 100).apply(to: &project)
        XCTAssertEqual(project.markerSeconds().map(\.name), ["Door", "Theme"])
        XCTAssertEqual(project.markerSeconds()[0].seconds, 64, accuracy: 1e-3)
        XCTAssertEqual(project.markerSeconds()[1].seconds, 76.8, accuracy: 1e-9)
        // A change of meter moves neither in seconds.
        try Command.setTimeSignatureChange(at: 4 * bar, TimeSignature(3, 4)).apply(to: &project)
        XCTAssertEqual(project.markerSeconds()[0].seconds, 64, accuracy: 1e-3)
    }

    /// 64 quarters in 31.2 s are 123.0769 BPM, and bar 17 falls on sample 1,497,600 of 48 kHz.
    func testATempoLandsABarLineOnAHit() throws {
        var project = Project(tempo: 120)
        let hit = FilmPoint(frame: 780, name: "Door"), later = FilmPoint(frame: 1_253, name: "Fall")
        try Command.setFilm(Film(points: [hit, later])).apply(to: &project)
        let landing = try XCTUnwrap(project.landing(of: hit))
        XCTAssertEqual([landing.bar, landing.tick, landing.from], [16, 16 * bar, 0])
        XCTAssertEqual(landing.bpm, 64 * 60 / 31.2, accuracy: 1e-9)
        for command in try XCTUnwrap(project.landingCommands(for: hit)) { try command.apply(to: &project) }
        XCTAssertEqual(project.tempoMap.seconds(at: 16 * bar) * 48_000, 1_497_600, accuracy: 1e-3)
        XCTAssertEqual(project.tick(of: hit), 16 * bar)

        // The next hit gets its tempo from the first on, so the first stays where it is.
        for command in try XCTUnwrap(project.landingCommands(for: later)) { try command.apply(to: &project) }
        XCTAssertEqual(project.tick(of: hit), 16 * bar)
        let line = try XCTUnwrap(project.tick(of: later))
        XCTAssertEqual(line % bar, 0)
        XCTAssertEqual(project.tempoMap.seconds(at: line), 1_253.0 / 25, accuracy: 1e-9)
        XCTAssertEqual(project.tempoChanges.map(\.tick), [16 * bar])

        try Command.setTempoCurve(at: 16 * bar, curve: .linear).apply(to: &project)
        XCTAssertNil(project.landing(of: later), "a ramp has no one tempo to set")
        XCTAssertNil(Project(tempo: 120).landing(of: hit), "no picture, no landing")
    }

    /// Two shots that touch and a subtitle stay on the clock through a landing, a note stays on its bar; one undo takes it back.
    @MainActor func testThePictureStaysWhereItIsWhenTheTempoLandsAHit() throws {
        let file = MediaFile(name: "A", path: "Media/a.mov", frameCount: 4_800_000, sampleRate: 48_000, kind: .video)
        let start = Tick(20 * 1_920)
        var song = Project(tempo: 120, tracks: [Track(name: "Film", kind: .video, regions: [
            AudioRegion(media: file.id, start: start, length: 480_000), AudioRegion(media: file.id, start: start + 10 * 1_920, offset: 480_000, length: 480_000),
        ])], media: [file])
        song.subtitles = [SubtitleCue(start: start, end: start + 1_920, text: "Hello"), SubtitleCue(start: start + 1_920, end: start + 3_840, text: "There")]
        song.film = Film(points: [FilmPoint(frame: 1_111, name: "Door")])
        song.markers = [Marker(tick: 10 * bar, name: "Theme")]
        let store = ProjectStore(project: song)
        let commands = try XCTUnwrap(song.landingCommands(for: FilmPoint(frame: 1_111, name: "Door")))
        try store.perform(commands, title: "Land Bar on Hit")
        let after = store.project, map = after.tempoMap
        XCTAssertNotEqual(after.tempo, 120)
        let cuts = VideoPlan.program(of: after)
        XCTAssertEqual(cuts.count, 2)
        XCTAssertEqual(cuts[0].songSeconds, 20, accuracy: 1e-3)
        XCTAssertEqual(cuts[1].songSeconds, 30, accuracy: 1e-3)
        XCTAssertLessThanOrEqual(cuts[1].songSeconds, cuts[0].songEnd + 1 / 48_000)
        for (cue, seconds) in zip(after.subtitles, [20.0, 21, 22]) { XCTAssertEqual(map.seconds(at: cue.start), seconds, accuracy: 1e-3) }
        XCTAssertEqual(after.markers.map(\.tick), [10 * bar])
        store.undo()
        XCTAssertEqual(store.project, song)
        store.redo()
        XCTAssertEqual(store.project, after)
    }

    /// 780 lands on bar 17 after 1253 already stands on its bar line: both stand, and what follows keeps its clock.
    func testAnEarlierHitLeavesALaterOneOnItsLine() throws {
        var project = Project(tempo: 120)
        let hit = FilmPoint(frame: 780, name: "Door"), later = FilmPoint(frame: 1_253, name: "Fall")
        project.film = Film(points: [hit, later])
        for command in try XCTUnwrap(project.landingCommands(for: later)) { try command.apply(to: &project) }
        let line = try XCTUnwrap(project.tick(of: later)), after = project.tempoMap.seconds(at: line + 40 * bar)
        for command in try XCTUnwrap(project.landingCommands(for: hit)) { try command.apply(to: &project) }
        let map = project.tempoMap
        XCTAssertEqual(try XCTUnwrap(project.tick(of: hit)) % bar, 0)
        XCTAssertEqual(project.tick(of: later), line)
        XCTAssertEqual(line % bar, 0)
        XCTAssertEqual(map.seconds(at: line), 1_253.0 / 25, accuracy: 1e-6)
        XCTAssertEqual(map.seconds(at: line + 40 * bar), after, accuracy: 1e-6)

        // Moved by a frame and landed again, the first one still leaves the second alone.
        let nudged = FilmPoint(frame: 781, name: "Door")
        try Command.setFilm(Film(points: [nudged, later])).apply(to: &project)
        for command in try XCTUnwrap(project.landingCommands(for: nudged)) { try command.apply(to: &project) }
        XCTAssertEqual(project.tempoMap.seconds(at: line), 1_253.0 / 25, accuracy: 1e-6)
        XCTAssertEqual(project.tick(of: later), line)
    }

    func testALandingSaysWhichHitItTakesOffItsLine() throws {
        var project = Project(tempo: 120)
        let near = FilmPoint(frame: 1_245, name: "Glass"), later = FilmPoint(frame: 1_253, name: "Fall"), early = FilmPoint(frame: 780, name: "Door")
        project.film = Film(points: [early, near, later])
        XCTAssertNil(project.landing(of: near)?.releases, "nothing stands on a line yet")
        for command in try XCTUnwrap(project.landingCommands(for: later)) { try command.apply(to: &project) }
        XCTAssertEqual(project.landing(of: near)?.releases, later)
        XCTAssertNil(project.landing(of: early)?.releases)
        XCTAssertNil(project.landing(of: later)?.releases)
    }

    func testDropFrameKeepsAStartItHasNoLabelFor() {
        let ntsc = FilmRate(30_000, 1_001), double = FilmRate(60_000, 1_001)
        for (rate, label, kept) in [(ntsc, "09:59:00:00", "09:59:00;02"), (ntsc, "10:01:00:01", "10:01:00;02"), (double, "00:59:00:03", "00:59:00;04"),
                                    (ntsc, "10:10:00:00", "10:10:00;00"), (ntsc, "09:59:00:05", "09:59:00;05")] {
            let film = Film(rate: rate, start: rate.frame(ofTimecode: label, dropFrame: false))
            XCTAssertEqual(film.counted(at: rate, dropFrame: true).timecode(ofFrame: 0), kept)
        }
    }

    /// Every export with a place for a named position names the points too.
    func testTheScoreAndTheStemProjectNameThePoints() throws {
        let clip = Clip(name: "Line", length: 8 * bar, notes: [Note(pitch: 60, start: 0, length: 8 * bar)])
        var project = Project(tempo: 120, tracks: [Track(name: "Line", kind: .instrument, clips: [clip], placements: [Placement(clip: clip.id, start: 0)])],
                              markers: [Marker(tick: 0, name: "Theme")])
        project.film = Film(points: [FilmPoint(frame: 100, name: "Door")])
        let score = try Score(project)
        XCTAssertTrue(try String(decoding: MusicXMLExport.data(for: score, of: project), as: UTF8.self).contains(">Door</rehearsal>"))
        XCTAssertTrue(try ScorePages(score, of: project, layout: .a4).pages.flatMap(\.labels).contains { $0.text == "Door" })
        XCTAssertTrue(try REAPERStemProject.text(for: project, stemFiles: [], frameCount: 48_000, sampleRate: 48_000).contains("MARKER 2 4.0 \"Door\" 0"))
        project.film?.points[0].frame = 5_000
        XCTAssertEqual(MusicXMLExport.leftOut(of: try Score(project), in: project), ["One marker after the last note is not written."])
    }

    func testAMarkerLocksToTheFrameItStandsOn() throws {
        var project = Project(tempo: 120)
        try Command.addMarker(at: 5 * bar, name: "Door").apply(to: &project)
        XCTAssertNil(project.lockingToPicture(project.markers[0]))
        project.film = Film()
        for command in try XCTUnwrap(project.lockingToPicture(project.markers[0])) { try command.apply(to: &project) }
        XCTAssertEqual(project.film?.points, [FilmPoint(frame: 250, name: "Door")])
        XCTAssertTrue(project.markers.isEmpty)
        XCTAssertNil(project.lockingToPicture(Marker(tick: 5 * bar, name: "Again")), "one point a frame")
    }

    func testAnotherRateKeepsTheMoments() throws {
        let film = Film(points: [FilmPoint(frame: 25, name: "A"), FilmPoint(frame: 780, name: "B")])
        let ntsc = film.counted(at: FilmRate(30_000, 1_001), dropFrame: true)
        XCTAssertEqual(ntsc.points.map(\.frame), [30, 935])
        XCTAssertEqual(ntsc.timecode(ofFrame: 0), "01:00:00;00")
        XCTAssertNil(ntsc.problem)
        XCTAssertFalse(film.counted(at: FilmRate(30), dropFrame: true).dropFrame)
        XCTAssertNotNil(Film(rate: FilmRate(25), dropFrame: true).problem)
    }

    func testTheExportsCarryThePointsAndTheTimecodeOfTheFilm() throws {
        var project = Project(tempo: 119.88)
        try Command.addMarker(at: 96 * bar, name: "Bar 97").apply(to: &project)
        for (rate, frame) in zip(EDLExport.FrameRate.allCases, [4_608, 4_613, 4_805, 5_760, 5_766, 9_610, 11_520, 11_532]) {
            XCTAssertEqual(rate.filmRate.frame(nearest: project.markerSeconds()[0].seconds), frame, rate.title)
        }
        project.film = Film(rate: FilmRate(30_000, 1_001), dropFrame: true, points: [FilmPoint(frame: 1_800, name: "Door")])
        let list = EDLExport.text(for: project, title: "T", rate: .fps29_97)
        XCTAssertTrue(list.contains("FCM: DROP FRAME\r\n"), list)
        XCTAssertTrue(list.contains("* LOC: 01:01:00;02 YELLOW Door"), list)
        XCTAssertTrue(OTIOExport.json(for: project, title: "T", rate: .fps29_97).contains("107892.0"))
        let other = EDLExport.text(for: project, title: "T", rate: .fps25)
        XCTAssertTrue(other.contains("FCM: NON-DROP FRAME"), "a list at another rate than the film's counts as before")
        XCTAssertTrue(other.contains("* LOC: 01:01:00:02 YELLOW Door"), other)
    }
}
