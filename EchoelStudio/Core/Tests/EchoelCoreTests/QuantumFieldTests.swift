import XCTest
@testable import EchoelCore

final class QuantumFieldTests: XCTestCase {
    func testInitialAndInvalidRing() throws {
        XCTAssertNil(QuantumFieldWalk(sites: 32))
        XCTAssertNil(QuantumFieldWalk(sites: 131))
        let w = try XCTUnwrap(QuantumFieldWalk(sites: 33))
        XCTAssertEqual(w.probabilities[16], 1, accuracy: 1e-15)
        XCTAssertEqual(w.draw(seed: .max), 16)
    }
    func testUnitaryNormAcross4096Steps() throws {
        var w = try XCTUnwrap(QuantumFieldWalk(sites: 33))
        for i in 0..<4096 {
            XCTAssertTrue(w.step(angle: Double(i % 89) / 89 * .pi / 2, phase: sin(Double(i)) * .pi))
            XCTAssertEqual(w.probabilities.reduce(0,+), 1, accuracy: 1e-12)
            XCTAssertTrue(w.probabilities.allSatisfy { $0.isFinite && $0 >= 0 })
        }
    }
    func testPhaseCanCancelPath() throws {
        var w = try XCTUnwrap(QuantumFieldWalk(sites: 9))
        XCTAssertTrue(w.step(angle: .pi / 4, phase: .pi / 2))
        XCTAssertEqual(w.probabilities[3], 0, accuracy: 1e-14)
        XCTAssertEqual(w.probabilities[5], 1, accuracy: 1e-14)
        XCTAssertEqual(w.draw(seed: 123), 5)
    }
    func testOppositePhaseReversesFirstInterference() throws {
        var w = try XCTUnwrap(QuantumFieldWalk(sites: 9))
        XCTAssertTrue(w.step(angle: .pi / 4, phase: -.pi / 2))
        XCTAssertEqual(w.probabilities[3], 1, accuracy: 1e-14)
        XCTAssertEqual(w.probabilities[5], 0, accuracy: 1e-14)
    }
    func testRepeatableDrawAndInvalidStep() throws {
        var a = try XCTUnwrap(QuantumFieldWalk(sites: 17)); var b = a
        for _ in 0..<37 { _ = a.step(angle: 0.6, phase: 0.7); _ = b.step(angle: 0.6, phase: 0.7) }
        XCTAssertEqual(a, b)
        let before = a
        XCTAssertFalse(a.step(angle: .nan, phase: 0)); XCTAssertFalse(a.step(angle: 1, phase: 7))
        XCTAssertEqual(a, before)
        for seed in 0..<1000 {
            let k = a.draw(seed: UInt64(seed)); XCTAssertEqual(k, b.draw(seed: UInt64(seed)))
            XCTAssertGreaterThan(a.probabilities[k], 0)
        }
    }
    func testUntrustedSourcesContributeNothing() {
        for (v,q,age,enabled) in [(0.8,0.2,0.1,true),(0.8,0.9,3,true),(0.8,0.9,0.1,false),(Double.nan,0.9,0.1,true)] {
            XCTAssertEqual(FieldCreativeControl.contribution(value: v, confidence: q, ageSeconds: age, maximumAge: 1, depth: 0.5, bipolar: true, enabled: enabled), 0)
        }
        XCTAssertEqual(FieldCreativeControl.contribution(value: nil, confidence: 1, ageSeconds: 0, maximumAge: 1, depth: 1, bipolar: true, enabled: true), 0)
    }
    func testNeutralAndBoundedMach() {
        XCTAssertEqual(FieldCreativeControl.contribution(value: 0.5, confidence: 1, ageSeconds: 0, maximumAge: 1, depth: 1, bipolar: true, enabled: true), 0)
        XCTAssertEqual(FieldCreativeControl.contribution(value: 1, confidence: 0.8, ageSeconds: 0, maximumAge: 1, depth: 0.5, bipolar: true, enabled: true), 0.4, accuracy: 1e-15)
        XCTAssertEqual(FieldCreativeControl.flowMach(base: 0.3, contributions: [1,1,.nan]), 0.8)
        XCTAssertEqual(FieldCreativeControl.flowMach(base: -0.3, contributions: [-1,-1]), -0.8)
    }
    func testTimeBasedReturnToBaseIndependentOfControlStep() {
        var v = 0.8
        for _ in 0..<100 { v = FieldCreativeControl.smooth(current: v, target: 0.2, dt: 0.01) }
        XCTAssertEqual(v, FieldCreativeControl.smooth(current: 0.8, target: 0.2, dt: 1), accuracy: 1e-13)
        XCTAssertLessThan(abs(v - 0.2), 0.001)
    }
}
