import XCTest
@testable import EchoelCore

final class VocalNoteSourceTests: XCTestCase {
    private func audio(_ name: String, kind: MediaKind = .audio) -> MediaFile {
        MediaFile(name: name, path: "Media/fixture.wav", frameCount: 48_000, sampleRate: 48_000, kind: kind)
    }

    func testComposeAndTrackPickerShareTheSameExplicitTake() throws {
        let voice = audio("Verse")
        let top = AudioRegion(media: voice.id, start: 5, length: 10_000)
        let late = AudioRegion(media: voice.id, start: 55, length: 10_000)
        let a = Track(name: "Vocal", kind: .audio, regions: [late, top])
        let b = Track(name: "Other", kind: .audio, regions: [AudioRegion(media: voice.id, start: 0, length: 15_000)])
        let project = Project(tracks: [a, b], media: [voice])
        let all = VocalNoteSource.takes(in: project)
        XCTAssertEqual(all.map(\.id.track), [a.id, a.id, b.id])
        XCTAssertEqual(all.map(\.ordinal), [1, 2, 1])
        XCTAssertEqual(all.map(\.fileName), ["Verse", "Verse", "Verse"])
        XCTAssertEqual(VocalNoteSource.takes(in: project, only: a.id), Array(all.prefix(2)))
        XCTAssertEqual(all.first?.resolve(in: project), top)
        XCTAssertTrue(VocalNoteSource.takes(in: project, only: TrackID()).isEmpty)
    }

    func testAChosenTakeRefusesATrimOrSourceChangeButKeepsItsOwnBake() throws {
        let voice = audio("Original"), rendered = audio("Rendered")
        var region = AudioRegion(media: voice.id, start: 0, offset: 1_000, length: 10_000)
        let track = Track(name: "Vocal", kind: .audio, regions: [region])
        var project = Project(tracks: [track], media: [voice, rendered])
        let picked = try XCTUnwrap(VocalNoteSource.takes(in: project).first)
        region.media = rendered.id
        region.offset = 0
        region.bake = .init(source: voice.id, sourceOffset: 1_000, pitchCorrection: .init())
        project.tracks[0].regions = [region]
        XCTAssertEqual(picked.resolve(in: project), region, "editing our own source can open again")
        XCTAssertEqual(VocalNoteSource.takes(in: project).first?.fileName, "Original")
        project.tracks[0].regions[0].length -= 1
        XCTAssertNil(picked.resolve(in: project))
        project.tracks[0].regions[0] = region
        project.tracks[0].regions[0].bake = nil
        XCTAssertNil(picked.resolve(in: project))
    }

    func testMissingVideoAndOverflowingSourcesAreNotOffered() {
        let voice = audio("Original"), video = audio("Video", kind: .video)
        let outside = AudioRegion(media: voice.id, start: 0, offset: 48_000, length: 1)
        let missing = AudioRegion(media: MediaID(), start: 0, length: 2)
        let picture = AudioRegion(media: video.id, start: 0, length: 4)
        var overflow = AudioRegion(media: voice.id, start: 0, offset: Int.max, length: 2)
        overflow.bake = .init(source: voice.id, sourceOffset: 1, pitchCorrection: .init())
        let track = Track(name: "Vocal", kind: .audio, regions: [outside, missing, picture, overflow])
        XCTAssertTrue(VocalNoteSource.takes(in: Project(tracks: [track], media: [voice, video])).isEmpty)
    }
}
