import XCTest
import EchoelCore
import EchoelDSP
@testable import EchoelKernels

final class CreativeFieldSearchTests: XCTestCase {
    func testRefinementImprovesPhysicalResidualAgainstIndependentFormula() throws {
        let result = try XCTUnwrap(CreativeFieldSearch.search(distance: 30, targetSeconds: 0.0731))
        XCTAssertEqual(result.evaluations, 81)
        XCTAssertLessThan(try XCTUnwrap(result.errors.last), try XCTUnwrap(result.errors.first))
        XCTAssertLessThan(try XCTUnwrap(result.errors.last), 0.0002)
        XCTAssertTrue(zip(result.errors, result.errors.dropFirst()).allSatisfy { $0 >= $1 })
        XCTAssertEqual(result.leftSeconds, 30/(343*(1-result.mach)), accuracy: 1e-12)
        XCTAssertEqual(result.rightSeconds, 30/(343*(1+result.mach)), accuracy: 1e-12)
        XCTAssertEqual(result, CreativeFieldSearch.search(distance: 30, targetSeconds: 0.0731))
    }
    func testSignSymmetryAndZero() throws {
        let pos = try XCTUnwrap(CreativeFieldSearch.search(distance: 20, targetSeconds: 0.05))
        let neg = try XCTUnwrap(CreativeFieldSearch.search(distance: 20, targetSeconds: -0.05))
        XCTAssertEqual(pos.leftSeconds, neg.rightSeconds, accuracy: 1e-10)
        XCTAssertEqual(pos.rightSeconds, neg.leftSeconds, accuracy: 1e-10)
        let zero = try XCTUnwrap(CreativeFieldSearch.search(distance: 20, targetSeconds: 0))
        XCTAssertEqual(zero.mach, 0)
        XCTAssertEqual(zero.differenceSeconds, 0)
    }
    func testUnavailableBodySourceCannotMoveFieldAndUnreachableTargetStaysExplicit() throws {
        let missing = FieldCreativeControl.contribution(value: nil, confidence: 1, ageSeconds: 0, maximumAge: 1, depth: 1, bipolar: true, enabled: true)
        let baseline = try XCTUnwrap(CreativeFieldSearch.search(distance: 10, targetSeconds: 0.04))
        XCTAssertEqual(baseline, CreativeFieldSearch.search(distance: 10, targetSeconds: 0.04, contribution: missing))
        let actual = FieldCreativeControl.contribution(value: 1, confidence: 0.9, ageSeconds: 0.1, maximumAge: 1, depth: 0.5, bipolar: true, enabled: true)
        let modulated = try XCTUnwrap(CreativeFieldSearch.search(distance: 10, targetSeconds: 0.04, contribution: actual))
        XCTAssertEqual(modulated.targetSeconds, 0.05125, accuracy: 1e-12)
        let unreachable = try XCTUnwrap(CreativeFieldSearch.search(distance: 1, targetSeconds: 0.25))
        XCTAssertEqual(unreachable.mach, 0.6, accuracy: 1e-12)
        XCTAssertGreaterThan(try XCTUnwrap(unreachable.errors.last), 0.24)
        XCTAssertNil(CreativeFieldSearch.search(distance: .infinity, targetSeconds: 0))
        XCTAssertNil(CreativeFieldSearch.search(distance: 1, targetSeconds: 0.251))
    }
    func testSelectedFieldActuallyPrintsTwoReceiverArrivals() throws {
        for rate in [44_100.0,48_000,96_000] {
            let chosen = try XCTUnwrap(CreativeFieldSearch.search(distance: 30, targetSeconds: 0.0731))
            var impulse = [Float](repeating: 0, count: 100); impulse[0] = 0.8
            let rendered = try XCTUnwrap(CreativeFieldPrint.render(excitation: impulse, sampleRate: rate, leftSeconds: chosen.leftSeconds, rightSeconds: chosen.rightSeconds))
            let l = try XCTUnwrap(rendered.left.indices.max { abs(rendered.left[$0]) < abs(rendered.left[$1]) })
            let r = try XCTUnwrap(rendered.right.indices.max { abs(rendered.right[$0]) < abs(rendered.right[$1]) })
            XCTAssertLessThanOrEqual(abs(Double(l-r) - chosen.differenceSeconds * rate), 1.00001)
            XCTAssertEqual(rendered.gain, 1)
        }
    }
}
