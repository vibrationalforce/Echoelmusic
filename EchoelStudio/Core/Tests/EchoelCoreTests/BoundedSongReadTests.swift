import Foundation
import XCTest
@testable import EchoelCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A song package comes from outside (Files, AirDrop, a sync service). Its document is read only
/// when it is a regular file no larger than a song can be: a named pipe would block the reader
/// forever and a huge file would be pulled into memory before any size check (audit F3,
/// 2026-12-09). Opening, saving over and listing a song all go through the same bounded read.
final class BoundedSongReadTests: XCTestCase {
    private func library() -> (ProjectLibrary, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("bounded-\(UUID().uuidString)")
        return (ProjectLibrary(directory: directory), directory)
    }

    private func song() -> Project {
        Project(name: "Bounded")
    }

    /// What the worker saw: whether the call threw, and what. Written once by the worker, read after the wait.
    private final class Outcome: @unchecked Sendable {
        var threw: Bool?
        var error: Error?
    }

    /// Replaces the package's document with a named pipe. Nothing writes to it, so any plain read
    /// waits forever.
    private func makePipe(at document: URL) throws {
        try FileManager.default.removeItem(at: document)
        XCTAssertEqual(mkfifo(document.path, 0o600), 0, "mkfifo")
    }

    /// Runs `body` on a worker and fails when it has not returned within two seconds. A read that
    /// blocks on the pipe is released afterwards by opening the pipe's write end once.
    private func returnsQuickly(_ document: URL, _ body: @escaping @Sendable () -> Void) {
        let done = expectation(description: "returned")
        Thread.detachNewThread { body(); done.fulfill() }
        if XCTWaiter().wait(for: [done], timeout: 2) != .completed {
            XCTFail("the read blocked on a named pipe")
            let fd = open(document.path, O_WRONLY | O_NONBLOCK)
            if fd >= 0 { close(fd) }
            _ = XCTWaiter().wait(for: [done], timeout: 2)
        }
    }

    func testASongWhoseDocumentIsAPipeIsRefusedWithoutBlocking() throws {
        let (library, directory) = library()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = library.newURL(for: "Pipe")
        try library.write(song(), to: url)
        let document = url.appendingPathComponent(ProjectLibrary.documentName)
        try makePipe(at: document)
        let outcome = Outcome()
        returnsQuickly(document) {
            do { _ = try library.read(url); outcome.threw = false } catch { outcome.threw = true }
        }
        XCTAssertEqual(outcome.threw, true)
    }

    /// The refusal is the library's own, by the kind of file, on every platform; until 18.12.2026 it was
    /// whatever Foundation's plain read did with the pipe or the folder. A link is followed to what it names.
    func testWhatIsNotARegularFileIsRefusedByItsKindAndALinkIsFollowed() throws {
        let (library, directory) = library()
        defer { try? FileManager.default.removeItem(at: directory) }
        let elsewhere = directory.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let pipe = elsewhere.appendingPathComponent("pipe")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0, "mkfifo")
        let kept = library.newURL(for: "Kept")
        try library.write(song(), to: kept)
        let keptDocument = kept.appendingPathComponent(ProjectLibrary.documentName)
        let cases: [(String, (URL) throws -> Void)] = [
            ("a pipe", { try self.makePipe(at: $0) }),
            ("a folder", { document in
                try FileManager.default.removeItem(at: document)
                try FileManager.default.createDirectory(at: document, withIntermediateDirectories: false)
            }),
            ("a link to a pipe", { document in
                try FileManager.default.removeItem(at: document)
                try FileManager.default.createSymbolicLink(at: document, withDestinationURL: pipe)
            }),
        ]
        for (what, replace) in cases {
            let url = library.newURL(for: "Kind \(what)")
            try library.write(song(), to: url)
            let document = url.appendingPathComponent(ProjectLibrary.documentName)
            try replace(document)
            let outcome = Outcome()
            returnsQuickly(document) {
                do { _ = try library.read(url); outcome.threw = false } catch { outcome.threw = true; outcome.error = error }
            }
            // Foundation ends the URL of a folder with a slash, so the document is compared by its path.
            guard case .notARegularFile(let named)? = outcome.error as? ProjectLibrary.LibraryError else {
                XCTFail("\(what): \(String(describing: outcome.error))")
                continue
            }
            XCTAssertEqual(named.path, document.path, what)
        }
        let linked = library.newURL(for: "Linked")
        try library.write(song(), to: linked)
        let document = linked.appendingPathComponent(ProjectLibrary.documentName)
        try FileManager.default.removeItem(at: document)
        try FileManager.default.createSymbolicLink(at: document, withDestinationURL: keptDocument)
        XCTAssertEqual(try library.read(linked), song())
    }

    func testSavingOverAPipeNeitherBlocksNorKeepsItAsTheSpareCopy() throws {
        let (library, directory) = library()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = library.newURL(for: "Pipe save")
        try library.write(song(), to: url)
        let document = url.appendingPathComponent(ProjectLibrary.documentName)
        try makePipe(at: document)
        let outcome = Outcome(), project = song()
        returnsQuickly(document) {
            do { try library.write(project, to: url); outcome.threw = false } catch { outcome.threw = true }
        }
        XCTAssertEqual(outcome.threw, false)
        XCTAssertEqual(try library.read(url), song())
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathComponent(ProjectLibrary.previousDocumentName).path))
    }

    func testSavingOverAHugeDocumentDoesNotReadIt() throws {
        let (library, directory) = library()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = library.newURL(for: "Huge save")
        try library.write(song(), to: url)
        let document = url.appendingPathComponent(ProjectLibrary.documentName)
        let handle = try FileHandle(forWritingTo: document)
        try handle.truncate(atOffset: UInt64(ProjectCodec.maximumDocumentBytes) * 32)
        try handle.close()
        XCTAssertThrowsError(try ProjectLibrary.boundedContents(of: document)) { error in
            guard case .tooLarge = error as? ProjectCodec.DecodeError else { return XCTFail("\(error)") }
        }
        // Reading the 2 GiB of the old document took 1.56 s on Linux and 2.3 s on the macOS runner
        // (18.12.2026, before the save asked the size first); the save without that read takes milliseconds.
        // Half a second leaves the save a wide margin and still catches the read on both. A machine fast
        // enough to read 2 GiB in less would let a regression pass here, never fail a correct save.
        let start = Date()
        try library.write(song(), to: url)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "the save read the old document")
        XCTAssertEqual(try library.read(url), song())
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathComponent(ProjectLibrary.previousDocumentName).path))
    }
}
