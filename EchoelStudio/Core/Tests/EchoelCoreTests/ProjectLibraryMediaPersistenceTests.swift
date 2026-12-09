import XCTest
@testable import EchoelCore

final class ProjectLibraryMediaPersistenceTests: XCTestCase {
    func testSavingAnEditedAudioRegionPreservesItsMediaOnReopen() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let library = ProjectLibrary(directory: directory)
        var song = Project(name: "Room take")
        let track = TrackID()
        let region = RegionID()
        let take = MediaFile(name: "Room", path: "Media/room.wav", frameCount: 4, sampleRate: 48_000)
        try Command.addTrack(id: track, name: "Room mic", kind: .audio, index: nil).apply(to: &song)
        try Command.addMedia(take).apply(to: &song)
        try Command.placeAudio(track: track, id: region, media: take.id, start: 0).apply(to: &song)

        let package = library.newURL(for: song.name)
        try library.write(song, to: package)
        let mediaURL = try XCTUnwrap(take.url(in: package))
        try files.createDirectory(at: mediaURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = Data([0, 127, 128, 255])
        try payload.write(to: mediaURL)

        try Command.moveRegion(track: track, region, start: 3_840).apply(to: &song)
        try library.write(song, to: package)

        let reopened = try ProjectLibrary(directory: directory).read(package)
        XCTAssertEqual(reopened, song)
        let restoredRegion = try XCTUnwrap(reopened.track(track)?.regions.first)
        XCTAssertEqual(restoredRegion.start, 3_840)
        let restoredMedia = try XCTUnwrap(reopened.media.first { $0.id == restoredRegion.media })
        let restoredURL = try XCTUnwrap(restoredMedia.url(in: package))
        XCTAssertEqual(try Data(contentsOf: restoredURL), payload)
    }
}
