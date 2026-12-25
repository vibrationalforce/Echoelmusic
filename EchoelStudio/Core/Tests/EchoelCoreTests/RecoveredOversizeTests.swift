import Foundation
import XCTest
@testable import EchoelCore

final class RecoveredOversizeTests: XCTestCase {
    private let size = ProjectCodec.maximumDocumentBytes + 1
    private let first = Data("original".utf8)
    private let last = Data([0, 0xFB, 0xFF])

    private func fixture(_ exercise: (ProjectLibrary, URL, URL, URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("fallback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = ProjectLibrary(directory: directory)
        let package = library.newURL(for: "Original")
        let primary = package.appendingPathComponent(ProjectLibrary.documentName)
        let previous = package.appendingPathComponent(ProjectLibrary.previousDocumentName)
        try library.write(Project(name: "Original", tempo: 100), to: package)
        try library.write(Project(name: "Original", tempo: 130), to: package)
        try first.write(to: primary, options: .atomic)
        let file = try FileHandle(forWritingTo: primary)
        try file.seek(toOffset: UInt64(size - last.count))
        try file.write(contentsOf: last)
        try file.close()
        try exercise(library, package, primary, previous)
    }

    private func assertOriginal(_ file: URL, identity: ProjectLibrary.PackageIdentity) throws {
        XCTAssertEqual(ProjectLibrary.identity(of: file), identity)
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        XCTAssertEqual(try input.seekToEnd(), UInt64(size))
        try input.seek(toOffset: 0)
        XCTAssertEqual(try input.read(upToCount: first.count), first)
        try input.seek(toOffset: UInt64(size - last.count))
        XCTAssertEqual(try input.read(upToCount: last.count), last)
    }

    func testFirstEditCreatesAnIndependentSongAndOnlyThatSongRotatesItsSpare() throws {
        try fixture { library, package, primary, previous in
            let identity = try XCTUnwrap(ProjectLibrary.identity(of: primary))
            let spare = try Data(contentsOf: previous)
            let spareID = try XCTUnwrap(ProjectLibrary.identity(of: previous))
            XCTAssertThrowsError(try library.read(package)) { error in
                XCTAssertEqual(error as? ProjectCodec.DecodeError, .tooLarge(bytes: self.size))
            }
            let found = try library.readRecovering(package)
            let recovery = try XCTUnwrap(found.oversizeRecovery)
            XCTAssertTrue(found.fromPrevious)
            XCTAssertEqual(found.project.tempo, 100)
            XCTAssertThrowsError(try library.write(found.project, to: package))
            XCTAssertEqual(try library.list().count, 1)
            let occupied = library.newURL(for: "Original Recovered")
            let other = Project(name: "Other", tempo: 81)
            try library.write(other, to: occupied)
            var edited = found.project
            try Command.setTempo(bpm: 117).apply(to: &edited)
            let result = try library.saveRecoveredCopy(edited, from: package, after: recovery)
            let copy = result.url
            XCTAssertEqual(ProjectLibrary.identity(of: copy), result.identity)
            XCTAssertNotEqual(copy, package)
            XCTAssertNotEqual(copy, occupied)
            XCTAssertEqual(try library.list().count, 3)
            XCTAssertEqual(try library.read(copy), edited)
            XCTAssertNil(try library.readRecovering(copy).oversizeRecovery)
            let back = copy.appendingPathComponent(ProjectLibrary.previousDocumentName)
            XCTAssertEqual(try Data(contentsOf: back), spare)
            XCTAssertNotEqual(ProjectLibrary.identity(of: back), spareID)
            try library.write(found.project, to: copy)
            XCTAssertEqual(try ProjectCodec.decode(Data(contentsOf: back)), edited)
            XCTAssertEqual(try library.read(occupied), other)
            try assertOriginal(primary, identity: identity)
            XCTAssertEqual(ProjectLibrary.identity(of: previous), spareID)
            XCTAssertEqual(try Data(contentsOf: previous), spare)
        }
    }

    func testPrivateCopyKeepsBodyMediaBothPerformancesAndOrphanTakesIndependent() throws {
        try fixture { library, package, _, previous in
            let files = FileManager.default
            let media = MediaFile(name: "Recorded", path: "Media/recorded.caf", frameCount: 48, sampleRate: 48_000)
            let track = TrackID(), clip = ClipID()
            var song = Project(name: "Private", tempo: 100, media: [media])
            try Command.addTrack(id: track, name: "MPE", kind: .instrument, index: nil).apply(to: &song)
            try Command.createClip(track: track, id: clip, name: "Take", length: 3840).apply(to: &song)
            let run = BodyTake.Run(points: [.init(tick: 0, value: 0.4), .init(tick: 32, value: 0.45),
                                           .init(tick: 64, value: 0.5)])
            let take = BodyTake(source: .breath, tolerance: BodyTake.defaultTolerance, runs: [run])
            try Command.setBodyTake(take).apply(to: &song)
            try ProjectCodec.encode(song).write(to: previous)
            let bytes = Data([0, 0xFB, 0xFF, 0x01])
            for format in MPEPerformance.Format.allCases {
                try MPEPerformance.save(bytes, for: clip, in: package, format: format)
            }
            let orphan = "Media/orphan.caf"
            for path in [media.path, orphan] { try bytes.write(to: package.appendingPathComponent(path)) }
            let found = try library.readRecovering(package)
            let recovery = try XCTUnwrap(found.oversizeRecovery)
            let moved = try library.rename(package, to: "Relocated")
            var edited = found.project
            try Command.setTempo(bpm: 116).apply(to: &edited)
            let copy = try library.saveRecoveredCopy(edited, from: moved, after: recovery).url
            XCTAssertEqual(try library.read(copy), edited)
            XCTAssertEqual(try library.read(copy).bodyTakes, [take])
            var paths = [media.path, orphan]
            for format in MPEPerformance.Format.allCases {
                XCTAssertEqual(MPEPerformance.savedClips(in: edited, package: copy, format: format), [clip])
                let url = try XCTUnwrap(MPEPerformance.url(for: clip, in: copy, format: format))
                paths.append("Media/MPE/" + url.lastPathComponent)
            }
            for path in paths {
                let source = moved.appendingPathComponent(path), target = copy.appendingPathComponent(path)
                XCTAssertEqual(try Data(contentsOf: target), bytes)
                XCTAssertNotEqual(ProjectLibrary.identity(of: target), ProjectLibrary.identity(of: source))
                let handle = try FileHandle(forWritingTo: target)
                try handle.truncate(atOffset: 0)
                try handle.close()
                XCTAssertEqual(try Data(contentsOf: source), bytes)
            }
            try files.removeItem(at: copy)
            XCTAssertEqual(try library.readRecovering(moved).project, song)
        }
    }

    func testUnopenableEditDoesNotPublishAndAValidRetryKeepsBothInputs() throws {
        try fixture { library, package, primary, previous in
            let identity = try XCTUnwrap(ProjectLibrary.identity(of: primary))
            let spare = try Data(contentsOf: previous)
            let found = try library.readRecovering(package)
            let recovery = try XCTUnwrap(found.oversizeRecovery)
            // This value is representable in JSON but is refused by the song reader.
            let invalid = Project(name: "Invalid", tempo: 0)
            let bytes = try ProjectCodec.encode(invalid)
            XCTAssertThrowsError(try ProjectCodec.decode(bytes))
            XCTAssertThrowsError(try library.saveRecoveredCopy(invalid, from: package, after: recovery))
            XCTAssertEqual(try library.list().count, 1)
            let retry = try library.saveRecoveredCopy(found.project, from: package, after: recovery)
            XCTAssertEqual(try library.read(retry.url), found.project)
            try assertOriginal(primary, identity: identity)
            XCTAssertEqual(try Data(contentsOf: previous), spare)
        }
    }

    func testReplacementOfFuturePrimaryOrSpareStopsThePendingRecovery() throws {
        try fixture { library, package, primary, previous in
            let found = try library.readRecovering(package)
            let recovery = try XCTUnwrap(found.oversizeRecovery)
            let spare = try Data(contentsOf: previous)
            let replacement = Data("{\"formatVersion\":999999}".utf8)
            try replacement.write(to: primary, options: .atomic)
            XCTAssertThrowsError(try library.saveRecoveredCopy(found.project, from: package, after: recovery))
            XCTAssertThrowsError(try library.readRecovering(package))
            XCTAssertEqual(try Data(contentsOf: primary), replacement)
            XCTAssertEqual(try Data(contentsOf: previous), spare)
            XCTAssertEqual(try library.list().count, 1)
        }
        try fixture { library, package, primary, previous in
            let identity = try XCTUnwrap(ProjectLibrary.identity(of: primary))
            let found = try library.readRecovering(package)
            let recovery = try XCTUnwrap(found.oversizeRecovery)
            let replacement = try ProjectCodec.encode(Project(name: "External", tempo: 121))
            try replacement.write(to: previous, options: .atomic)
            XCTAssertThrowsError(try library.saveRecoveredCopy(found.project, from: package, after: recovery))
            try assertOriginal(primary, identity: identity)
            XCTAssertEqual(try Data(contentsOf: previous), replacement)
            XCTAssertEqual(try library.list().count, 1)
        }
    }

    func testMissingLinkedAndChangedMediaCannotYieldAPartialSong() throws {
        try fixture { library, package, primary, previous in
            let identity = try XCTUnwrap(ProjectLibrary.identity(of: primary))
            let media = MediaFile(name: "Recorded", path: "Media/input.wav", frameCount: 48, sampleRate: 48_000)
            let song = Project(name: "Missing", tempo: 100, media: [media])
            try ProjectCodec.encode(song).write(to: previous)
            let missing = try XCTUnwrap(library.readRecovering(package).oversizeRecovery)
            XCTAssertThrowsError(try library.saveRecoveredCopy(song, from: package, after: missing))
            let file = package.appendingPathComponent(media.path)
            let files = FileManager.default
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: file, withDestinationURL: previous)
            // Refuse the unsafe package before presenting an edit that can never be saved.
            XCTAssertThrowsError(try library.readRecovering(package))
            XCTAssertThrowsError(try library.saveRecoveredCopy(song, from: package, after: missing))
            try files.removeItem(at: file)
            try Data([1]).write(to: file)
            let pending = try XCTUnwrap(library.readRecovering(package).oversizeRecovery)
            try Data([2]).write(to: file, options: .atomic)
            XCTAssertThrowsError(try library.saveRecoveredCopy(song, from: package, after: pending))
            XCTAssertEqual(try Data(contentsOf: file), Data([2]))
            try assertOriginal(primary, identity: identity)
            XCTAssertEqual(try library.list().count, 1)
        }
    }
}
