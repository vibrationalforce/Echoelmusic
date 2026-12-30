import BenchCore
import XCTest

final class FixtureTests: XCTestCase {
  func testScoreRequiresExactlyOneMuteOfTheSelection() {
    let mute = #"{"command":"track.setMute","arguments":{"track":"selected","muted":"true"}}"#
    XCTAssertTrue(Fixture.matches(#"{"actions":["# + mute + "]}"))
    XCTAssertFalse(Fixture.matches(#"{"actions":["# + mute + "," + mute + "]}"))
    XCTAssertFalse(Fixture.matches(#"{"question":"Mute it?"}"#))
    XCTAssertFalse(Fixture.matches(#"{"actions":["# + mute + #"],"consent":true}"#))
    XCTAssertFalse(Fixture.matches(mute))
  }

  func testThroughputNeedsARealTokenCountAndPositiveDecodeInterval() {
    var sample = Sample(firstTextMs: 200, elapsedMs: 1_000, result: "valid")
    XCTAssertNil(sample.decodeTokensPerSecond)
    sample.firstTokenMs = 100
    sample.lastTokenMs = 1_000
    sample.generatedTokens = 10
    XCTAssertEqual(sample.decodeTokensPerSecond, 10)
    sample.lastTokenMs = 100
    XCTAssertNil(sample.decodeTokensPerSecond)
  }
}
