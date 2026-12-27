import Foundation
import XCTest
@testable import EchoelCore

final class PluginStateCaptureTests: XCTestCase {
    private let component = PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("Mini"),
                                            manufacturer: PluginComponent.code("Acme"), name: "Mini",
                                            manufacturerName: "Acme")

    private func encoded(_ settings: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0)
    }

    func testAnUnloadedUnitDoesNotReadSettings() {
        var reads = 0
        let result = PluginStateCapture.evaluate(component: nil, expected: component, stored: Data([1])) {
            reads += 1
            return ["value": 2]
        }
        XCTAssertEqual(result, .unavailable)
        XCTAssertEqual(reads, 0)
    }

    func testAReplacedUnitCannotDonateSettingsToTheNewPlugin() {
        var replacement = component
        replacement.subtype = PluginComponent.code("Next")
        var reads = 0
        let result = PluginStateCapture.evaluate(component: component, expected: replacement, stored: Data([1])) {
            reads += 1
            return ["oldPlugin": true]
        }
        XCTAssertEqual(result, .unavailable)
        XCTAssertEqual(reads, 0, "the old unit may still be playing its replacement fade")
    }

    func testMissingSettingsAreUnavailableRatherThanUnchanged() {
        let result = PluginStateCapture.evaluate(component: component, expected: component, stored: Data([1])) { nil }
        XCTAssertEqual(result, .unavailable)
    }

    func testAnUnsupportedPropertyListValueIsNotSerializable() {
        let result = PluginStateCapture.evaluate(component: component, expected: component, stored: Data([1])) {
            ["unsupported": NSObject()]
        }
        XCTAssertEqual(result, .notSerializable)
    }

    func testAnEmptyDictionaryIsAValidFirstState() throws {
        let result = PluginStateCapture.evaluate(component: component, expected: component, stored: nil) { [:] }
        XCTAssertEqual(result, .changed(try encoded([:])))
    }

    func testEqualSerializedSettingsAreUnchanged() throws {
        let settings: [String: Any] = ["value": 2]
        let previous = try encoded(settings)
        let result = PluginStateCapture.evaluate(component: component, expected: component, stored: previous) { settings }
        XCTAssertEqual(result, .unchanged)
    }

    func testChangedSettingsKeepTheExistingBinaryPropertyListFormat() throws {
        let previous = try encoded(["value": 1])
        let settings: [String: Any] = ["value": 2]
        let result = PluginStateCapture.evaluate(component: component, expected: component, stored: previous) { settings }
        guard case .changed(let data) = result else { return XCTFail("new settings must be captured") }
        var format = PropertyListSerialization.PropertyListFormat.xml
        let decoded = try PropertyListSerialization.propertyList(from: data, format: &format) as? [String: Int]
        XCTAssertEqual(format, .binary)
        XCTAssertEqual(decoded, ["value": 2])
        XCTAssertNotEqual(data, previous)
    }

    func testTheCeilingAppliesToSerializedBytesIncludingPropertyListOverhead() throws {
        let settings: [String: Any] = ["bytes": Data(count: PluginComponent.maximumStateBytes)]
        let byteCount = try encoded(settings).count
        XCTAssertGreaterThan(byteCount, PluginComponent.maximumStateBytes)
        let result = PluginStateCapture.evaluate(component: component, expected: component, stored: nil) { settings }
        XCTAssertEqual(result, .tooLarge(byteCount: byteCount))
    }

    func testExactlyTheStateByteLimitIsAcceptedButOneMoreByteIsNot() throws {
        let limit = PluginComponent.maximumStateBytes
        let overhead = try encoded(["bytes": Data(count: limit)]).count - limit
        let boundary: [String: Any] = ["bytes": Data(count: limit - overhead)]
        XCTAssertEqual(try encoded(boundary).count, limit)
        let accepted = PluginStateCapture.evaluate(component: component, expected: component, stored: nil) { boundary }
        guard case .changed(let data) = accepted else { return XCTFail("the exact limit is allowed") }
        XCTAssertEqual(data.count, limit)

        let over: [String: Any] = ["bytes": Data(count: limit - overhead + 1)]
        XCTAssertEqual(try encoded(over).count, limit + 1)
        let rejected = PluginStateCapture.evaluate(component: component, expected: component, stored: nil) { over }
        XCTAssertEqual(rejected, .tooLarge(byteCount: limit + 1))
    }

    func testOnlySettingsThatWereReadCountAsRead() throws {
        XCTAssertTrue(PluginStateCapture.unchanged.wasRead)
        XCTAssertTrue(PluginStateCapture.changed(try encoded(["value": 1])).wasRead)
        XCTAssertFalse(PluginStateCapture.unavailable.wasRead)
        XCTAssertFalse(PluginStateCapture.notSerializable.wasRead)
        XCTAssertFalse(PluginStateCapture.tooLarge(byteCount: PluginComponent.maximumStateBytes + 1).wasRead)
    }

    func testFailedCapturesPreserveTheLastDocumentState() throws {
        var project = Project()
        let track = TrackID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.setInstrumentPlugin(track, component).apply(to: &project)
        let previous = try encoded(["value": 1])
        try Command.setPluginState(track, previous).apply(to: &project)
        let before = project
        let settings: [[String: Any]?] = [nil, ["unsupported": NSObject()],
                                         ["bytes": Data(count: PluginComponent.maximumStateBytes)]]
        for candidate in settings {
            let result = PluginStateCapture.evaluate(component: component, expected: component, stored: previous) {
                candidate
            }
            if case .changed(let data) = result {
                try Command.setPluginState(track, data).apply(to: &project)
                XCTFail("a failed capture must never replace the document's state")
            }
            XCTAssertEqual(project, before)
            XCTAssertEqual(project.track(track)?.instrument.pluginState, previous)
        }
    }

    func testAValidCaptureStillWorksAfterAFailedAttempt() throws {
        let previous = try encoded(["value": 1])
        let failed = PluginStateCapture.evaluate(component: component, expected: component, stored: previous) { nil }
        XCTAssertEqual(failed, .unavailable)
        let settings: [String: Any] = ["value": 2]
        let next = PluginStateCapture.evaluate(component: component, expected: component, stored: previous) { settings }
        XCTAssertEqual(next, .changed(try encoded(settings)))
    }

    func testTheSameSettingsInAnotherKeyOrderAreUnchanged() throws {
        var first: [String: Any] = [:]
        for key in 0..<64 { first["parameter.\(key)"] = key }
        let stored = try encoded(first)
        // A unit builds its settings anew each time it is asked: equal values, a dictionary of its own.
        for room in [128, 512, 2_048, 8_192] {
            var again: [String: Any] = [:]
            again.reserveCapacity(room)
            for key in (0..<64).reversed() { again["parameter.\(key)"] = key }
            let settings = again
            let result = PluginStateCapture.evaluate(component: component, expected: component, stored: stored) { settings }
            XCTAssertEqual(result, .unchanged, "a plugin nobody touched must not put a new state into the song")
        }
    }

    /// What an Audio Unit's document state holds: numbers, a data block, names and nested parts. The same content in
    /// another order is the same state; one value deep inside, one byte of the block or one key more is a change.
    func testAChangeDeepInsideTheSettingsIsStillAChange() throws {
        func settings(cutoff: Double = 0.25, block: Data = Data([1, 2, 3]), extra: Bool = false,
                      reversed: Bool = false) -> [String: Any] {
            var part: [String: Any] = [:]
            let names = (0..<32).map { "name.\($0)" }
            for name in reversed ? names.reversed() : names { part[name] = name.count }
            part["cutoff"] = cutoff
            if extra { part["resonance"] = 0.5 }
            var out: [String: Any] = [:]
            out.reserveCapacity(reversed ? 512 : 4)
            out["data"] = block
            out["version"] = 3
            out["preset"] = "Init"
            out["parts"] = [part, ["on": true]] as [[String: Any]]
            return out
        }
        let stored = try encoded(settings())
        func verdict(_ next: [String: Any]) -> PluginStateCapture {
            PluginStateCapture.evaluate(component: component, expected: component, stored: stored) { next }
        }
        XCTAssertEqual(verdict(settings(reversed: true)), .unchanged)
        for next in [settings(cutoff: 0.250_001), settings(block: Data([1, 2, 4])), settings(extra: true)] {
            guard case .changed = verdict(next) else { return XCTFail("a changed setting must reach the song") }
        }
        // A stored state that is no property list of a unit is replaced, not taken for the same.
        let damaged = PluginStateCapture.evaluate(component: component, expected: component, stored: Data([1, 2])) {
            settings()
        }
        XCTAssertTrue(damaged.wasRead)
        XCTAssertNotEqual(damaged, .unchanged)
    }
}
