import Foundation
import XCTest
@testable import EchoelCore

final class ExportBundleWriterTests: XCTestCase {
    private func u16(_ data: Data, _ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 }
    private func u32(_ data: Data, _ at: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(data[at + $1]) << UInt32(8 * $1) }
    }

    private func entries(in archive: Data) -> [(String, Data)] {
        var entries: [(String, Data)] = []
        var offset = 0
        while offset + 30 <= archive.count, u32(archive, offset) == 0x0403_4B50 {
            let size = Int(u32(archive, offset + 18))
            let nameLength = u16(archive, offset + 26)
            let extraLength = u16(archive, offset + 28)
            let nameStart = offset + 30
            let dataStart = nameStart + nameLength + extraLength
            let name = String(decoding: archive[nameStart..<(nameStart + nameLength)], as: UTF8.self)
            entries.append((name, archive[dataStart..<(dataStart + size)]))
            offset = dataStart + size
        }
        return entries
    }

    func testArchivesADirectoryWithRelativePathsAndStableOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("Stems", isDirectory: true)
        let nested = source.appendingPathComponent("media", isDirectory: true)
        let archive = root.appendingPathComponent("Stems.zip")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: nested.appendingPathComponent("Track.wav"))
        try Data("notes".utf8).write(to: source.appendingPathComponent("Song.mid"))
        defer { try? FileManager.default.removeItem(at: root) }

        try ExportBundleWriter.archive(source, to: archive)
        let result = try entries(in: Data(contentsOf: archive))

        XCTAssertEqual(result.map(\.0), ["Song.mid", "media/Track.wav"])
        XCTAssertEqual(result.map { String(decoding: $0.1, as: UTF8.self) }, ["notes", "audio"])
    }

    func testArchivesAFileByItsBasename() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("Song.wav")
        let archive = root.appendingPathComponent("Song.zip")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("mix".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: root) }

        try ExportBundleWriter.archive(source, to: archive)

        let result = try entries(in: Data(contentsOf: archive))
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].0, "Song.wav")
        XCTAssertEqual(String(decoding: result[0].1, as: UTF8.self), "mix")
    }

    func testRefusesAnEmptyDirectoryAndDoesNotLeaveAnArchiveBehind() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("Empty", isDirectory: true)
        let archive = root.appendingPathComponent("Empty.zip")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertThrowsError(try ExportBundleWriter.archive(source, to: archive)) {
            XCTAssertEqual($0 as? ExportBundleWriter.Failure, .emptyFolder)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.path))
    }

    func testRefusesAnArchivePathThatWouldDeleteItsSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("Song.wav")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("mix".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertThrowsError(try ExportBundleWriter.archive(source, to: root)) {
            XCTAssertEqual($0 as? ExportBundleWriter.Failure, .destinationInsideSource)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testRefusesAnExistingDirectoryAsTheArchiveDestination() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("Song.wav")
        let destination = root.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("mix".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertThrowsError(try ExportBundleWriter.archive(source, to: destination)) {
            XCTAssertEqual($0 as? ExportBundleWriter.Failure, .destinationNotFile)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
    }

    func testFailedArchivePreservesExistingBytesAndCleansUpTemporaryFiles() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let archive = root.appendingPathComponent("Mix.zip")
        let empty = root.appendingPathComponent("Empty", isDirectory: true)
        try files.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let saved = Data("previous mix".utf8)
        try saved.write(to: archive)
        XCTAssertThrowsError(try ExportBundleWriter.archive(empty, to: archive))
        XCTAssertEqual(try Data(contentsOf: archive), saved)
        let part = ExportBundleWriter.Part(name: "Track.wav", source: .data(saved))
        XCTAssertThrowsError(try ExportBundleWriter.write([part, part], to: archive))
        XCTAssertEqual(try Data(contentsOf: archive), saved)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path).sorted(), ["Empty", "Mix.zip"])
        try ExportBundleWriter.write([part], to: archive)
        XCTAssertEqual(try entries(in: Data(contentsOf: archive)).first?.1, saved)
    }
}
