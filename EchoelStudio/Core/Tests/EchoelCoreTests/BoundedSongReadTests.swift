import Foundation
import XCTest
@testable import EchoelCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A song package comes from outside (Files, AirDrop, a sync service). Its document is read only
/// when it is a regular file no longer than a song can be. What a plain read does with a named pipe
/// is up to Foundation (on Linux it refuses one at once; Apple's platforms are not measured), and a
/// huge file was pulled into memory before any size check (audit F3, 2026-12-09). The library now
/// asks the kind and the length first. Opening, saving over and listing a song all go through the
/// same bounded read.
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

    /// Replaces the package's document with a named pipe. Nothing writes to it, so a read that opens
    /// it without O_NONBLOCK waits until `returnsQuickly` releases it.
    private func makePipe(at document: URL) throws {
        try FileManager.default.removeItem(at: document)
        XCTAssertEqual(mkfifo(document.path, 0o600), 0, "mkfifo")
    }

    /// Runs `body` on a worker and fails when it has not returned within two seconds. A read that
    /// blocks on the pipe is released afterwards by opening the pipe's write end once, and the worker
    /// is waited for again, so the tests after this one do not run beside it. A semaphore, because a
    /// second XCTWaiter wait on an expectation that already timed out stops the whole test process on
    /// Linux (counter-review of 18.12.2026).
    private func returnsQuickly(_ document: URL, _ body: @escaping @Sendable () -> Void) {
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread { body(); done.signal() }
        if done.wait(timeout: .now() + 2) == .timedOut {
            XCTFail("the read blocked on a named pipe")
            let fd = open(document.path, O_WRONLY | O_NONBLOCK)
            if fd >= 0 { close(fd) }
            _ = done.wait(timeout: .now() + 2)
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
    /// whatever Foundation's plain read did with the pipe or the folder. A link is followed when reading.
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
        // Before the save asked the length first, this test took 1.56 s on Linux and 2.3 s on the macOS
        // runner (18.12.2026), almost all of it reading the 2 GiB of the old document; a counter-review
        // measured that save alone at 1.09 to 1.42 s on Linux. The save without the read took at most 6 ms
        // on a quiet machine and 0.13 s while four other writers synced to disk. Half a second sits
        // between the two. A machine fast enough to read 2 GiB in less would let a regression pass here.
        let start = Date()
        try library.write(song(), to: url)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "the save read the old document")
        XCTAssertEqual(try library.read(url), song())
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathComponent(ProjectLibrary.previousDocumentName).path))
    }

    /// A document that is a link is measured by what the link names. Before this change the length was
    /// asked of the link itself, on Linux the few bytes of the path it holds, and the read then went
    /// through it to the whole file. Measured 18.12.2026: with the length asked of the link again, this
    /// test failed and the other four passed.
    func testALinkToAHugeFileIsMeasuredByWhatItNames() throws {
        let (library, directory) = library()
        defer { try? FileManager.default.removeItem(at: directory) }
        let elsewhere = directory.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let huge = elsewhere.appendingPathComponent("huge.json")
        XCTAssertTrue(FileManager.default.createFile(atPath: huge.path, contents: nil))
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: UInt64(ProjectCodec.maximumDocumentBytes) * 32)
        try handle.close()
        let url = library.newURL(for: "Huge link")
        try library.write(song(), to: url)
        let document = url.appendingPathComponent(ProjectLibrary.documentName)
        try FileManager.default.removeItem(at: document)
        try FileManager.default.createSymbolicLink(at: document, withDestinationURL: huge)
        XCTAssertThrowsError(try ProjectLibrary.boundedContents(of: document)) { error in
            guard case .tooLarge = error as? ProjectCodec.DecodeError else { return XCTFail("\(error)") }
        }
        let start = Date()
        try library.write(song(), to: url)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "the save read the file the link names")
        XCTAssertEqual(try library.read(url), song())
        // The save replaced the link with the song's own document; what the link named is left as it was.
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: huge.path)[.size] as? UInt64, UInt64(ProjectCodec.maximumDocumentBytes) * 32)
    }
}
