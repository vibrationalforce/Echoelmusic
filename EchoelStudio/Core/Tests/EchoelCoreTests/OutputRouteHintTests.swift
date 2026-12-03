import XCTest
@testable import EchoelCore

/// The hint that sound goes out over a wireless link: shown for Bluetooth and AirPlay only, once
/// per link, with the reported latency only when it is a plausible number.
final class OutputRouteHintTests: XCTestCase {
    func testAWiredRouteShowsNoHint() {
        XCTAssertNil(OutputRouteHint.text(for: [.wired], reportedLatency: 0.005))
        XCTAssertNil(OutputRouteHint.text(for: [], reportedLatency: 0.005), "no output at all")
        XCTAssertNil(OutputRouteHint.wireless([.wired, .wired]))
    }

    func testBluetoothIsNamedWithTheReportedLatency() throws {
        let text = try XCTUnwrap(OutputRouteHint.text(for: [.bluetooth], reportedLatency: 0.1804))
        XCTAssertTrue(text.contains("Bluetooth"), text)
        XCTAssertTrue(text.contains("180 ms"), text)
        XCTAssertTrue(text.contains("wired headphones"), text)
    }

    func testTheSmallestShownLatencyIsNamed() throws {
        let text = try XCTUnwrap(OutputRouteHint.text(for: [.bluetooth], reportedLatency: OutputRouteHint.shownLatency))
        XCTAssertTrue(text.contains("50 ms"), text)
    }

    func testAirPlayIsNamedAndBluetoothWinsWhenBothReport() throws {
        let airPlay = try XCTUnwrap(OutputRouteHint.text(for: [.airPlay], reportedLatency: 2))
        XCTAssertTrue(airPlay.contains("AirPlay"), airPlay)
        XCTAssertTrue(airPlay.contains("2000 ms"), airPlay)
        XCTAssertEqual(OutputRouteHint.wireless([.airPlay, .bluetooth]), .bluetooth)
        XCTAssertEqual(OutputRouteHint.wireless([.wired, .airPlay]), .airPlay)
    }

    func testALatencyThatIsNoPlausibleNumberIsLeftOut() throws {
        for latency in [Double.nan, .infinity, -.infinity, 0, -0.1, 0.006, 0.049, 10.5] {
            let text = try XCTUnwrap(OutputRouteHint.text(for: [.bluetooth], reportedLatency: latency))
            XCTAssertFalse(text.contains("ms"), "\(latency): \(text)")
            XCTAssertTrue(text.contains("plays late"), text)
        }
    }

    func testTheHintIsNewsOnlyWhenTheWirelessLinkChanges() {
        XCTAssertTrue(OutputRouteHint.isNews([.bluetooth], after: nil), "speaker to Bluetooth")
        XCTAssertFalse(OutputRouteHint.isNews([.bluetooth], after: .bluetooth), "same link again")
        XCTAssertTrue(OutputRouteHint.isNews([.airPlay], after: .bluetooth), "link changed")
        XCTAssertFalse(OutputRouteHint.isNews([.wired], after: .bluetooth), "back to wired")
        XCTAssertFalse(OutputRouteHint.isNews([], after: nil))
    }
}
