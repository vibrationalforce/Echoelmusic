import XCTest
@testable import EchoelDSP

final class MasterCutTests: XCTestCase {
    func testCausalMatchesNeutralDeepmasterLiveAtEverySlope() {
        for rate in [44_100.0, 48_000, 96_000] {
            let input = (0..<4096).map { i in
                Float(0.12 * sin(2 * Double.pi * 53 * Double(i) / rate) + (i % 809 == 0 ? 0.1 : 0))
            }
            for slope in Deepmaster.Settings.slopeNames.indices {
                var settings = Deepmaster.Settings()
                settings.highPass = [10.0, 31.7, 80][slope]
                settings.highPassSlope = slope
                let live = Deepmaster(sampleRate: rate, settings: settings, live: true)
                let expected = input.map { Float(live.tick(Double($0), Double($0)).0) }
                let actual = MasterCut.render(input, sampleRate: rate, hz: settings.highPass,
                                              slope: slope, mode: .causal)
                XCTAssertTrue(actual == expected, "Live mismatch at \(rate) Hz, slope \(slope)")
            }
        }
    }

    func testMatchedMagnitudeAndZeroPhaseIncludingTheKnee() {
        let rate = 48_000.0
        let center = 48_000
        var impulse = [Float](repeating: 0, count: 2 * center + 1)
        impulse[center] = 1
        for slope in 1...2 {
            let a = MasterCut.render(impulse, sampleRate: rate, hz: 10, slope: slope, mode: .causal)
            let b = MasterCut.render(impulse, sampleRate: rate, hz: 10, slope: slope, mode: .aligned)
            XCTAssertTrue(a.prefix(center).allSatisfy { $0 == 0 })
            XCTAssertGreaterThan(abs(b[center - 1]), 0.0001)
            let symmetry = zip(b, b.reversed()).reduce(Float.zero) { max($0, abs($1.0 - $1.1)) }
            XCTAssertLessThan(symmetry, 1e-8)
            // Direct response of the two impulse renders, relative to the input sample.
            for frequency in [0.0, 5, 10, 15, 50, 1000, 20_000] {
                let omega = 2 * Double.pi * frequency / rate
                var ar = 0.0, ai = 0.0, br = 0.0, bi = 0.0
                for i in impulse.indices {
                    let phase = omega * Double(i - center)
                    let u = cos(phase), v = -sin(phase)
                    ar += Double(a[i]) * u
                    ai += Double(a[i]) * v
                    br += Double(b[i]) * u
                    bi += Double(b[i]) * v
                }
                XCTAssertEqual(bi, 0, accuracy: 1e-7)
                XCTAssertEqual(br, hypot(ar, ai), accuracy: 2e-7, "At \(frequency) Hz")
                if frequency == 10 {
                    XCTAssertEqual(br, pow(0.7071, Double(2 * slope)), accuracy: 2e-7)
                }
            }
        }
    }

    func testEndImpulseDoesNotWrapAndKeepsItsTailDuringFiltering() {
        for slope in 1...2 {
            let count = 24_001
            var input = [Float](repeating: 0, count: count)
            input[count - 1] = 1
            let end = MasterCut.render(input, sampleRate: 48_000, hz: 20, slope: slope, mode: .aligned)
            XCTAssertEqual(end.count, count)
            XCTAssertEqual(end[0], 0, accuracy: 1e-10)
            let start = MasterCut.render(Array(input.reversed()), sampleRate: 48_000,
                                         hz: 20, slope: slope, mode: .aligned)
            let delta = zip(end, start.reversed()).reduce(Float.zero) { max($0, abs($1.0 - $1.1)) }
            XCTAssertLessThan(delta, 1e-8)
            let single = MasterCut.render([1], sampleRate: 48_000, hz: 20, slope: slope, mode: .aligned)
            XCTAssertEqual(single, [end[count - 1]])
        }
    }

    func testSettingsBoundsSilenceAndNoPeakLimiting() {
        let dirty: [Float] = [.nan, -.infinity, 2, .infinity, -2]
        let clean: [Float] = [0, 0, 2, 0, -2]
        for mode in [MasterCut.Mode.causal, .aligned] {
            XCTAssertEqual(MasterCut.render([], sampleRate: 0, hz: 0, slope: 1, mode: mode), [])
            XCTAssertEqual(MasterCut.render(dirty, sampleRate: 44_100, hz: 0, slope: .min, mode: mode), clean)
            let fallback = MasterCut.render(dirty, sampleRate: .nan, hz: .infinity, slope: .max, mode: mode)
            XCTAssertEqual(fallback, MasterCut.render(clean, sampleRate: 48_000, hz: 20, slope: 2, mode: mode))
            XCTAssertGreaterThan(fallback[2], 1)
            XCTAssertEqual(MasterCut.render(clean, sampleRate: -1, hz: -1, slope: 1, mode: mode),
                           MasterCut.render(clean, sampleRate: 1000, hz: 10, slope: 1, mode: mode))
            let extreme = MasterCut.render([.greatestFiniteMagnitude, -.greatestFiniteMagnitude],
                                           sampleRate: 1000, hz: 999, slope: 2, mode: mode)
            XCTAssertTrue(extreme.allSatisfy(\.isFinite))
        }
    }
}
