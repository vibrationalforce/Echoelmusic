import XCTest
@testable import EchoelCore

/// What an editor receives is what Studio shows: the stack of pictures, muted tracks, and a take
/// split in two as one picture.
final class FilmCutsTests: XCTestCase {
    private let a = MediaFile(name: "A", path: "Media/a.mov", frameCount: 480_000, sampleRate: 48_000, kind: .video)
    private let b = MediaFile(name: "B", path: "Media/b.mov", frameCount: 960_000, sampleRate: 48_000, kind: .video)

    private func video(_ name: String, _ regions: [AudioRegion]) -> Track { Track(name: name, kind: .video, regions: regions) }

    /// The file the topmost enabled lane shows at `frame`, the way an editor composites a stack.
    private func shown(_ project: Project, frame: Int, rate: EDLExport.FrameRate = .fps25) -> (MediaID, Int)? {
        OTIOExport.lanes(for: project, rate: rate).filter { $0.isVideo && $0.isOn }.reversed().lazy
            .compactMap { lane in lane.cuts.first { $0.recordIn <= frame && frame < $0.recordOut } }.first
            .map { ($0.media, $0.sourceIn + frame - $0.recordIn) }
    }

    private func listed(_ project: Project, frame: Int, rate: EDLExport.FrameRate = .fps25) -> (MediaID, Int)? {
        let found = EDLExport.events(for: project, rate: rate, recordStart: 0).filter { $0.channel == "V" && $0.recordIn <= frame && frame < $0.recordOut }
        XCTAssertLessThan(found.count, 2, "one video track shows one picture")
        return found.first.map { ($0.media, $0.sourceIn + frame - $0.recordIn) }
    }

    func testAnEditorShowsThePictureStudioShows() throws {
        var project = Project(tempo: 120, tracks: [video("Top", [AudioRegion(media: a.id, start: 0, length: 480_000)]),
                                                   video("Below", [AudioRegion(media: b.id, start: 0, length: 960_000)])], media: [a, b])
        for muted in [false, true] {
            project.tracks[0].mixer.isMuted = muted
            for frame in [0, 100, 249, 250, 499, 500] {
                let studio = VideoPlan.shot(in: project, atSeconds: Double(frame) / 25 + 0.001)?.media
                XCTAssertEqual(shown(project, frame: frame)?.0, studio, "OTIO, frame \(frame), muted \(muted)")
                XCTAssertEqual(listed(project, frame: frame)?.0, studio, "EDL, frame \(frame), muted \(muted)")
            }
        }
        project.tracks[0].mixer.isMuted = false
        XCTAssertEqual(try XCTUnwrap(listed(project, frame: 250)).1, 250, "the track below goes on where it is, not at its start")
        XCTAssertEqual(OTIOExport.lanes(for: project, rate: .fps25).map(\.name), ["Below", "Top"])
    }

    /// A from 0 to 10 s, B from 5 to 15 s, A again from 10 to 12 s on one track.
    func testAPartThatStartsLaterLiesOverOneStillRunning() {
        let project = Project(tempo: 120, tracks: [video("One", [
            AudioRegion(media: a.id, start: 0, length: 480_000), AudioRegion(media: b.id, start: 9_600, length: 480_000),
            AudioRegion(media: a.id, start: 19_200, length: 96_000),
        ])], media: [a, b])
        for frame in stride(from: 0, to: 375, by: 5) {
            XCTAssertEqual(shown(project, frame: frame)?.0, VideoPlan.shot(in: project, atSeconds: Double(frame) / 25 + 0.001)?.media, "\(frame)")
        }
    }

