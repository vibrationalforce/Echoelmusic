import XCTest
@testable import EchoelDSP

final class AcousticFieldTests: XCTestCase {
    func testStillAir() throws {
        let a = try XCTUnwrap(AcousticPropagation.arrival(source: .zero, receiver: .init(3, 4, 12)))
        XCTAssertEqual(a.seconds, 13 / 343.0, accuracy: 1e-14)
        XCTAssertEqual(a.bearing.x, -3 / 13.0, accuracy: 1e-14)
        XCTAssertEqual(a.bearing.z, -12 / 13.0, accuracy: 1e-14)
    }
    func testParallelFlowAtSelectedSettings() throws {
        let a = try XCTUnwrap(AcousticPropagation.arrival(source: .zero, receiver: .init(61, 0, 0), flow: .init(270, 0, 0)))
        let b = try XCTUnwrap(AcousticPropagation.arrival(source: .zero, receiver: .init(-61, 0, 0), flow: .init(270, 0, 0)))
        XCTAssertEqual(a.seconds, 61 / 613.0, accuracy: 1e-13)
        XCTAssertEqual(b.seconds, 61 / 73.0, accuracy: 1e-13)
    }
    func testTransverseFlowAndReversedMedium() throws {
        let a = try XCTUnwrap(AcousticPropagation.arrival(source: .zero, receiver: .init(0, 10, 0), flow: .init(100, 0, 0)))
        XCTAssertEqual(a.seconds, 10 / sqrt(343.0 * 343 - 100 * 100), accuracy: 1e-13)
        let b = try XCTUnwrap(AcousticPropagation.arrival(source: .init(0, 10, 0), receiver: .zero, flow: .init(-100, 0, 0)))
        XCTAssertEqual(a.seconds, b.seconds, accuracy: 1e-13)
        XCTAssertEqual(a.bearing.x, -b.bearing.x, accuracy: 1e-13)
    }
    func testThreeDimensionalRayResidual() throws {
        for c in [100.0, 343, 1500] {
            for k in -7...7 {
                let flow = SIMD3<Double>(Double(k) * c / 10, c / 4, 0)
                let r = SIMD3<Double>(7, -4, 8)
                let a = try XCTUnwrap(AcousticPropagation.arrival(source: .zero, receiver: r, flow: flow, speed: c))
                let q = r - flow * a.seconds
                let norm = sqrt(q.x*q.x + q.y*q.y + q.z*q.z)
                XCTAssertEqual(norm, c * a.seconds, accuracy: 1e-11)
                let b = a.bearing
                XCTAssertEqual(b.x*b.x + b.y*b.y + b.z*b.z, 1, accuracy: 1e-12)
            }
        }
    }
    func testRejectsInvalidAndOutOfDomain() {
        XCTAssertNil(AcousticPropagation.arrival(source: .zero, receiver: .init(1, 0, 0), flow: .init(343, 0, 0)))
        XCTAssertNil(AcousticPropagation.arrival(source: .zero, receiver: .init(101, 0, 0)))
        XCTAssertNil(AcousticPropagation.arrival(source: .zero, receiver: .init(.nan, 0, 0)))
        XCTAssertNil(AcousticPropagation.arrival(source: .zero, receiver: .zero, speed: 0))
        XCTAssertEqual(AcousticPropagation.arrival(source: .zero, receiver: .zero)?.seconds, 0)
    }
    func testImpulseAtExactIntegerDelayAtThreeRates() throws {
        for rate in [44_100.0, 48_000, 96_000] {
            let delay = try XCTUnwrap(AcousticTravelDelay(sampleRate: rate, initialSeconds: 0.01))
            let n = Int(rate / 100)
            let result = (0...n+1).map { delay.process($0 == 0 ? 1 : 0) }
            XCTAssertEqual(result[n], 1, accuracy: 1e-6)
            XCTAssertEqual(result.reduce(0, +), 1, accuracy: 1e-6)
        }
    }
    func testFractionalImpulseAndRingWrap() throws {
        let delay = try XCTUnwrap(AcousticTravelDelay(sampleRate: 8_000, maximumSeconds: 0.001, initialSeconds: 2.5/8_000))
        let result = (0..<40).map { delay.process($0 == 0 || $0 == 20 ? 1 : 0) }
        for i in [2,3,22,23] { XCTAssertEqual(result[i], 0.5, accuracy: 1e-6) }
        XCTAssertEqual(result.reduce(0,+), 2, accuracy: 1e-6)
    }
    func testZeroDelayAndNonfiniteInput() throws {
        let delay = try XCTUnwrap(AcousticTravelDelay(sampleRate: 48_000))
        for x: Float in [0, -0.5, 0.25, 1] { XCTAssertEqual(delay.process(x), x) }
        XCTAssertEqual(delay.process(.nan), 0)
        XCTAssertEqual(delay.process(.infinity), 0)
    }
    func testSlewBoundAndInvalidTarget() throws {
        let delay = try XCTUnwrap(AcousticTravelDelay(sampleRate: 48_000, maximumSlew: 0.125))
        XCTAssertTrue(delay.setTarget(seconds: 0.02))
        XCTAssertFalse(delay.setTarget(seconds: .nan))
        XCTAssertFalse(delay.setTarget(seconds: 3))
        var previous = delay.delaySamples
        for _ in 0..<8000 {
            XCTAssertTrue(delay.process(0.1).isFinite)
            XCTAssertLessThanOrEqual(abs(delay.delaySamples - previous), 0.125)
            previous = delay.delaySamples
        }
        XCTAssertEqual(delay.delaySamples, 960, accuracy: 1e-10)
        XCTAssertTrue(delay.setTarget(seconds: 0))
        for _ in 0..<8000 { _ = delay.process(0) }
        XCTAssertEqual(delay.delaySamples, 0, accuracy: 1e-10)
    }
    func testResetAndConstructionBounds() throws {
        XCTAssertNil(AcousticTravelDelay(sampleRate: .infinity))
        XCTAssertNil(AcousticTravelDelay(sampleRate: 48_000, maximumSeconds: 100))
        let d = try XCTUnwrap(AcousticTravelDelay(sampleRate: 8_000))
        for _ in 0..<10 { _ = d.process(1) }
        XCTAssertTrue(d.setTarget(seconds: 0.001)); d.reset()
        XCTAssertEqual(d.delaySamples, 8)
        for _ in 0..<20 { XCTAssertEqual(d.process(0), 0) }
    }
    func testGridRejectsUnstableAndOversizedDomains() {
        XCTAssertNil(AcousticWaveGrid(width: 31, height: 31, spacing: 0.1, sampleRate: 100))
        XCTAssertNil(AcousticWaveGrid(width: 1000, height: 31, spacing: 0.1, sampleRate: 10_000))
    }
    func testWaveSymmetryAndZeroBoundary() throws {
        var g = try XCTUnwrap(AcousticWaveGrid(width: 31, height: 31, spacing: 0.1, sampleRate: 10_000))
        XCTAssertTrue(g.setDisplacement(x: 15, y: 15, value: 1))
        XCTAssertFalse(g.setDisplacement(x: 0, y: 15, value: 1))
        for _ in 0..<100 { g.step() }
        for i in 0..<31 {
            XCTAssertEqual(try XCTUnwrap(g.value(x: i, y: 15)), try XCTUnwrap(g.value(x: 15, y: i)), accuracy: 1e-12)
            XCTAssertEqual(g.value(x: 0, y: i), 0)
        }
    }
    func testDiscreteEigenmodeMatchesIndependentRecurrence() throws {
        let n = 15, c = 343.0, dx = 0.1, fs = 10_000.0
        var g = try XCTUnwrap(AcousticWaveGrid(width: n, height: n, spacing: dx, sampleRate: fs, speed: c))
        for y in 1..<n-1 { for x in 1..<n-1 {
            XCTAssertTrue(g.setDisplacement(x: x, y: y, value: sin(.pi * Double(x)/Double(n-1)) * sin(.pi * Double(y)/Double(n-1))))
        }}
        let k = c/(dx*fs)
        let eigen = 4 * cos(.pi / Double(n-1)) - 4
        var previous = 1.0, current = 1.0
        for _ in 0..<500 {
            let next = (2 + k*k*eigen) * current - previous
            previous = current; current = next; g.step()
            XCTAssertEqual(try XCTUnwrap(g.value(x: 7, y: 7)), current, accuracy: 1e-10)
        }
    }
    func testWaveLongRunFiniteNearCFLBound() throws {
        var g = try XCTUnwrap(AcousticWaveGrid(width: 23, height: 23, spacing: 0.1, sampleRate: 5_000))
        XCTAssertTrue(g.setDisplacement(x: 11, y: 11, value: 1))
        for _ in 0..<4000 { g.step(); XCTAssertTrue(g.maximumAbsolutePressure.isFinite); XCTAssertLessThan(g.maximumAbsolutePressure, 5) }
    }
}
