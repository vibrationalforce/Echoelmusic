import Foundation
import XCTest
@testable import EchoelCore

/// The local log the musician exports: what a line holds, what a run keeps, where it stops.
final class DiagnosticLogTests: XCTestCase {

    func testFlowRestartKeepsNumericTempoOutOfBothRuns() throws {
        let url = try folder().appendingPathComponent("flow.log")
        let old = log(at: url)
        old.begin(version: "1", build: "7")
        old.note("tempo: flow step", because: "up")
        let previous = old.text() + "2026-11-27T10:27:00.000Z  tempo: flow tempo=81.875\n"
        try Data(previous.utf8).write(to: url, options: .atomic)
        let next = log(at: url)
        XCTAssertFalse(next.text().contains("81.875"))
        XCTAssertTrue(next.text().hasSuffix("  tempo: flow\n"))
        next.begin(version: "1", build: "8")
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("81.875"))
        XCTAssertEqual(next.note("tempo: flow", [("tempo", 97.625)]), "tempo: flow")
        XCTAssertEqual(next.note("transport", [("tempo", 120)]), "transport tempo=120")
        let shared = next.text()
        XCTAssertTrue(shared.contains("tempo: flow step (up)"))
        XCTAssertEqual(shared.components(separatedBy: "  tempo: flow\n").count, 3)
        XCTAssertFalse(shared.contains("81.875"))
        XCTAssertFalse(shared.contains("97.625"))
        XCTAssertFalse(shared.contains("flow tempo="))
    }

    private static let moment = Date(timeIntervalSince1970: 1_792_718_100.25)

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func log(at url: URL, capacity: Int = 256 * 1024) -> DiagnosticLog {
        DiagnosticLog(url: url, capacity: capacity, clock: { DiagnosticLogTests.moment })
    }

    /// A clock the test moves by hand, for the seconds a moment is written with.
    private final class Hands: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Date

        init(_ start: Date) { current = start }

        var now: Date {
            lock.lock()
            defer { lock.unlock() }
            return current
        }

        func advance(by seconds: TimeInterval) {
            lock.lock()
            defer { lock.unlock() }
            current += seconds
        }
    }

    func testARunStartsWithItsVersionAndBuild() throws {
        let url = try folder().appendingPathComponent("Diagnostics/Echoel diagnostics.log")
        let diagnostics = log(at: url)
        diagnostics.begin(version: "11.0.0", build: "10023")
        XCTAssertEqual(diagnostics.text(),
                       "== latest run ==\n2026-10-23T01:15:00.250Z  app: launch v11.0.0 (10023), times in UTC\n",
                       "the folder is made, and the first line names the build")
    }

    func testAVersionThatIsNotDigitsAndDotsIsAQuestionMark() throws {
        let diagnostics = log(at: try folder().appendingPathComponent("a.log"))
        diagnostics.begin(version: "11.0 My Song", build: "")
        let text = diagnostics.text()
        XCTAssertTrue(text.contains("app: launch v? (?), times in UTC"), text)
        XCTAssertFalse(text.contains("Song"))
    }

    func testANoteIsInTheFileBeforeItReturns() throws {
        let url = try folder().appendingPathComponent("a.log")
        let diagnostics = log(at: url)
        diagnostics.begin(version: "11.0.0", build: "1")
        let attach = diagnostics.note("graph: attach source node", [("Hz", 48_000), ("ch", 2)])
        XCTAssertEqual(attach, "graph: attach source node Hz=48000 ch=2")
        XCTAssertEqual(diagnostics.note("engine: rebuilding", because: "interruption ended"),
                       "engine: rebuilding (interruption ended)")
        XCTAssertEqual(diagnostics.note("engine: trying again", [("s", 0.25), ("odd", .nan)]),
                       "engine: trying again s=0.25 odd=nan")
        // Read past the log, as the next launch would after a crash: nothing waits in a buffer.
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(Array(lines.suffix(3)), [
            "2026-10-23T01:15:00.250Z  graph: attach source node Hz=48000 ch=2",
            "2026-10-23T01:15:00.250Z  engine: rebuilding (interruption ended)",
            "2026-10-23T01:15:00.250Z  engine: trying again s=0.25 odd=nan",
        ])
    }

    func testANewRunKeepsTheLastRunAndDropsTheOneBefore() throws {
        let url = try folder().appendingPathComponent("a.log")
        let first = log(at: url)
        first.begin(version: "11.0.0", build: "1")
        first.note("run one")
        // A run that ended without closing anything, as a crash ends it.
        let second = log(at: url)
        second.begin(version: "11.0.0", build: "2")
        second.note("run two")
        let third = log(at: url)
        third.begin(version: "11.0.0", build: "3")
        third.note("run three")
        let text = third.text()
        XCTAssertFalse(text.contains("run one"), "two runs back is gone")
        let previous = try XCTUnwrap(text.range(of: DiagnosticLog.runBeforeHeader + "\n"))
        let this = try XCTUnwrap(text.range(of: DiagnosticLog.latestRunHeader + "\n"))
        XCTAssertLessThan(previous.lowerBound, this.lowerBound)
        XCTAssertTrue(text[previous.upperBound..<this.lowerBound].contains("app: launch v11.0.0 (2)"))
        XCTAssertTrue(text[previous.upperBound..<this.lowerBound].contains("run two"))
        XCTAssertTrue(text[this.upperBound...].contains("run three"))
        XCTAssertEqual(text.components(separatedBy: DiagnosticLog.latestRunHeader).count, 2, "one header for the latest run")
    }

    func testReportShowsAcceptedLoopBarsAndKeepsTheExactTicksInTheLog() throws {
        let url = try folder().appendingPathComponent("loop.log")
        let diagnostics = log(at: url)
        diagnostics.begin(version: "1.0", build: "1")
        XCTAssertFalse(DiagnosticReport(log: diagnostics.text()).markdown.contains("Last loop range selected"))
        // Five 4/4 bars then three 7/8 bars, at 960 ticks per quarter.
        let meter = MeterMap(signature: .common, changes: [.init(tick: 19_200, signature: TimeSignature(7, 8))])
        diagnostics.noteArrangementLoop(15_360..<29_280, meter: meter, source: "editor")
        let first = DiagnosticReport(log: diagnostics.text())
        XCTAssertEqual(first.latest.lastLoopSelection, "Bars 5–8")
        XCTAssertEqual(first.lines.last?.reason, "editor")
        XCTAssertEqual(first.lines.last?.fields, ["firstBar": "5", "lastBar": "8",
                                                  "startTick": "15360", "endTickExclusive": "29280"])
        diagnostics.begin(version: "1.0", build: "2")
        diagnostics.noteArrangementLoop(19_200..<22_560, meter: meter, source: "strip")
        XCTAssertEqual(DiagnosticReport(log: diagnostics.text()).latest.lastLoopSelection, "Bar 6")
        diagnostics.noteArrangementLoop(nil, meter: meter, source: "strip")
        let second = DiagnosticReport(log: diagnostics.text())
        XCTAssertEqual(second.lines.last?.fields, ["whole": "1"])
        XCTAssertEqual(second.lines.last?.reason, "strip")
        XCTAssertTrue(second.markdown.contains("| Last loop range selected | Whole song | Bars 5–8 |"))
    }

    func testARunStopsAtItsCapacityWithOneLastLine() throws {
        let url = try folder().appendingPathComponent("a.log")
        let capacity = 1024
        let diagnostics = log(at: url, capacity: capacity)
        diagnostics.begin(version: "11.0.0", build: "1")
        for _ in 0..<100 {
            XCTAssertEqual(diagnostics.note("route: change", [("reason", 2)]), "route: change reason=2",
                           "the line still reaches os_log")
        }
        let text = diagnostics.text()
        XCTAssertLessThanOrEqual(text.utf8.count, capacity)
        XCTAssertTrue(text.hasSuffix("2026-10-23T01:15:00.250Z  " + DiagnosticLog.fullLine + "\n"), "with its time")
        XCTAssertEqual(text.components(separatedBy: DiagnosticLog.fullLine).count, 2, "said once")
        // Two full runs stay bounded too.
        let next = log(at: url, capacity: capacity)
        next.begin(version: "11.0.0", build: "2")
        for _ in 0..<100 { next.note("route: change", [("reason", 2)]) }
        XCTAssertLessThanOrEqual(next.text().utf8.count, 2 * capacity + DiagnosticLog.runBeforeHeader.utf8.count + 1)
    }

    private enum NamedError: Error, LocalizedError {
        case gone(String)
        case unreadable(String)
        var errorDescription: String? {
            switch self {
            case .gone(let name), .unreadable(let name): return "The song \(name) could not be read."
            }
        }
    }

    func testAnErrorIsWrittenByDomainAndCodeNeverByItsDescription() throws {
        let diagnostics = log(at: try folder().appendingPathComponent("a.log"))
        diagnostics.begin(version: "11.0.0", build: "1")
        let error = NamedError.unreadable("My Secret Song")
        let line = diagnostics.note("record: writing failed", error: error)
        XCTAssertEqual(line, "record: writing failed error=\(DiagnosticLog.domain(error._domain)) code=\(error._code)")
        XCTAssertTrue(line.contains("NamedError"), line)
        XCTAssertFalse(diagnostics.text().contains("Secret"), "a description can carry a name")
    }

    /// A crash or a lost battery can cut the last line inside a character; the run before it is
    /// still what the next file carries (review 008, round 1).
    func testABrokenByteDoesNotCostTheRunBefore() throws {
        let url = try folder().appendingPathComponent("a.log")
        var bytes = Data((DiagnosticLog.latestRunHeader + "\n2026-10-23T01:14:59.000Z  engine: start\n"
            + "2026-10-23T01:15:00.000Z  graph: connect source ").utf8)
        bytes.append(contentsOf: [0xE2, 0x86])   // the first two bytes of "→", the third never came
        try bytes.write(to: url)
        let diagnostics = log(at: url)
        diagnostics.begin(version: "11.0.0", build: "2")
        let text = diagnostics.text()
        let before = try XCTUnwrap(text.range(of: DiagnosticLog.runBeforeHeader + "\n"))
        let latest = try XCTUnwrap(text.range(of: DiagnosticLog.latestRunHeader + "\n"))
        XCTAssertTrue(text[before.upperBound..<latest.lowerBound].contains("engine: start"), text)
        XCTAssertTrue(text[before.upperBound..<latest.lowerBound].contains("graph: connect source"), "the cut line keeps what it has")
    }

    /// Only lines in the log's own shape move on: a line someone added to the file in Files does
    /// not reach the next file the musician shares.
    func testOnlyTheLogsOwnLinesAreCarriedOver() throws {
        let url = try folder().appendingPathComponent("a.log")
        try Data((DiagnosticLog.latestRunHeader + "\n2026-10-23T01:14:59.000Z  engine: start\n"
            + "My Secret Song\n2026-10-23T01:15:00.000Z  engine: stop for configure input=0\n").utf8).write(to: url)
        let diagnostics = log(at: url)
        diagnostics.begin(version: "11.0.0", build: "2")
        let text = diagnostics.text()
        XCTAssertFalse(text.contains("Secret"))
        XCTAssertTrue(text.contains("2026-10-23T01:14:59.000Z  engine: start\n2026-10-23T01:15:00.000Z  engine: stop"), text)
    }

    /// A file far larger than two runs is read only at its end, and what it carries over fits one run.
    func testAnOversizedFileIsReadOnlyAtItsEnd() throws {
        let url = try folder().appendingPathComponent("a.log")
        let capacity = 1024
        var junk = String(repeating: "x", count: 40 * capacity)
        junk += "\n" + DiagnosticLog.latestRunHeader + "\n"
        // About 1,500 bytes: more than one run may carry, less than the end the log reads.
        for index in 0..<30 { junk += "2026-10-23T01:15:00.000Z  route: change reason=\(index)\n" }
        try Data(junk.utf8).write(to: url)
        let diagnostics = log(at: url, capacity: capacity)
        diagnostics.begin(version: "11.0.0", build: "2")
        let text = diagnostics.text()
        XCTAssertTrue(text.contains("route: change reason=29\n"), "the newest lines come over")
        XCTAssertFalse(text.contains("reason=0\n"), "the oldest do not fit")
        XCTAssertFalse(text.contains("reason=9\n"), "the oldest do not fit")
        XCTAssertFalse(text.contains("xxx"))
        XCTAssertLessThanOrEqual(text.utf8.count, 2 * capacity + DiagnosticLog.runBeforeHeader.utf8.count + 1)
    }

    /// The next launch reads only the end of the file: a run header and a line far before it, past
    /// what two runs can take, are never read (review 010, round 1 — the oversize test could not
    /// tell a tail read from a whole-file read).
    func testOnlyTheEndOfTheFileIsRead() throws {
        let url = try folder().appendingPathComponent("a.log")
        let capacity = 1024
        var text = DiagnosticLog.latestRunHeader + "\n2026-10-23T01:14:00.000Z  early: line\n"
        text += String(repeating: "x", count: 40 * capacity) + "\n"
        try Data(text.utf8).write(to: url)
        let diagnostics = log(at: url, capacity: capacity)
        diagnostics.begin(version: "11.0.0", build: "2")
        XCTAssertFalse(diagnostics.text().contains("early: line"))
        XCTAssertTrue(diagnostics.text().hasPrefix(DiagnosticLog.latestRunHeader + "\n"))
    }

    /// An error domain is a developer's string; whatever it holds, the line stays one line.
    func testAnErrorDomainStaysOneShortLine() throws {
        let diagnostics = log(at: try folder().appendingPathComponent("a.log"))
        diagnostics.begin(version: "11.0.0", build: "1")
        let odd = NSError(domain: "bad\ndomain (with) spaces", code: 7)
        XCTAssertEqual(diagnostics.note("engine: configure failed", error: odd),
                       "engine: configure failed error=bad_domain__with__spaces code=7")
        let long = NSError(domain: String(repeating: "a", count: 100), code: 1)
        XCTAssertEqual(diagnostics.note("engine: configure failed", error: long),
                       "engine: configure failed error=\(String(repeating: "a", count: 64)) code=1")
        XCTAssertEqual(diagnostics.text().split(separator: "\n").count, 4, "header, launch and two lines")
    }

    func testALogItCannotWriteStaysSilent() throws {
        let blocker = try folder().appendingPathComponent("not a folder")
        try Data("x".utf8).write(to: blocker)
        let diagnostics = log(at: blocker.appendingPathComponent("a.log"))
        diagnostics.begin(version: "11.0.0", build: "1")
        XCTAssertEqual(diagnostics.note("engine: start"), "engine: start")
        XCTAssertEqual(diagnostics.text(), "")
    }

    func testANoteBeforeTheRunBeganIsDropped() throws {
        let url = try folder().appendingPathComponent("a.log")
        let diagnostics = log(at: url)
        diagnostics.note("engine: start")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    /// A moment a run has once — its first sound, its first note — is one line with the seconds
    /// since the run began, however often the app comes past it; the next run has its own.
    func testAMomentIsWrittenOnceARunWithTheSecondsSinceTheLaunch() throws {
        let url = try folder().appendingPathComponent("a.log")
        let hands = Hands(Self.moment)
        let diagnostics = DiagnosticLog(url: url, clock: { hands.now })
        hands.advance(by: 7)
        diagnostics.begin(version: "11.0.0", build: "1")
        hands.advance(by: 95.25)
        XCTAssertEqual(diagnostics.milestone("launch: first sound"), 95.25, "from the run's begin, not from the log's making")
        hands.advance(by: 10)
        XCTAssertNil(diagnostics.milestone("launch: first sound"), "once a run")
        XCTAssertEqual(diagnostics.milestone("launch: first note"), 105.25, "each moment has its own once")
        let text = diagnostics.text()
        XCTAssertTrue(text.contains("2026-10-23T01:16:42.500Z  launch: first sound s=95.25\n"), text)
        XCTAssertTrue(text.contains("2026-10-23T01:16:52.500Z  launch: first note s=105.25\n"), text)
        XCTAssertEqual(text.components(separatedBy: "launch: first sound").count, 2, "one line")

        hands.advance(by: 20)
        diagnostics.begin(version: "11.0.0", build: "2")
        hands.advance(by: 3)
        XCTAssertEqual(diagnostics.milestone("launch: first sound"), 3, "the next run has its own, counted from its begin")
        let next = diagnostics.text()
        let latest = try XCTUnwrap(next.range(of: DiagnosticLog.latestRunHeader + "\n"))
        let before = try XCTUnwrap(next.range(of: DiagnosticLog.runBeforeHeader + "\n"))
        XCTAssertTrue(next[latest.upperBound...].contains("  launch: first sound s=3\n"), next)
        XCTAssertTrue(next[before.upperBound..<latest.lowerBound].contains("  launch: first sound s=95.25\n"), next)
    }

    func testAMomentBeforeTheRunBeganIsNotWritten() throws {
        let url = try folder().appendingPathComponent("a.log")
        let diagnostics = log(at: url)
        XCTAssertNil(diagnostics.milestone("launch: first sound"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testAFileThisLogDidNotWriteIsNotCarriedOver() throws {
        let url = try folder().appendingPathComponent("a.log")
        try Data("someone else's text\n".utf8).write(to: url)
        let diagnostics = log(at: url)
        diagnostics.begin(version: "11.0.0", build: "1")
        XCTAssertTrue(diagnostics.text().hasPrefix(DiagnosticLog.latestRunHeader + "\n"))
        XCTAssertFalse(diagnostics.text().contains("someone"))
    }

    func testTheTimeIsUTCToTheMillisecond() {
        XCTAssertEqual(DiagnosticLog.timestamp(Self.moment), "2026-10-23T01:15:00.250Z")
        XCTAssertEqual(DiagnosticLog.timestamp(Date(timeIntervalSince1970: 951_782_400)), "2000-02-29T00:00:00.000Z")
        XCTAssertEqual(DiagnosticLog.timestamp(Date(timeIntervalSince1970: -1.5)), "1969-12-31T23:59:58.500Z")
        XCTAssertEqual(DiagnosticLog.timestamp(Date(timeIntervalSince1970: 0)), "1970-01-01T00:00:00.000Z")
    }
}
