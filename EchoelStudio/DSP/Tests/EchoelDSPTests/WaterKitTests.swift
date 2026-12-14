import Foundation
@testable import EchoelDSP
import XCTest

final class WaterKitTests: XCTestCase {
    private let rate = 8_000.0
    private let size = 2_400

    func testFourDistinctRolesAreDeterministicAndTheSourceRemainsUntouched() throws {
        let left = fixture()
        let input = left.map { $0.bitPattern }
        let right = left.map { -$0 / 2 } // Anti-phase takes must not disappear during analysis.
        let starts = (0..<6).map { $0 * size }
        let draft = try WaterKit.prepare(left: left, right: right, sampleRate: rate, starts: starts)
        XCTAssertEqual(draft, try WaterKit.prepare(left: left, right: right, sampleRate: rate, starts: starts))
        XCTAssertEqual(draft.pads.map(\.role), [.kick, .snare, .hat, .texture])
        XCTAssertEqual(draft.pads.map { $0.role.midiNote }, [36, 38, 42, 49])
        XCTAssertEqual(draft.pads.map { $0.sourceFrames.lowerBound }, [0, size, size * 2, size * 3])
        XCTAssertEqual(draft.sampleRate, rate)
        XCTAssertEqual(left.map { $0.bitPattern }, input)
        for pad in draft.pads {
            XCTAssertEqual(draft.pad(for: pad.role), pad)
            XCTAssertEqual(pad.left.count, pad.sourceFrames.count)
            XCTAssertEqual(pad.left.first, 0)
            XCTAssertEqual(pad.left.last, 0)
            XCTAssertEqual(pad.right.first, 0)
            XCTAssertEqual(pad.right.last, 0)
            let finite = zip(pad.left, pad.right).allSatisfy {
                $0.isFinite && $1.isFinite && abs($0) <= 0.708 && $1 == -$0 / 2
            }
            XCTAssertTrue(finite, "Each stereo shot must keep channel relation and headroom")
        }
    }

    func testMonoDuplicatesTheSameRenderedPayloadWithoutNormalizingToClipping() throws {
        let left = fixture().map { $0 * 8 }
        let draft = try WaterKit.prepare(left: left, sampleRate: rate, starts: (0..<6).map { $0 * size })
        for pad in draft.pads {
            XCTAssertEqual(pad.left, pad.right)
            XCTAssertLessThanOrEqual(pad.left.reduce(Float.zero) { max($0, abs($1)) }, 0.708)
            XCTAssertGreaterThan(pad.left.reduce(Float.zero) { max($0, abs($1)) }, 0.001)
        }
    }

    func testRejectsSilentSlicesInsteadOfFabricatingFourVoices() {
        let input = Array(fixture().prefix(size * 3)) + [Float](repeating: 0, count: size)
        XCTAssertThrowsError(try WaterKit.prepare(left: input, sampleRate: rate, starts: (0..<4).map { $0 * size })) {
            XCTAssertEqual($0 as? WaterKit.Failure, .fewerThanFourAudibleSlices)
        }
    }

    func testInvalidFormatParametersAndOffsetsFailClosed() throws {
        let input = fixture()
        let starts = (0..<6).map { $0 * size }
        for badRate in [-1, Double.nan, Double.infinity, 7_000, 96_001] {
            XCTAssertThrowsError(try WaterKit.prepare(left: input, sampleRate: badRate, starts: starts)) {
                XCTAssertEqual($0 as? WaterKit.Failure, .unsupportedFormat)
            }
        }
        XCTAssertThrowsError(try WaterKit.prepare(left: input, right: [0], sampleRate: rate, starts: starts))
        XCTAssertThrowsError(try WaterKit.prepare(left: [Float](repeating: 0, count: 64_001),
                                                  sampleRate: rate, starts: starts))
        for badStarts in [[0, 1, 1, 2], [0, 1, 2, input.count], [0, 2, 1, 3], [0, 2, Int.max, 3], Array(0...16)] {
            XCTAssertThrowsError(try WaterKit.prepare(left: input, sampleRate: rate, starts: badStarts)) {
                XCTAssertEqual($0 as? WaterKit.Failure, .invalidSlices)
            }
        }
        for bad in [Float.nan, Float.infinity, 16.001] {
            var damaged = input
            damaged[0] = bad
            XCTAssertThrowsError(try WaterKit.prepare(left: damaged, sampleRate: rate, starts: starts)) {
                XCTAssertEqual($0 as? WaterKit.Failure, .invalidSamples)
            }
        }
    }

    func testLateSplashCannotDisplaceAPadWithAudibleAttack() throws {
        for sampleRate in [8_000.0, 44_100, 48_000] {
            let frameCount = Int(sampleRate * 0.6)
            let starts = (0..<5).map { $0 * frameCount }
            let input: [Float] = (0..<(5 * frameCount)).map { i in
                let t = Double(i % frameCount) / sampleRate
                switch i / frameCount {
                case 0: return Float(0.7 * sin(2 * .pi * 70 * t) * exp(-20 * t))
                case 1: return Float(0.6 * sin(2 * .pi * 900 * t) * exp(-25 * t))
                case 2: return Float(0.4 * sin(2 * .pi * 2_000 * t) * exp(-35 * t))
                case 3: return Float(0.65 * sin(2 * .pi * 350 * t))
                default: return t < 0.25 ? 0 : Float(0.5 * sin(2 * .pi * 3_850 * t))
                }
            }
            let draft = try WaterKit.prepare(left: input, sampleRate: sampleRate, starts: starts)
            let hat = try XCTUnwrap(draft.pad(for: .hat))
            XCTAssertNotEqual(hat.sourceFrames.lowerBound, starts[4])
            XCTAssertEqual(Set(draft.pads.map { $0.sourceFrames.lowerBound }).count, 4)
            XCTAssertTrue(draft.pads.allSatisfy { $0.left.contains { abs($0) >= 0.000_1 } })
        }
    }

    private func fixture() -> [Float] {
        (0..<(size * 6)).map { i in
            let time = Double(i % size) / rate
            switch i / size {
            case 0: return Float(0.7 * sin(2 * .pi * 70 * time) * exp(-time * 20))
            case 1: return Float(0.5 * sin(2 * .pi * 900 * time) * exp(-time * 25))
            case 2: return Float((i.isMultiple(of: 2) ? 0.3 : -0.3) * exp(-time * 45))
            case 3: return Float(0.25 * sin(2 * .pi * 350 * time))
            case 4: return 0
            default: return 0.0001
            }
        }
    }
}
