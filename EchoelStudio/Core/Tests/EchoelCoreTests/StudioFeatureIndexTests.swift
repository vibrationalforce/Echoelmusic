import XCTest
@testable import EchoelCore

final class StudioFeatureIndexTests: XCTestCase {
    func testEveryPublishedIDDecodesOnceAndHasAllSixChecks() {
        let entries = StudioFeatureIndex.entries
        XCTAssertEqual(entries.count, 196)
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
        XCTAssertEqual(Set(entries.map(\.domain)).count, 42)
        XCTAssertEqual(StudioFeatureIndex.groups.count, 9)
        for item in entries {
            XCTAssertEqual(item.checks.map(\.label), ["Source", "Controls", "Test", "Separate check", "Device or host", "iOS build"])
            XCTAssertTrue(item.checks.allSatisfy { !$0.value.isEmpty })
            XCTAssertTrue(!item.status.isEmpty && !item.title.isEmpty && !item.german.isEmpty)
            XCTAssertEqual(StudioFeatureIndex.search(item.id).map(\.id), [item.id])
        }
    }

    func testEnglishGermanAndMixedSearch() {
        XCTAssertEqual(StudioFeatureIndex.search("  \n").count, StudioFeatureIndex.entries.count)
        XCTAssertTrue(StudioFeatureIndex.search("st-99999").isEmpty)
        XCTAssertEqual(StudioFeatureIndex.search("TAKTE wiederholen").map(\.id), ["ST-019"])
        XCTAssertTrue(StudioFeatureIndex.search("glatten motion").contains { $0.id == "ST-027" })
        XCTAssertEqual(StudioFeatureIndex.search("camera ST-034").first?.chapter?.id, "body")
        XCTAssertEqual(StudioFeatureIndex.search("ST-021").first?.chapter?.id, "export")
    }

    func testPlansAndOlderResultsStayDistinctFromCurrentAvailability() {
        let entries = StudioFeatureIndex.entries
        let plans = entries.filter { $0.status == "Proposed or on hold" }
        XCTAssertFalse(plans.isEmpty)
        XCTAssertTrue(plans.allSatisfy { $0.chapter == nil })
        XCTAssertTrue(entries.contains { $0.checks.last?.value.contains("10101") == true })
        XCTAssertTrue(StudioFeatureIndex.search("ST-019").first?.note?.contains("last bar 8") == true)
        XCTAssertTrue(StudioFeatureIndex.search("ST-026").first?.note?.contains("Your mappings") == true)
    }

    func testCompilationAndCatalogAccessDoNotImplyTestOrPurchase() throws {
        for id in ["ST-099", "ST-100", "ST-101", "ST-102"] {
            let item = try XCTUnwrap(StudioFeatureIndex.search(id).first)
            XCTAssertEqual(item.status, "Needs testing", id)
            XCTAssertEqual(item.checks.first { $0.label == "Test" }?.value,
                           "Earlier unsigned build compiled", id)
        }
        let pack = try XCTUnwrap(StudioFeatureIndex.search("ST-133").first)
        XCTAssertEqual(pack.status, "Proposed or on hold")
        XCTAssertEqual(pack.checks.first { $0.label == "Controls" }?.value,
                       "Catalog visible, checkout unavailable")
        XCTAssertTrue(pack.note?.contains("off sale") == true)
        XCTAssertEqual(StudioFeatureIndex.search("ST-047").first?.german,
                       "Ein HAP-Video für die Bühne exportieren")
    }
}
