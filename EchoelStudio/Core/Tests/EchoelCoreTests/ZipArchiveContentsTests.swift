import Foundation
import XCTest
@testable import EchoelCore

final class ZipArchiveContentsTests: XCTestCase {
    private func list(_ data: Data) throws -> [ZipArchive.Member] {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        try data.write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        return try ZipArchive.contents(of: path)
    }

    func testReadOnlyPreviewOfStudioExportAndEmptyDirectory() throws {
        let bytes = try ZipArchive.archive([("audio/one.wav", Data([1, 2])), ("project.xml", Data())])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let url = root.appendingPathComponent("mix.zip")
        try bytes.write(to: url)
        let members = try ZipArchive.contents(of: url)
        XCTAssertEqual(members.map(\.path), ["audio/one.wav", "project.xml"])
        XCTAssertEqual(members.map(\.bytes), [2, 0])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), ["mix.zip"])
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(try list(ZipArchive.archive([])), [])
    }

    func testIndependentDeflatedPackWithDescriptorsDirectoryUTF8AndComment() throws {
        // Python zipfile, non-seekable output, ZIP_STORED folder and ZIP_DEFLATED member.
        let fixture = """
        UEsDBBQACAAAAAAAIQAAAAAAAAAAAAAAAAAGAAAAS2lja3MvUEsHCAAAAAAAAAAAAAAAAFBLAwQUAAgICAAAACEA
        AAAAAAAAAAAAAAAADgAAAEtpY2tzL8OWZGUud2F2K0ktLlHIz8up5AIAUEsHCEuX9qgMAAAACgAAAFBLAQIUAxQA
        CAAAAAAAIQAAAAAAAAAAAAAAAAAGAAAAAAAAAAAAAACAAQAAAABLaWNrcy9QSwECFAMUAAgICAAAACEAS5f2qAwA
        AAAKAAAADgAAAAAAAAAAAAAAgAE0AAAAS2lja3Mvw5ZkZS53YXZQSwUGAAAAAAIAAgBwAAAAfAAAAAQAcGFjaw==
        """
        var bytes = try XCTUnwrap(Data(base64Encoded: fixture, options: .ignoreUnknownCharacters))
        let members = try list(bytes)
        XCTAssertEqual(members.map(\.path), ["Kicks", "Kicks/Öde.wav"])
        XCTAssertEqual(members.map(\.isDirectory), [true, false])
        XCTAssertEqual(members.map(\.bytes), [0, 10])
        bytes[120] ^= 1 // uncompressed size in the final data descriptor
        XCTAssertThrowsError(try list(bytes))
    }

    func testUnsafeNamesLinksDuplicatesAndConflictingHeadersRejectTheWholeListing() throws {
        let archive = try ZipArchive.archive([("aa/b", Data())])
        let directory = 34
        for path in ["../b", "/a/b", "a//b", "C:/b", "a\\/b", "a\0/b"] {
            var bytes = archive
            for i in [30, directory + 46] {
                bytes.replaceSubrange(i..<(i + 4), with: path.utf8)
            }
            XCTAssertThrowsError(try list(bytes), path) { XCTAssertEqual($0 as? ZipArchive.ListingError, .unsafePath) }
        }
        let duplicate = try ZipArchive.archive([("Kick.wav", Data()), ("kick.wav", Data())])
        XCTAssertThrowsError(try list(duplicate))
        for name in ["safe/\u{202e}txt.wav", "safe/\u{0085}a", "../\u{301}evil", "x:\u{301}a", "x\\\u{301}a"] {
            XCTAssertThrowsError(try list(ZipArchive.archive([(name, Data())])))
        }
        var link = archive
        link[directory + 41] = 0xA1 // Unix symbolic link
        XCTAssertThrowsError(try list(link))
        var local = archive
        local[30] = 46
        local[31] = 46
        XCTAssertThrowsError(try list(local))
    }

    func testPackAtMemberLimitAndBeyond() throws {
        var entries = (0..<4_096).map { ("sub/\($0).wav", Data()) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        defer { try? FileManager.default.removeItem(at: url) }
        try ZipArchive.archive(entries).write(to: url)
        let result = try ZipArchive.measuredContents(of: url)
        XCTAssertEqual(result.members.map(\.path), entries.map { $0.0 })
        XCTAssertLessThan(result.reads, 32, "Adjacent headers should share a bounded read window")
        entries.append(("extra.wav", Data()))
        XCTAssertThrowsError(try list(ZipArchive.archive(entries))) { XCTAssertEqual($0 as? ZipArchive.ListingError, .limit) }
    }

    func testRejectsConflictingDirectoriesAndAlternateMetadata() throws {
        for names in [["drums", "Drums/kick.wav"], ["drums/kick.wav", "DRUMS"]] {
            XCTAssertThrowsError(try list(ZipArchive.archive(names.map { ($0, Data()) }))) {
                XCTAssertEqual($0 as? ZipArchive.ListingError, .unsafePath)
            }
        }
        let archive = try ZipArchive.archive([("x", Data())])
        var extra = archive
        extra[31 + 30] = 4
        extra[archive.count - 22 + 12] += 4
        extra.insert(contentsOf: [0x75, 0x70, 0, 0], at: archive.count - 22)
        XCTAssertThrowsError(try list(extra)) { XCTAssertEqual($0 as? ZipArchive.ListingError, .unsupported) }
        var local = archive
        local[28] = 4
        local[archive.count - 22 + 16] += 4
        local.insert(contentsOf: [1, 0, 0, 0], at: 31)
        XCTAssertThrowsError(try list(local)) { XCTAssertEqual($0 as? ZipArchive.ListingError, .unsupported) }
        var doubled = archive
        doubled[archive.count - 2] = 22
        doubled.append(archive.suffix(22))
        XCTAssertThrowsError(try list(doubled)) { XCTAssertEqual($0 as? ZipArchive.ListingError, .malformed) }
    }

    func testBoundedAndTruncatedDirectoriesAndUnsupportedFlags() throws {
        let archive = try ZipArchive.archive([("x", Data())])
        let directory = 31
        let end = archive.count - 22
        for index in [0, 1, 21, 22, directory, end, archive.count - 1] {
            XCTAssertThrowsError(try list(Data(archive.prefix(index))))
        }
        for index in [0, 6, 8, 26, 28, directory, directory + 8, directory + 10, directory + 28,
                      directory + 30, directory + 32, directory + 34, directory + 42, end + 4, end + 12, end + 16] {
            var bad = archive
            bad[index] = 255
            XCTAssertThrowsError(try list(bad), "Offset \(index)")
        }
        let long = try ZipArchive.archive([(String(repeating: "s", count: 1_025), Data())])
        XCTAssertThrowsError(try list(long)) { XCTAssertEqual($0 as? ZipArchive.ListingError, .limit) }
        var many = archive
        many[end + 9] = 16
        many[end + 11] = 16
        XCTAssertThrowsError(try list(many)) { XCTAssertEqual($0 as? ZipArchive.ListingError, .limit) }
    }

    func testListingRequiresAnUnambiguousLocalFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        defer { try? FileManager.default.removeItem(at: file) }
        try ZipArchive.archive([("Take.wav", Data())]).write(to: file)
        let decorated = try XCTUnwrap(URL(string: file.absoluteString + "?test"))
        XCTAssertThrowsError(try ZipArchive.contents(of: decorated))
        XCTAssertEqual(try ZipArchive.contents(of: file).count, 1)
    }
}
