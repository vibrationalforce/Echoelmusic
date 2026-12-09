// SOURCE-TEXT SCAN: checks the typed app manifest consumed by Xcode. Background playback needs a device run.
import Foundation
import XCTest

final class TheStudioAppDeclaresAudioAsABackgroundModeTests: XCTestCase {
    func testTheStudioAppDeclaresAudioAsABackgroundMode() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = root.appendingPathComponent("EchoelStudio")
        guard FileManager.default.fileExists(atPath: app.path) else { throw XCTSkip("Studio source tree unavailable") }
        let data = try Data(contentsOf: app.appendingPathComponent("Support/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        let keys = try XCTUnwrap(plist as? [String: Any])
        let modes = try XCTUnwrap(keys["UIBackgroundModes"] as? [String], "The app plist must supply an array of background modes")
        XCTAssertTrue(modes.contains("audio"), "An active music session needs the audio background mode")
    }
}
