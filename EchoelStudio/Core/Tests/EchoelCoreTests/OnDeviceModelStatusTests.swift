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

    func testEveryReasonHasItsOwnSentenceAndNoneNamesACase() {
        let sentences = OnDeviceModelStatus.allCases.map(\.sentence)
        XCTAssertEqual(Set(sentences).count, sentences.count, "two reasons read the same")
        for (status, sentence) in zip(OnDeviceModelStatus.allCases, sentences) {
            XCTAssertTrue(sentence.hasSuffix("."), sentence)
            XCTAssertFalse(sentence.contains(String(describing: status)), "a Swift case name is spoken: \(sentence)")
        }
    }
}
