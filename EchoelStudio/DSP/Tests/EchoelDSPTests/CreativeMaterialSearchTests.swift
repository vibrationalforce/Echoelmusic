import XCTest
@testable import EchoelDSP

final class CreativeMaterialSearchTests: XCTestCase {
    func testMeasuresActualRenderedCandidatesAndImprovesReferenceDistance() throws {
        let rate = 48_000.0
        let input: [Float] = (0..<8_000).map { i in
            Float(0.4 * sin(2 * Double.pi * 220 * Double(i)/rate) * exp(-Double(i)/3000))
        }
        let frequencies = [220.0,330,440]
        let target = try XCTUnwrap(CreativeFieldPrint.render(excitation: input, sampleRate: rate, leftSeconds: 0, rightSeconds: 0,
            materialFrequencies: frequencies, decay: 0.2, mix: 0.75)?.fingerprint)
        let found = try XCTUnwrap(CreativeMaterialSearch.match(excitation: input, sampleRate: rate, frequencies: frequencies, reference: target))
        XCTAssertEqual(found.evaluations, CreativeMaterialSearch.maximumEvaluations)
        XCTAssertEqual(found.mix, 0.75, accuracy: 1e-12)
        XCTAssertEqual(found.decay, 0.2, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(found.errors.last), 0, accuracy: 1e-12)
        XCTAssertTrue(zip(found.errors, found.errors.dropFirst()).allSatisfy { $0 >= $1 })
        XCTAssertLessThan(try XCTUnwrap(found.errors.last), try XCTUnwrap(found.errors.first))
        XCTAssertNil(CreativeMaterialSearch.match(excitation: input, sampleRate: rate, frequencies: frequencies, reference: target, cancelled: { true }))
    }
}
