import Foundation
import XCTest

/// GM76 B (2026-11-19): 1.0 does not ask for Apple Health. App Review reads HealthKit as a
/// health-and-fitness API (guideline 2.5.1), and Echoelmusic has no fitness feature; a pulse that
/// moves sound comes from the chest strap or the camera. These read the app's own files, because
/// the app target does not build on Linux: the entitlement is gone, every HealthKit line sits
/// behind the `ECHOEL_APPLE_HEALTH` flag, no build setting turns that flag on, and the menu hides
/// the source unless it is offered. Bringing Apple Health back is one deliberate change to all of
/// them, after a device has shown the source.
final class TheFirstReleaseAsksForNoHealthDataTests: XCTestCase {
    /// `EchoelStudio/Core/Tests/EchoelCoreTests/<this file>` → the repository root.
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func text(_ path: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let url = Self.root.appendingPathComponent(path)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            XCTFail("\(path) is missing; this guard reads it", file: file, line: line)
            throw CocoaError(.fileNoSuchFile)
        }
        return text
    }

    func testTheAppCarriesNoHealthKitEntitlement() throws {
        let entitlements = try text("EchoelStudio/Support/App/EchoelStudio.entitlements")
        XCTAssertTrue(entitlements.contains("<key>com.apple.security.application-groups</key>"),
                      "the entitlements file no longer reads as the one this guard means")
        XCTAssertFalse(entitlements.contains("<key>com.apple.developer.healthkit"),
                       "1.0 asks for no Health data (GM76 B); the HealthKit entitlement is back")
    }

    func testEveryHealthKitLineSitsBehindTheFlag() throws {
        let source = try text("EchoelStudio/App/Body/HealthHeartRate.swift")
        let conditions = source.split(separator: "\n").filter { $0.contains("canImport(HealthKit)") }
        XCTAssertFalse(conditions.isEmpty, "HealthHeartRate.swift no longer names HealthKit; this guard matches nothing")
        for condition in conditions {
            XCTAssertTrue(condition.contains("ECHOEL_APPLE_HEALTH"),
                          "HealthKit compiles without the flag here: \(condition.trimmingCharacters(in: .whitespaces))")
        }
        var unguarded: [String] = []
        for path in try appSources() where path != "EchoelStudio/App/Body/HealthHeartRate.swift" {
            let file = try text(path)
            if file.contains("import HealthKit") || file.contains("HKHealthStore") { unguarded.append(path) }
        }
        XCTAssertEqual(unguarded, [], "HealthKit is used outside HealthHeartRate.swift")
    }

    func testNoBuildSettingTurnsTheFlagOn() throws {
        let project = try text("EchoelStudio/project.yml")
        XCTAssertFalse(project.contains("ECHOEL_APPLE_HEALTH"),
                       "a build setting turns Apple Health on; 1.0 does not offer it (GM76 B)")
    }

    func testTheMenuOffersAppleHealthOnlyWhenItIsOffered() throws {
        let menu = try text("EchoelStudio/App/Body/BodySourceMenu.swift")
        guard let entry = menu.range(of: "health.start()"),
              let gate = menu.range(of: "if HealthHeartRate.isOffered {") else {
            return XCTFail("the Body Source menu no longer reads as this guard expects")
        }
        XCTAssertLessThan(gate.lowerBound, entry.lowerBound, "the Apple Health entry stands outside its gate")
    }

    private func appSources() throws -> [String] {
        let app = Self.root.appendingPathComponent("EchoelStudio/App")
        guard let walker = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil) else {
            XCTFail("EchoelStudio/App cannot be listed")
            return []
        }
        let prefix = Self.root.standardizedFileURL.path + "/"
        var paths: [String] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            paths.append(String(url.standardizedFileURL.path.dropFirst(prefix.count)))
        }
        XCTAssertFalse(paths.isEmpty, "no Swift file found under EchoelStudio/App")
        return paths.sorted()
    }
}
