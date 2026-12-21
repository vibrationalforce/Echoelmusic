import Foundation
import XCTest
@testable import EchoelCore

final class OpenverseRecordingTests: XCTestCase {
    private let record = """
        {"id":"a31bb711-b8ed-4c64-a699-875bf15dfc5e","title":"Soft hit","creator":"studio",
         "foreign_landing_url":"https://freesound.org/people/studio/sounds/12345",
         "url":"https://cdn.freesound.org/previews/12/12345_676-hq.mp3","source":"freesound",
         "license":"cc0","license_url":"https://creativecommons.org/publicdomain/zero/1.0/",
         "license_version":"1.0","mature":false}
        """

    private func decode(_ rows: [String]) throws -> [OpenverseRecording] {
        let data = Data("{\"results\":[\(rows.joined(separator: ","))]}".utf8)
        return try OpenverseRecording.results(from: data)
    }

    func testSearchIsScopedAndDoesNotInterpretQueryParameters() throws {
        let term = "Tür + click&license=by#fragment"
        let url = try XCTUnwrap(OpenverseRecording.searchURL(for: "  \(term)  "))
        XCTAssertEqual(url.host, "api.openverse.org")
        XCTAssertEqual(url.scheme, "https")
        XCTAssertTrue(url.absoluteString.hasPrefix("https://api.openverse.org/v1/audio/?"))
        XCTAssertTrue(url.absoluteString.contains("%2B"))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.filter { $0.name == "license" }.compactMap(\.value), ["cc0"])
        XCTAssertEqual(items.first { $0.name == "q" }?.value, term)
        XCTAssertEqual(items.first { $0.name == "source" }?.value, "freesound")
        XCTAssertNil(url.fragment)
        XCTAssertNil(OpenverseRecording.searchURL(for: "  "))
        XCTAssertNil(OpenverseRecording.searchURL(for: "hi\nthere"))
        XCTAssertNil(OpenverseRecording.searchURL(for: String(repeating: "ä", count: 81)))
    }

    func testValidRecordCarriesAttributionAndSurvivesInvalidNeighbours() throws {
        let results = try decode(["null", "{}", record, record])
        XCTAssertEqual(results.count, 1)
        let item = try XCTUnwrap(results.first)
        XCTAssertEqual(item.downloadURL.host, "cdn.freesound.org")
        XCTAssertEqual(item.sourceURL.host, "freesound.org")
        for text in ["Soft hit", "studio", "CC0 1.0", item.sourceURL.absoluteString, item.id] {
            XCTAssertTrue(item.attribution.contains(text))
        }
        let slash = record.replacingOccurrences(of: "sounds/12345", with: "sounds/12345/")
        XCTAssertEqual(try decode([slash]).count, 1)
    }

    func testRejectsForeignHostsPathsAndLicenseMismatches() throws {
        let cases = [
            ("cc0", "by"), ("zero/1.0", "zero/2.0"), ("false", "true"),
            ("https://cdn.", "http://cdn."), ("cdn.freesound.org", "cdn.freesound.org.invalid"),
            ("cdn.freesound.org", "cdn.freesound.org@localhost"), ("cdn.freesound.org", "127.0.0.1"),
            ("cdn.freesound.org", "cdn.freesound.org:123"), ("mp3", "mp3?tracking=1"),
            ("/studio/", "/../"), ("/studio/", "/%2f/"), ("sounds/12345", "sounds/6789"),
            ("freesound.org/people", "localhost/people"), ("12345_676", "123_676"),
            ("Soft hit", "Soft\\ncredit")
        ]
        for (original, change) in cases {
            let item = record.replacingOccurrences(of: original, with: change)
            XCTAssertTrue(try decode([item]).isEmpty, change)
        }
    }

    func testDurationUsesMillisecondsAndRejectsLongTakesBeforeDownloading() throws {
        func row(_ value: String) -> String {
            record.replacingOccurrences(of: "\"mature\":false", with: "\"mature\":false,\"duration\":\(value)")
        }
        for invalid in ["0", "-1", "8001", "14117", "\"299\""] {
            XCTAssertTrue(try decode([row(invalid)]).isEmpty)
        }
        let short = try decode([row("14117"), row("299")])
        XCTAssertEqual(short.first?.durationMS, 299)
        let boundary = try decode([row("8000")])
        XCTAssertEqual(boundary.first?.durationMS, 8000)
        let missing = try XCTUnwrap(decode([row("null")]).first)
        XCTAssertNil(missing.durationMS)
    }

    func testBrokenAndOversizedPagesAreNotEmptySearches() {
        XCTAssertThrowsError(try OpenverseRecording.results(from: Data("{}".utf8)))
        let data = Data(repeating: 32, count: OpenverseRecording.searchLimit) + Data("{\"results\":[]}".utf8)
        XCTAssertThrowsError(try OpenverseRecording.results(from: data))
    }
}
