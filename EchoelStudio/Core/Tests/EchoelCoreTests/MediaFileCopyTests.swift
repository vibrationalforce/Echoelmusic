import Foundation
import XCTest
@testable import EchoelCore

final class MediaFileCopyTests: XCTestCase {
    private let manager = FileManager.default
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    private let ticket = UUID()
    private var source: URL { root.appendingPathComponent("Harbour.wav") }
    private var folder: URL { root.appendingPathComponent("Out") }
    private var final: URL { folder.appendingPathComponent(source.lastPathComponent) }
    private var part: URL { folder.appendingPathComponent(MediaFileCopy.partialName(ticket)) }

    override func setUpWithError() throws {
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try (Data(repeating: 19, count: 2_500_000) + Data([5, 6, 9])).write(to: source)
    }

    override func tearDownWithError() throws { try manager.removeItem(at: root) }

    @discardableResult private func copy() throws -> UInt64 {
        try MediaFileCopy.run(from: source, into: folder, ticket: ticket)
    }

    func testOnlySandboxPathAliasesShareAResumeKey() {
        let path = MediaFileCopy.selectionPath
        XCTAssertEqual(path("/private/storage/audio"), "/private/storage/audio")
        XCTAssertEqual(path("/private/variant/audio"), "/private/variant/audio")
        #if canImport(Darwin)
        XCTAssertEqual(path("/private/var/tmp/sound"), path("/var/tmp/sound"))
        XCTAssertEqual(path("/private/tmp/sound"), path("/tmp/sound"))
        #else
        XCTAssertNotEqual(path("/private/tmp/sound"), path("/tmp/sound"))
        #endif
    }

