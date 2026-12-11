import XCTest
@testable import EchoelCore

/// Why the on-device language model cannot answer is told in words, one reason each.
final class OnDeviceModelStatusTests: XCTestCase {
    func testOnlyAvailableCountsAsAvailable() {
        XCTAssertTrue(OnDeviceModelStatus.available.isAvailable)
        for status in OnDeviceModelStatus.allCases where status != .available {
            XCTAssertFalse(status.isAvailable, "\(status)")
        }
    }

    func testMissingFrameworkIsNotAnOutdatedOperatingSystem() {
        XCTAssertFalse(OnDeviceModelStatus.frameworkAbsent.isAvailable)
        XCTAssertNotEqual(OnDeviceModelStatus.frameworkAbsent.sentence, OnDeviceModelStatus.systemTooOld.sentence)
        XCTAssertTrue(OnDeviceModelStatus.frameworkAbsent.sentence.contains("This build"))
    }

    func testEveryReasonHasItsOwnSentenceAndNoneNamesACase() {
        let sentences = OnDeviceModelStatus.allCases.map(\.sentence)
        XCTAssertEqual(Set(sentences).count, sentences.count, "two reasons read the same")
        // Every sentence against every case name, in any letter case: "available" hides inside
        // "unavailable", and a sentence may name a reason other than its own.
        let names = OnDeviceModelStatus.allCases.map { String(describing: $0).lowercased() }
        for sentence in sentences {
            XCTAssertTrue(sentence.hasSuffix("."), sentence)
            for name in names {
                XCTAssertFalse(sentence.lowercased().contains(name), "a Swift case name is spoken: \(sentence)")
            }
        }
    }
}