    /// One take cut at every quarter at crooked tempos and at every rate: no empty frame, and the
    /// source runs on as if it had never been cut.
    func testATakeCutAtEveryQuarterStaysOnePicture() throws {
        var songs: [(Double, Tick)] = [(119.88, 0), (97, 3_840), (120, 3_840), (77.7, 11_520), (140.03, 7_680)]
        for step in 0..<60 { songs.append((61.3 + Double(step) * 2.17, Tick(step % 5) * 3_840)) }
        for (tempo, start) in songs {
            var project = Project(tempo: tempo, tracks: [video("Take", [AudioRegion(media: b.id, start: start, length: 960_000)])], media: [b])
            project.tracks.append(Track(name: "Sound", kind: .audio, regions: [AudioRegion(media: b.id, start: start, length: 960_000)]))
            let whole = Dictionary(uniqueKeysWithValues: EDLExport.FrameRate.allCases.map { ($0, EDLExport.events(for: project, rate: $0)) })
            for track in 0...1 {
                let id = project.tracks[track].id
                for beat in 1...20 {
                    let tick = start + Tick(beat) * 960
                    guard let region = project.tracks[track].regions.last(where: { $0.start < tick }),
                          let end = Arranging.end(of: region, in: project), end > tick else { continue }
                    try Command.splitRegion(track: id, region.id, at: tick, newID: RegionID()).apply(to: &project)
                }
            }
            XCTAssertGreaterThan(project.tracks[0].regions.count, 20)
            for rate in EDLExport.FrameRate.allCases {
                for (kind, cuts) in [("EDL V", EDLExport.events(for: project, rate: rate).filter { $0.channel == "V" }.map { ($0.recordIn, $0.recordOut, $0.sourceIn) }),
                                     ("EDL A", EDLExport.events(for: project, rate: rate).filter { $0.channel == "A" }.map { ($0.recordIn, $0.recordOut, $0.sourceIn) }),
                                     ("OTIO", (OTIOExport.lanes(for: project, rate: rate).first { $0.isVideo }?.cuts ?? []).map { ($0.recordIn, $0.recordOut, $0.sourceIn) })] {
                    XCTAssertGreaterThan(cuts.count, 20, kind)
                    for (one, next) in zip(cuts, cuts.dropFirst()) {
                        XCTAssertEqual(one.1, next.0, "\(kind) \(tempo) \(rate): no empty or doubled frame")
                        XCTAssertEqual(one.2 + one.1 - one.0, next.2, "\(kind) \(tempo) \(rate): the source runs on")
                    }
                }
                XCTAssertEqual(OTIOExport.lanes(for: project, rate: rate).count, 2)
                let uncut = try XCTUnwrap(whole[rate]?.first), last = EDLExport.events(for: project, rate: rate).filter { $0.channel == "V" }.last
                // A cut lies on a sample, so an end half way between two frames may fall to either side.
                XCTAssertEqual(Double(uncut.recordOut), Double(try XCTUnwrap(last).recordOut), accuracy: 1)
            }
        }
    }

    /// Message of the brief: 31.2 s at 48 kHz are 1,497,600 samples; the picture ends before frame
    /// 780 at 25 fps and before 936 at 30.
    func testThirtyOnePointTwoSecondsEndOnTheirExclusiveFrame() throws {
        let film = MediaFile(name: "Film", path: "Media/f.mov", frameCount: 1_497_600, sampleRate: 48_000, kind: .video)
        XCTAssertEqual(31.2 * 48_000, 1_497_600)
        let project = Project(tempo: 120, tracks: [video("Film", [AudioRegion(media: film.id, start: 0, length: 1_497_600)])], media: [film])
        for (rate, end) in [(EDLExport.FrameRate.fps25, 780), (.fps30, 936), (.fps24, 749), (.fps23_976, 748), (.fps29_97, 935)] {
            XCTAssertEqual(EDLExport.events(for: project, rate: rate, recordStart: 0).map(\.recordOut), [end])
            XCTAssertEqual(OTIOExport.lanes(for: project, rate: rate).first?.cuts.map(\.recordOut), [end])
        }
    }

    func testAnEDLSaysHowManyCutsItCannotNumber() {
        let regions = (0..<1_001).map { AudioRegion(media: a.id, start: Tick($0) * 960, length: 24_000) }
        let project = Project(tempo: 120, tracks: [Track(name: "Hits", kind: .audio, regions: regions)], media: [a])
        XCTAssertEqual(EDLExport.leftOut(for: project, rate: .fps25), 2)
        XCTAssertEqual(EDLExport.leftOut(for: Project(), rate: .fps25), 0)
    }

    func testTheShotsOfAFilmTouchAtCrookedTempos() throws {
        let film = FilmStoryboard(title: "Film", continuity: "", shots: (0..<6).map {
            .init(title: "Shot \($0)", visual: "Water", narration: "", durationSeconds: 5)
        })
        for tempo in stride(from: 60.5, to: 180, by: 7.3) {
            let project = Project(tempo: tempo)
            let map = project.tempoMap
            let ticks = try film.boundaries(in: project, startingAt: 11_520)
            for (from, to) in zip(ticks, ticks.dropFirst()) {
                XCTAssertGreaterThanOrEqual(map.seconds(at: from) + 5, map.seconds(at: to) - 1e-9, "\(tempo)")
                XCTAssertEqual(map.seconds(at: from) + 5, map.seconds(at: to), accuracy: 60 / tempo / 960)
            }
        }
    }
}
