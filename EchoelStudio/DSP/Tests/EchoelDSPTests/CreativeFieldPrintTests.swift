import XCTest
@testable import EchoelDSP

final class CreativeFieldPrintTests: XCTestCase {
    func testResonanceAndFingerprintUseIdenticalExcitation() throws {
        let rate = 48_000.0
        var source = [Float](repeating: 0, count: 4_800)
        source[0] = 0.8
        let dry = try XCTUnwrap(CreativeFieldPrint.render(excitation: source, sampleRate: rate, leftSeconds: 0.01, rightSeconds: 0.02))
        let wet = try XCTUnwrap(CreativeFieldPrint.render(excitation: source, sampleRate: rate, leftSeconds: 0.01, rightSeconds: 0.02, materialFrequencies: [220,330,440], decay: 0.2, mix: 0.65))
        XCTAssertEqual(wet.left.count, source.count + Int(ceil(0.22 * rate)))
        XCTAssertTrue(wet.left.allSatisfy(\.isFinite))
        XCTAssertGreaterThan(wet.left.dropFirst(600).reduce(0.0) { $0 + Double($1*$1) }, 0)
        XCTAssertNotEqual(wet.fingerprint, dry.fingerprint)
        XCTAssertEqual(wet.left.prefix(480).reduce(0,+), 0)
        XCTAssertEqual(wet.right.prefix(960).reduce(0,+), 0)
        XCTAssertLessThanOrEqual(wet.left.map(abs).max() ?? 1, 0.850001)
    }
    func testRefusesInvalidOrCancelledPrint() {
        XCTAssertNil(CreativeFieldPrint.render(excitation: [.nan], sampleRate: 48_000, leftSeconds: 0, rightSeconds: 0))
        XCTAssertNil(CreativeFieldPrint.render(excitation: [1], sampleRate: 48_000, leftSeconds: -1, rightSeconds: 0))
        XCTAssertNil(CreativeFieldPrint.render(excitation: [1], sampleRate: 48_000, leftSeconds: 0, rightSeconds: 0, mix: 0.5))
        XCTAssertNil(CreativeFieldPrint.render(excitation: [1], sampleRate: 48_000, leftSeconds: 0, rightSeconds: 0, cancelled: { true }))
    }
}
