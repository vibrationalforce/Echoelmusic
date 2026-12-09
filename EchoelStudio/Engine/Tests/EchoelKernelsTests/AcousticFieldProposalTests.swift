import XCTest
@testable import EchoelKernels

final class AcousticFieldProposalTests: XCTestCase {
    func testNeutralTargetPrefersNoFlow() throws {
        let c = AcousticFieldProposal.candidates(source: .zero, left: .init(-10,0,0), right: .init(10,0,0), axis: .init(1,0,0), targetDifferenceSeconds: 0)
        XCTAssertEqual(c.count, 8)
        XCTAssertEqual(try XCTUnwrap(c.first).mach, 0)
    }
    func testRequestedDelayDifferenceAndRepeatability() throws {
        let target = 61 / (343.0 * 0.4) - 61 / (343.0 * 1.6)
        let a = AcousticFieldProposal.candidates(source: .zero, left: .init(-61,0,0), right: .init(61,0,0), axis: .init(2,0,0), targetDifferenceSeconds: target)
        let b = AcousticFieldProposal.candidates(source: .zero, left: .init(-61,0,0), right: .init(61,0,0), axis: .init(2,0,0), targetDifferenceSeconds: target)
        XCTAssertEqual(a, b)
        let best = try XCTUnwrap(a.first)
        XCTAssertEqual(best.mach, 0.6, accuracy: 1e-14)
        XCTAssertEqual(best.differenceSeconds, target, accuracy: 1e-14)
        for (one,two) in zip(a,a.dropFirst()) { XCTAssertLessThanOrEqual(one.errorSeconds,two.errorSeconds) }
    }
    func testRejectsUnreachableDelayBudgetAndBadRequests() {
        XCTAssertTrue(AcousticFieldProposal.candidates(source: .zero, left: .init(-100,0,0), right: .init(100,0,0), axis: .init(1,0,0), targetDifferenceSeconds: 0, maximumDelaySeconds: 0.01).isEmpty)
        XCTAssertTrue(AcousticFieldProposal.candidates(source: .zero, left: .init(-1,0,0), right: .init(1,0,0), axis: .zero, targetDifferenceSeconds: 0).isEmpty)
        XCTAssertTrue(AcousticFieldProposal.candidates(source: .zero, left: .init(-1,0,0), right: .init(1,0,0), axis: .init(1,0,0), targetDifferenceSeconds: .nan).isEmpty)
    }
    func testZeroMachCapOnlyOneCandidateAndHonestResidual() throws {
        let a = AcousticFieldProposal.candidates(source: .zero, left: .init(-1,0,0), right: .init(1,0,0), axis: .init(1,0,0), targetDifferenceSeconds: 0.1, maximumMach: 0)
        XCTAssertEqual(a.count, 1)
        XCTAssertEqual(try XCTUnwrap(a.first).errorSeconds, 0.1, accuracy: 1e-14)
    }
}
