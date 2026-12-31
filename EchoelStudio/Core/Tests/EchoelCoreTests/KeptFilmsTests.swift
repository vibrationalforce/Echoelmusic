import EchoelCore
import Foundation
import XCTest

final class KeptFilmsTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func film(_ text: String) throws -> URL {
        let url = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Two films in the same second: both stay, whole, and neither is left in the temporary folder.
    func testEveryFilmStaysAndNoneIsWrittenOver() throws {
        let date = Date(timeIntervalSince1970: 1_000)
        var kept: [URL] = []
        for text in ["one", "two", "three"] {
            let source = try film(text)
            kept.append(try KeptFilms.keep(source, in: folder, at: date))
            XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        }
        XCTAssertEqual(Set(kept).count, 3)
        XCTAssertEqual(try kept.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }, ["one", "two", "three"])
        XCTAssertTrue(kept.allSatisfy { $0.deletingLastPathComponent().lastPathComponent == KeptFilms.folderName && $0.pathExtension == "mov" })
    }

    func testAFilmThatCannotBeKeptIsLeftWhereItIs() throws {
        let source = try film("one")
        let blocked = folder.appendingPathComponent("blocked")
        try Data().write(to: blocked)
        XCTAssertThrowsError(try KeptFilms.keep(source, in: blocked))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertThrowsError(try KeptFilms.keep(folder.appendingPathComponent("gone.mov"), in: folder))
    }

    /// The song list reads the same folder and must not take the films for a song.
    func testTheSongListLeavesTheFolderAlone() throws {
        try KeptFilms.keep(try film("one"), in: folder)
        XCTAssertEqual(try ProjectLibrary(directory: folder).list().count, 0)
    }
}
