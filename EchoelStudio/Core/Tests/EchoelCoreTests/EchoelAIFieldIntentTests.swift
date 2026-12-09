import XCTest
@testable import EchoelCore

final class EchoelAIFieldIntentTests: XCTestCase {
    private var valid: [String:String] {
        ["Bars":"4", "Seed":"18446744073709551615", "Rhythm Feel":"Driving", "Sketch Scale":"Minor",
         "Virtual Distance":"30", "Arrival Difference MS":"73.1", "Melody Interval":"5", "Interference Pulse":"off"]
    }
    func testTypedValuesAndUnits() throws {
        let result = try EchoelAIFieldIntent.parse(valid)
        XCTAssertEqual(result.seed, .max)
        XCTAssertEqual(result.bars, 4)
        XCTAssertEqual(result.targetSeconds, 0.0731, accuracy: 1e-12)
        XCTAssertEqual(result.distance, 30)
        XCTAssertEqual(result.feel, .driving)
        XCTAssertTrue(result.fallbackMinor)
        XCTAssertFalse(result.interferencePulse)
    }
    func testStrictAllowlistAndNumericLimits() {
        for (key, value) in [("Bars","999"),("Seed","-1"),("Seed","18446744073709551616"),
                             ("Rhythm Feel","Run shell"),("Sketch Scale","Chromatic"),
                             ("Virtual Distance","nan"),("Virtual Distance","61"),
                             ("Arrival Difference MS","-251"),("Arrival Difference MS","inf"),
                             ("Melody Interval","13"),("Interference Pulse","yes")] {
            var args = valid; args[key] = value
            XCTAssertThrowsError(try EchoelAIFieldIntent.parse(args))
        }
        var extra = valid; extra["command"] = "rm -rf /"
        XCTAssertThrowsError(try EchoelAIFieldIntent.parse(extra))
        var missing = valid; missing.removeValue(forKey: "Seed")
        XCTAssertThrowsError(try EchoelAIFieldIntent.parse(missing))
    }
}
