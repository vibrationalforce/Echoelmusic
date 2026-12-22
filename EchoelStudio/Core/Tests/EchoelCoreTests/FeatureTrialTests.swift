import Foundation
import XCTest
@testable import EchoelCore

final class FeatureTrialTests: XCTestCase {
    func testEveryResultIsManualAndSeparateFromThePublishedIndex() throws {
        var trial = FeatureTrial(version: "1.0", build: "10107")
        XCTAssertNil(trial.report)
        let items = StudioFeatureIndex.entries
        for item in items {
            XCTAssertEqual(trial.result(for: item.id), .untested)
            trial.record(.works, for: item.id)
        }
        let saved = try XCTUnwrap(trial.saved())
        let restored = FeatureTrial(version: "1.0", build: "10107", saved: saved)
        let lines = try XCTUnwrap(restored.report).split(separator: "\n")
        XCTAssertEqual(lines.count, items.filter(\.canTryOnPhone).count + 2)
        for item in items {
            XCTAssertEqual(restored.result(for: item.id), item.canTryOnPhone ? .works : .untested)
        }
        for id in ["ST-035", "ST-099", "ST-106", "ST-108", "ST-113", "ST-133", "ST-147", "ST-188"] {
            XCTAssertEqual(restored.result(for: id), .untested, id)
        }
    }

    func testVersionAndBuildFenceAlsoRejectsBrokenData() throws {
        var trial = FeatureTrial(version: "1.0", build: "10107")
        trial.record(.failed, for: "ST-019")
        let data = try XCTUnwrap(trial.saved())
        XCTAssertNil(FeatureTrial(version: "1.0", build: "10108", saved: data).report)
        XCTAssertNil(FeatureTrial(version: "2.0", build: "10107", saved: data).report)
        XCTAssertNil(FeatureTrial(version: "1.0", build: "10107", saved: data.dropLast()).report)
        XCTAssertNil(FeatureTrial(version: "1.0", build: "10107", saved: Data(count: 40_000)).report)
        for build in ["", "?", "1..0", "44\n", "my song", String(repeating: "8", count: 40)] {
            var unknown = FeatureTrial(version: "1.0", build: build)
            unknown.record(.works, for: "ST-014")
            XCTAssertNil(unknown.saved())
            XCTAssertNil(unknown.report)
        }
    }

    func testCanReplaceOrClearPersonalResultAndNeverExportUnknownKeys() throws {
        var trial = FeatureTrial(version: "1.0", build: "10107")
        trial.record(.failed, for: "ST-141")
        trial.record(.works, for: "ST-141")
        trial.record(.blocked, for: "ST-014")
        trial.record(.failed, for: "private song name")
        let report = try XCTUnwrap(trial.report)
        XCTAssertFalse(report.contains("private song name"))
        XCTAssertEqual(report.components(separatedBy: "ST-141").count, 2)
        XCTAssertEqual(trial.result(for: "ST-141"), .works)
        XCTAssertEqual(trial.result(for: "ST-014"), .blocked)
        trial.record(.untested, for: "ST-141")
        trial.record(.untested, for: "ST-014")
        XCTAssertNil(trial.report)
    }

    func testPhoneRoutesAreRealChaptersAndPlansStayUnlinked() {
        let routes = ["ST-019": "sixteenBars", "ST-141": "instrumentBody",
                      "ST-168": "effects", "ST-178": "siri", "ST-174": "export"]
        for (id, chapter) in routes {
            XCTAssertEqual(StudioFeatureIndex.search(id).first?.chapter?.id, chapter)
        }
        for item in StudioFeatureIndex.entries where !item.canTryOnPhone {
            XCTAssertNil(item.chapter)
            XCTAssertNil(item.rehearsal)
        }
    }
}
