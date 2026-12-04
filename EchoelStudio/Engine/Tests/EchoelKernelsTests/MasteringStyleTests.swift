import EchoelCore
import XCTest
@testable import EchoelKernels

final class MasteringStyleTests: XCTestCase {
    func testEachStyleWritesACompleteStateInTheExistingUnits() throws {
        XCTAssertEqual(MasteringStyle.allCases.map(\.rawValue), ["Warm", "Clear"])
        let rows = EffectKernel.parameters(for: .deepmaster)
        for style in MasteringStyle.allCases {
            let state = try XCTUnwrap(style.state)
            let restored = StandardEffectSettings.values(in: state, for: .deepmaster)
            XCTAssertEqual(restored.map(\.address), rows.map(\.address))
            for (id, value) in style.adjustments {
                let row = try XCTUnwrap(rows.first { $0.identifier == id })
                XCTAssertTrue(row.range.contains(value))
            }
            for (row, setting) in zip(rows, restored) {
                XCTAssertEqual(setting.value, style.adjustments[row.identifier] ?? row.defaultValue)
            }
            XCTAssertEqual(style.state, state)
        }
    }

    func testClearRaisesTheHighToLowBalanceRelativeToWarmInTheRenderedChain() throws {
        let rate = 48_000.0
        let low = 125.0, high = 8_000.0
        let n = 6_144
        func balance(_ style: MasteringStyle) throws -> Double {
            let kernel = EffectKernel(effect: .deepmaster, sampleRate: rate)
            let state = try XCTUnwrap(style.state)
            for row in StandardEffectSettings.values(in: state, for: .deepmaster) {
                kernel.setParameter(row.address, row.value)
            }
            var left = (0..<n).map { i -> Float in
                let t = 2 * Double.pi * Double(i) / rate
                return Float(0.055 * (sin(low * t) + sin(high * t)))
            }
            var right = left
            kernel.process(left: &left, right: &right, frames: n)
            func magnitude(_ hz: Double) -> Double {
                var real = 0.0, imaginary = 0.0
                for i in (n / 2)..<n {
                    let phase = 2 * Double.pi * hz * Double(i) / rate
                    real += Double(left[i]) * cos(phase)
                    imaginary += Double(left[i]) * sin(phase)
                }
                return hypot(real, imaginary)
            }
            let bass = magnitude(low)
            XCTAssertGreaterThan(bass, 1)
            return magnitude(high) / bass
        }
        let warm = try balance(.warm), clear = try balance(.clear)
        XCTAssertLessThan(warm, 1)
        XCTAssertGreaterThan(clear, warm * 1.16)
    }
}
