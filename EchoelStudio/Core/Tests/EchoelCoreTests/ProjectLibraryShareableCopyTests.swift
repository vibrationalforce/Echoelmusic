import XCTest
@testable import EchoelCore

final class ProjectLibraryShareableCopyTests: XCTestCase {
    func testSharingAgainReportsLostMediaAndReopensWithoutTheSourcePackage() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let library = ProjectLibrary(directory: root.appendingPathComponent("Library"))
        let shared = ProjectLibrary(directory: root.appendingPathComponent("Shared"))
        var song = Project(name: "Two takes")
        let track = TrackID()
        let kick = MediaFile(name: "Kick", path: "Media/kick.wav", frameCount: 3, sampleRate: 48_000)
        let tail = MediaFile(name: "Room tail", path: "Media/tail.wav", frameCount: 3, sampleRate: 48_000)
        try Command.addTrack(id: track, name: "Drums", kind: .audio, index: nil).apply(to: &song)
        for file in [kick, tail] {
            try Command.addMedia(file).apply(to: &song)
        }
        try Command.placeAudio(track: track, id: RegionID(), media: kick.id, start: 0).apply(to: &song)
        try Command.placeAudio(track: track, id: RegionID(), media: tail.id, start: 960).apply(to: &song)

        let source = library.newURL(for: song.name)
        let target = shared.newURL(for: song.name)
        try library.write(song, to: source)
        let sourceKick = try XCTUnwrap(kick.url(in: source))
        let sourceTail = try XCTUnwrap(tail.url(in: source))
        let copiedKick = try XCTUnwrap(kick.url(in: target))
        let copiedTail = try XCTUnwrap(tail.url(in: target))
        let mediaDirectory = sourceKick.deletingLastPathComponent()
        try files.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        let kickBytes = Data([0, 255, 17])
        let tailBytes = Data([128, 0, 33])
        try kickBytes.write(to: sourceKick)
        try tailBytes.write(to: sourceTail)
        try Data([42]).write(to: mediaDirectory.appendingPathComponent("unused.wav"))

        let initiallyMissing = try ProjectLibrary.shareableCopy(of: song, mediaIn: source, at: target)
        XCTAssertEqual(initiallyMissing, [])
        XCTAssertEqual(try Data(contentsOf: copiedKick), kickBytes)
        XCTAssertEqual(try Data(contentsOf: copiedTail), tailBytes)
        XCTAssertFalse(files.fileExists(atPath: target.appendingPathComponent("Media/unused.wav").path))

        try files.removeItem(at: sourceTail)
        let missing = try ProjectLibrary.shareableCopy(of: song, mediaIn: source, at: target)
        XCTAssertEqual(missing, [tail.name])
        try files.removeItem(at: source)
        XCTAssertEqual(try shared.read(target), song)
        XCTAssertEqual(try Data(contentsOf: copiedKick), kickBytes)
        XCTAssertFalse(files.fileExists(atPath: copiedTail.path))
    }
}
