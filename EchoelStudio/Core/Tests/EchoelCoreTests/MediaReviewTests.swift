import Foundation
import XCTest
@testable import EchoelCore

final class MediaReviewTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testWindowIncludesTheFirstSoundPastTheOldCeiling() throws {
        let root = try folder()
        let files = MediaBrowser.SampleWindow.limit + 3
        for i in 0..<files { try Data([1]).write(to: root.appendingPathComponent("Sound \(i).wav")) }
        let first = MediaBrowser.SampleWindow().read(in: root, cancelled: { false }, isAudio: { _ in true },
                                                     header: { _ in (1, 48_000) })
        let second = MediaBrowser.SampleWindow(page: 1).read(in: root, cancelled: { false }, isAudio: { _ in true },
                                                             header: { _ in (1, 48_000) })
        XCTAssertTrue(first.capped)
        XCTAssertFalse(second.capped)
        XCTAssertEqual(second.items.count, 3)
        XCTAssertEqual(Set((first.items + second.items).map(\.id)).count, files)
    }

    func testNameScanOpensOnlyMatchingAudioSkipsLinksAndCancels() throws {
        let root = try folder()
        let path = root.appendingPathComponent("Drúms", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let sound = path.appendingPathComponent("Elbe.wav")
        try Data([1]).write(to: sound)
        try Data([1]).write(to: path.appendingPathComponent("Bus.wav"))
        try FileManager.default.createSymbolicLink(at: path.appendingPathComponent("Elbe alias.wav"), withDestinationURL: sound)
        let request = MediaBrowser.SampleWindow(search: " elbe drums ")
        var opened = 0
        let result = request.read(in: root, cancelled: { false }, isAudio: { _ in true }) { _ in
            opened += 1
            return (0.25, 44_100)
        }
        XCTAssertEqual(result.items.map(\.name), ["Elbe"])
        XCTAssertEqual(opened, 1)
        let cancelled = request.read(in: root, cancelled: { true }, isAudio: { _ in true }) { _ in
            XCTFail("Cancelled before the first header")
            return nil
        }
        XCTAssertTrue(cancelled.items.isEmpty)
    }

    func testRuleReevaluatesTheCurrentIndexWithoutChangingIt() {
        let rule = MediaBrowser.Rule(query: "Elbe", kind: .audio, category: .timed, sort: .name, window: .init())
        let source = [MediaBrowser.Item(id: "a", name: "Elbe 2", kind: .audio, origin: .imported),
                      MediaBrowser.Item(id: "b", name: "Elbe 1", kind: .audio, origin: .imported),
                      MediaBrowser.Item(id: "c", name: "Elbe", kind: .video, origin: .imported)]
        XCTAssertTrue(rule.apply(to: source, analysis: [:]).isEmpty)
        let readings = ["a": MediaBrowser.Analysis(bpm: 120), "b": MediaBrowser.Analysis(bpm: 150)]
        XCTAssertEqual(rule.apply(to: source, analysis: readings).map(\.id), ["b", "a"])
        XCTAssertEqual(source.map(\.id), ["a", "b", "c"])
    }

    func testFindsByteCopiesOnceWithoutRemovingDifferentTakes() throws {
        let root = try folder()
        let files = ["a.wav", "b.wav", "c.wav", "d.wav", "missing.wav"].map { root.appendingPathComponent($0) }
        var content = Data(repeating: 1, count: 540_000)
        try content.write(to: files[0])
        try content.write(to: files[1])
        content[content.count - 1] = 0
        try content.write(to: files[2])
        try Data([1]).write(to: files[3])
        let paths = (files + [files[1]]).enumerated().map { (id: String($0.offset), url: $0.element) }
        let result = try MediaBrowser.copies(of: files[0], among: paths)
        XCTAssertEqual(result.ids, ["1"])
        XCTAssertEqual(result.unavailable, 1)
        XCTAssertEqual(try Data(contentsOf: files[2]), content)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 4)
        XCTAssertThrowsError(try MediaBrowser.copies(of: files[4], among: paths))
    }

    func testForwardCursorRechecksOnlyTheBoundaryAndRefreshDropsIt() throws {
        let root = try folder()
        let n = MediaBrowser.SampleWindow.limit
        for i in 0..<(n + 4) { try Data([1]).write(to: root.appendingPathComponent("Sound \(i).wav")) }
        let pages = MediaBrowser.SamplePages()
        var calls = 0
        func page(_ number: Int, search: String = "") -> [MediaBrowser.Item] {
            pages.read(.init(search: search, page: number), in: root, cancelled: { false },
                       isAudio: { _ in true }) { _ in calls += 1; return (1, 48_000) }.items
        }
        let first = page(0)
        XCTAssertEqual(first.count, n)
        let rest = page(1)
        XCTAssertEqual(calls, n + 5)
        XCTAssertEqual(Set((first + rest).map(\.id)).count, n + 4)
        _ = page(0)
        XCTAssertTrue(page(1, search: "NotThere").isEmpty)
        _ = page(0)
        try Data([1]).write(to: root.appendingPathComponent("Added.wav"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                                              ofItemAtPath: root.path)
        calls = 0
        XCTAssertEqual(page(1).count, 5)
        XCTAssertEqual(calls, n + 5)
    }

    func testCancelledWalkAndBadHeadersExposeNoPartialSuccess() throws {
        let root = try folder()
        for name in ["a", "b", "c"] { try Data([1]).write(to: root.appendingPathComponent(name)) }
        let pages = MediaBrowser.SamplePages()
        var cancelled = false
        let stopped = pages.read(.init(), in: root, cancelled: { cancelled }, isAudio: { _ in true }) { _ in
            cancelled = true
            return (1, 48_000)
        }
        XCTAssertTrue(stopped.items.isEmpty)
        XCTAssertFalse(stopped.capped)
        let fresh = pages.read(.init(), in: root, cancelled: { false }, isAudio: { _ in true }) { url in
            switch url.lastPathComponent {
            case "a": return (.nan, 48_000)
            case "b": return (-1, 48_000)
            default: return (1, 48_000)
            }
        }
        XCTAssertEqual(fresh.items.map(\.name), ["c"])
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        XCTAssertTrue(pages.read(.init(), in: alias, cancelled: { false }, isAudio: { _ in true }) { _ in
            XCTFail("Do not follow a linked root")
            return nil
        }.items.isEmpty)
    }
}