    func testPauseThenVerifyResumeAndRefuseReplacement() throws {
        XCTAssertThrowsError(try MediaFileCopy.run(from: source, into: folder, ticket: ticket) { phase, done, _ in
            if phase == .copying && done > 0 { throw CancellationError() }
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertFalse(manager.fileExists(atPath: final.path))
        let prefix = try Data(contentsOf: part)
        XCTAssertGreaterThan(prefix.count, 0)
        XCTAssertLessThan(prefix.count, 2_500_003)
        XCTAssertEqual(try copy(), UInt64(prefix.count))
        XCTAssertTrue(try MediaFileCopy.identical(source, final))
        XCTAssertFalse(manager.fileExists(atPath: part.path))
        XCTAssertThrowsError(try copy())
        XCTAssertFalse(manager.fileExists(atPath: part.path))
        XCTAssertTrue(try MediaFileCopy.identical(source, final))
    }

    func testWrongAndOversizedPrefixesStayUntouched() throws {
        for prefix in [Data([19, 20]), Data(repeating: 19, count: 2_500_004)] {
            try prefix.write(to: part)
            XCTAssertThrowsError(try copy())
            XCTAssertEqual(try Data(contentsOf: part), prefix)
            XCTAssertFalse(manager.fileExists(atPath: final.path))
        }
    }

    func testRejectsLinksOnBothSidesAndDanglingDestination() throws {
        let other = root.appendingPathComponent("Other")
        try Data([19]).write(to: other)
        try manager.createSymbolicLink(at: part, withDestinationURL: other)
        XCTAssertThrowsError(try copy())
        XCTAssertThrowsError(try MediaFileCopy.identical(other, part))
        try manager.removeItem(at: part)
        try manager.linkItem(at: other, to: part)
        XCTAssertThrowsError(try copy())
        XCTAssertEqual(try Data(contentsOf: other), Data([19]))
        try manager.removeItem(at: part)
        let missing = root.appendingPathComponent("Absent")
        try manager.createSymbolicLink(at: final, withDestinationURL: missing)
        XCTAssertThrowsError(try copy())
        XCTAssertFalse(manager.fileExists(atPath: missing.path))
        try manager.removeItem(at: final)
        try manager.removeItem(at: source)
        try manager.createSymbolicLink(at: source, withDestinationURL: other)
        XCTAssertThrowsError(try copy())
        XCTAssertFalse(manager.fileExists(atPath: part.path))
    }

    func testSameLengthDifferentTailAndRaceWithAnotherWriter() throws {
        var changed = try Data(contentsOf: source)
        changed[changed.endIndex - 1] = 4
        try changed.write(to: part)
        XCTAssertFalse(try MediaFileCopy.identical(source, part))
        XCTAssertThrowsError(try copy())
        try manager.removeItem(at: part)
        XCTAssertThrowsError(try MediaFileCopy.run(from: source, into: folder, ticket: ticket) { phase, done, size in
            if phase == .verifying && done == size { try Data([77]).write(to: self.final) }
        })
        XCTAssertEqual(try Data(contentsOf: final), Data([77]))
        XCTAssertTrue(try MediaFileCopy.identical(source, part))
    }

    func testRejectsLinkedFolderAndCompetingWriter() throws {
        let linked = root.appendingPathComponent("Alias")
        try manager.createSymbolicLink(at: linked, withDestinationURL: folder)
        XCTAssertThrowsError(try MediaFileCopy.run(from: source, into: linked, ticket: ticket))
        XCTAssertFalse(manager.fileExists(atPath: part.path))
        var checked = false
        try MediaFileCopy.run(from: source, into: folder, ticket: ticket) { phase, done, _ in
            if phase == .copying && done > 0 && !checked {
                checked = true
                XCTAssertThrowsError(try self.copy()) { error in
                    XCTAssertEqual(error as? MediaFileCopy.Failure, .busy)
                }
            }
        }
        XCTAssertTrue(checked)
        XCTAssertTrue(try MediaFileCopy.identical(source, final))
    }

    func testRevisionChangesOnReplacementWithSameBytesAndTime() throws {
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        try manager.setAttributes([.modificationDate: stamp], ofItemAtPath: source.path)
        let before = try MediaFileCopy.revision(of: source)
        XCTAssertEqual(before, try MediaFileCopy.revision(of: source))
        let original = try Data(contentsOf: source)
        try original.write(to: source, options: .atomic)
        try manager.setAttributes([.modificationDate: stamp], ofItemAtPath: source.path)
        XCTAssertNotEqual(before, try MediaFileCopy.revision(of: source))
    }

    func testReplacedPartStopsBeforeWritingToDetachedFile() throws {
        let detached = folder.appendingPathComponent("Moved")
        var stoppedAt: UInt64 = 0
        XCTAssertThrowsError(try MediaFileCopy.run(from: source, into: folder, ticket: ticket) { phase, done, _ in
            if phase == .copying && stoppedAt == 0 {
                stoppedAt = done
                try self.manager.moveItem(at: self.part, to: detached)
                try Data([42]).write(to: self.part)
            }
        })
        XCTAssertGreaterThan(stoppedAt, 0)
        XCTAssertEqual(UInt64(try Data(contentsOf: detached).count), stoppedAt)
        XCTAssertEqual(try Data(contentsOf: part), Data([42]))
        XCTAssertFalse(manager.fileExists(atPath: final.path))
    }

    func testNoNetworkAuthorityOrDecoratedFileURLs() throws {
        for url in [URL(string: "file://elsewhere.invalid" + source.path), URL(string: source.absoluteString + "?download")] {
            let decorated = try XCTUnwrap(url)
            XCTAssertThrowsError(try MediaFileCopy.run(from: decorated, into: folder, ticket: ticket))
            XCTAssertThrowsError(try MediaFileCopy.identical(source, decorated))
        }
        XCTAssertFalse(manager.fileExists(atPath: part.path))
        XCTAssertFalse(manager.fileExists(atPath: final.path))
    }

    func testFullyWrittenPartNeedsOneReadPassAndNoWrites() throws {
        try manager.copyItem(at: source, to: part)
        var compared: UInt64 = 0
        let reused = try MediaFileCopy.run(from: source, into: folder, ticket: ticket) { phase, done, _ in
            XCTAssertEqual(phase, .checking)
            compared = done
        }
        XCTAssertEqual(reused, 2_500_003)
        XCTAssertEqual(compared, reused)
        XCTAssertTrue(try MediaFileCopy.identical(source, final))
    }

    func testEmptyFileAndSourceChangeDuringCopy() throws {
        XCTAssertThrowsError(try MediaFileCopy.run(from: source, into: folder, ticket: ticket) { phase, done, _ in
            if phase == .copying && done > 0 { try Data([0, 1]).write(to: self.source, options: .atomic) }
        })
        XCTAssertFalse(manager.fileExists(atPath: final.path))
        try manager.removeItem(at: part)
        try Data().write(to: source)
        XCTAssertEqual(try copy(), 0)
        XCTAssertTrue(try MediaFileCopy.identical(source, final))
    }

    func testExactComparisonReadsTheWholeMiddleDespiteEqualEdges() throws {
        for size in [524_288, 524_289, 532_481, 1_048_579] {
            var bytes = Data(repeating: 47, count: size)
            try bytes.write(to: source)
            try bytes.write(to: final)
            XCTAssertTrue(try MediaFileCopy.identical(source, final))
            for position in [0, 4095, 4096, size / 2, size - 4097, size - 4096, size - 1] {
                bytes[position] = 48
                try bytes.write(to: final)
                XCTAssertFalse(try MediaFileCopy.identical(source, final), "size \(size), position \(position)")
                bytes[position] = 47
            }
        }
    }
}
