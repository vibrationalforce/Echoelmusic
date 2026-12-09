import XCTest
@testable import EchoelCore

final class BoundedVariationsTests: XCTestCase {
    func testKeepsDistinctValuesInSeedOrder() {
        let choices = BoundedVariations.collect(startingAt: 10, propose: { Int($0 % 3) }, equivalent: ==)
        XCTAssertEqual(choices.map(\.seed), [10, 11, 12])
        XCTAssertEqual(choices.map(\.value), [1, 2, 0])
    }
    func testSearchIsDeterministic() {
        let a = BoundedVariations.collect(startingAt: 42, propose: { $0 }, equivalent: ==)
        let b = BoundedVariations.collect(startingAt: 42, propose: { $0 }, equivalent: ==)
        XCTAssertEqual(a.map(\.seed), b.map(\.seed))
        XCTAssertEqual(a.map(\.value), b.map(\.value))
        XCTAssertEqual(a.count, 8)
    }
    func testSparseAndEmptyProposals() {
        let a = BoundedVariations.collect(startingAt: 0, propose: { $0 % 7 == 0 ? $0 : nil }, equivalent: ==)
        XCTAssertEqual(a.map(\.seed), [0, 7, 14, 21, 28])
        let b: [BoundedVariations.Choice<Int>] = BoundedVariations.collect(startingAt: 0, propose: { _ in nil }, equivalent: ==)
        XCTAssertTrue(b.isEmpty)
    }
    func testBoundsAndShortCircuit() {
        var calls = 0
        let a = BoundedVariations.collect(startingAt: 0, count: .max, attempts: .max, propose: { _ -> Int? in calls += 1; return 0 }, equivalent: ==)
        XCTAssertEqual(a.count, 1)
        XCTAssertEqual(calls, 32)
        calls = 0
        let b = BoundedVariations.collect(startingAt: 0, count: .max, attempts: .max, propose: { seed in calls += 1; return seed }, equivalent: ==)
        XCTAssertEqual(b.count, 8)
        XCTAssertEqual(calls, 8)
    }
    func testZeroNegativeAndExplicitLimits() {
        for count in [0, -1, .min] {
            let a = BoundedVariations.collect(startingAt: 0, count: count, propose: { _ -> Int? in XCTFail("No proposal expected"); return 0 }, equivalent: ==)
            XCTAssertTrue(a.isEmpty)
        }
        let b = BoundedVariations.collect(startingAt: 0, attempts: 2, propose: { $0 }, equivalent: ==)
        XCTAssertEqual(b.map(\.seed), [0, 1])
        let c = BoundedVariations.collect(startingAt: 0, attempts: 0, propose: { $0 }, equivalent: ==)
        XCTAssertTrue(c.isEmpty)
    }
    func testSeedWrapsWithoutOverflow() {
        let a = BoundedVariations.collect(startingAt: .max - 1, count: 4, propose: { $0 }, equivalent: ==)
        XCTAssertEqual(a.map(\.seed), [UInt64.max - 1, UInt64.max, 0, 1])
    }
    func testCustomEquivalenceIgnoresPresentationMetadata() {
        struct Fixture { let musicalValue: UInt64; let presentation: UInt64 }
        let a = BoundedVariations.collect(startingAt: 0, propose: { Fixture(musicalValue: $0 % 2, presentation: $0) }, equivalent: { $0.musicalValue == $1.musicalValue })
        XCTAssertEqual(a.map(\.seed), [0, 1])
    }
}
