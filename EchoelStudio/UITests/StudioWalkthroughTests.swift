import UIKit
import XCTest

/// The walkthrough for the CI (F35; Michael 2026-12-02, "agent testing team"): every view of the
/// bar opens and the app keeps running, the song plays and stops, and a picture of each view is
/// kept for the session that reviews the run. No target builds it yet; it runs once the CI carries
/// a UI test target (`EchoelStudio/RELEASE` says so). It runs in the iOS Simulator only. Sound,
/// latency, Bluetooth, haptics and how a touch feels stay with a device.
final class StudioWalkthroughTests: XCTestCase {
    /// The views of the bar in its order (`SurfaceBar.items`), as their cells are identified.
    private static let surfaces = ["instrument", "tracks", "arrange", "session", "mixer", "field", "cycles"]

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testEveryViewOfTheBarOpensAndTheAppKeepsRunning() throws {
        let app = XCUIApplication()
        let launched = Date()
        app.launch()
        let pictures = Pictures(test: "walkthrough")
        XCTAssertTrue(app.buttons["surface.tracks"].waitForExistence(timeout: 30), "the bar of views did not appear")
        pictures.keep(app, named: "00-launch", in: self)
        for (index, surface) in Self.surfaces.enumerated() {
            let cell = app.buttons["surface.\(surface)"]
            XCTAssertTrue(cell.waitForExistence(timeout: 10), "the bar has no cell for \(surface)")
            cell.tap()
            XCTAssertTrue(waitUntil(timeout: 10) { cell.isSelected }, "\(surface) was not chosen after a tap")
            XCTAssertEqual(app.state, .runningForeground, "the app left the foreground on \(surface)")
            pause(1.5)
            pictures.keep(app, named: String(format: "%02d-%@", index + 1, surface), in: self)
        }
        if isPad(app) {
            XCUIDevice.shared.orientation = .landscapeLeft
            pause(2)
            XCTAssertEqual(app.state, .runningForeground, "the app left the foreground after turning")
            pictures.keep(app, named: "08-landscape", in: self)
            XCUIDevice.shared.orientation = .portrait
            pause(1)
        }
        settle(since: launched)
        XCTAssertEqual(app.state, .runningForeground, "the app did not stay in the foreground")
        pictures.note("walkthrough: \(Self.surfaces.count) views opened")
    }

    /// Play turns into Stop and back. A simulator without an audio device cannot start the engine;
    /// then the app must offer Restart Audio instead of a Play that does nothing, and the note says
    /// which of the two this run saw.
    @MainActor
    func testTheSongPlaysAndStopsOrTheAppOffersToRestartAudio() throws {
        let app = XCUIApplication()
        let launched = Date()
        app.launch()
        let pictures = Pictures(test: "transport")
        let arrange = app.buttons["surface.arrange"]
        XCTAssertTrue(arrange.waitForExistence(timeout: 30), "the bar of views did not appear")
        arrange.tap()
        let play = app.buttons["transport.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 10), "the transport has no Play button")
        // The button stays disabled until the audio runs or has stalled.
        _ = waitUntil(timeout: 20) { play.isEnabled }
        if play.label == "Restart Audio" {
            pictures.keep(app, named: "01-restart-audio", in: self)
            pictures.note("transport: no audio in this simulator, the app offers Restart Audio")
            settle(since: launched)
            return
        }
        XCTAssertTrue(play.isEnabled, "Play stayed disabled for 20 s: the audio neither ran nor stalled")
        XCTAssertEqual(play.label, "Play")
        play.tap()
        XCTAssertTrue(waitUntil(timeout: 10) { play.label == "Stop" }, "the song did not start")
        pause(3)
        XCTAssertEqual(app.state, .runningForeground, "the app left the foreground while playing")
        pictures.keep(app, named: "01-playing", in: self)
        play.tap()
        XCTAssertTrue(waitUntil(timeout: 10) { play.label == "Play" }, "the song did not stop")
        pictures.keep(app, named: "02-stopped", in: self)
        pictures.note("transport: played for 3 s and stopped")
        settle(since: launched)
    }

    // MARK: - Helpers

    /// Asks again every quarter second until `condition` holds or `timeout` seconds have passed.
    @MainActor
    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return false }
            pause(0.25)
        }
        return true
    }

    private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    /// A launch counts as healthy after `LaunchRecord.steadySeconds` (10 s). Ending a test sooner
    /// would make the next launch count a death, and two in a row open the safe start.
    private func settle(since launched: Date) {
        let rest = 12 - Date().timeIntervalSince(launched)
        if rest > 0 { pause(rest) }
    }

    @MainActor
    private func isPad(_ app: XCUIApplication) -> Bool {
        let size = app.windows.firstMatch.frame.size
        return Swift.min(size.width, size.height) >= 700
    }
}

/// Where the pictures of a run go: the folder the CI names (`TEST_RUNNER_ECHOEL_SHOTS`, which
/// reaches the runner as `ECHOEL_SHOTS`), else the host's home seen from the simulator, else the
/// runner's temporary folder. Each picture also goes into the result bundle, with the view's
/// accessibility tree beside it as text, so a reviewer can read what the picture shows.
private struct Pictures {
    let folder: URL

    init(test: String) {
        let environment = ProcessInfo.processInfo.environment
        let base: URL
        if let named = environment["ECHOEL_SHOTS"], !named.isEmpty {
            base = URL(fileURLWithPath: named, isDirectory: true)
        } else if let home = environment["SIMULATOR_HOST_HOME"], !home.isEmpty {
            base = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("echoel-shots", isDirectory: true)
        } else {
            base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("echoel-shots", isDirectory: true)
        }
        folder = base.appendingPathComponent(test, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    @MainActor
    func keep(_ app: XCUIApplication, named name: String, in test: XCTestCase) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? png.write(to: folder.appendingPathComponent(name + ".png"))
        let tree = String(app.debugDescription.prefix(400_000))
        try? Data(tree.utf8).write(to: folder.appendingPathComponent(name + ".txt"))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        test.add(attachment)
    }

    func note(_ line: String) {
        try? Data((line + "\n").utf8).write(to: folder.appendingPathComponent("result.txt"))
    }
}
