import Foundation
import XCTest
@testable import EchoelDSP

final class SectionLoudnessTests: XCTestCase {
    private typealias Span = SectionLoudness.Span
    private func measure(_ left: [Float], _ right: [Float], rate: Double = 48_000,
                         spans: [Span]) throws -> [SectionLoudness.Reading] {
        try left.withUnsafeBufferPointer { l in
            try right.withUnsafeBufferPointer { r in
                try SectionLoudness.measure(left: l, right: r, sampleRate: rate, spans: spans)
            }
        }
    }
    private func tone(rate: Int, frames: Int, db: Double) -> [Float] {
        (0..<frames).map { Float(pow(10, db / 20) * sin(2 * .pi * 1000 * Double($0) / Double(rate))) }
    }
    private func value(_ reading: SectionLoudness.Reading) throws -> Double {
        guard case let .measured(value) = reading.integrated else {
            XCTFail("Expected actual loudness"); throw SectionLoudness.Failure.invalidMeasurement
        }
        return value
    }
    func testTwoSectionsAtThreeRates() throws {
        for rate in [44_100, 48_000, 96_000] {
            let n = rate * 2
            let audio = tone(rate: rate, frames: n, db: -23) + tone(rate: rate, frames: n, db: -11)
            let spans = [Span(startFrame: 0, endFrame: n), Span(startFrame: n, endFrame: 2*n)]
            let reports = try measure(audio, audio, rate: Double(rate), spans: spans)
            XCTAssertEqual(try value(reports[0]), -23, accuracy: 0.15)
            XCTAssertEqual(try value(reports[1]), -11, accuracy: 0.15)
            XCTAssertEqual(try value(reports[1]) - value(reports[0]), 12, accuracy: 0.02)
            XCTAssertEqual(reports.map(\.span), spans)
        }
    }
    func testSilenceAndShortSectionDiffer() throws {
        let audio = [Float](repeating: 0, count: 48_000)
        let reports = try measure(audio, audio, spans: [Span(startFrame: 0,endFrame: 100), Span(startFrame: 100,endFrame: 48_000)])
        XCTAssertEqual(reports[0].integrated, .insufficientDuration)
        XCTAssertEqual(reports[1].integrated, .belowGate)
        XCTAssertNil(reports[1].truePeakDBTP)
        XCTAssertNil(reports[1].samplePeakDBFS)
    }
    func testInterSamplePeakIsNotSamplePeak() throws {
        let a = (0..<48_000).map { Float(0.5 * sin(.pi / 2 * Double($0) + .pi/4)) }
        let r = try XCTUnwrap(measure(a, a, spans: [Span(startFrame: 0,endFrame: a.count)]).first)
        XCTAssertEqual(try XCTUnwrap(r.truePeakDBTP), -6.0206, accuracy: 0.3)
        XCTAssertEqual(try XCTUnwrap(r.samplePeakDBFS), -9.0309, accuracy: 0.01)
    }
    func testFramesOutsideSelectionDoNotCount() throws {
        let a: [Float] = [1,1] + tone(rate: 48_000, frames: 48_000, db: -23) + [1]
        let s = Span(startFrame: 2, endFrame: a.count-1)
        let r = try XCTUnwrap(measure(a, a, spans: [s]).first)
        XCTAssertEqual(try value(r), -23, accuracy: 0.15)
        XCTAssertEqual(try XCTUnwrap(r.samplePeakDBFS), -23, accuracy: 0.01)
    }
    func testRejectsOverlapAndInvalidBounds() throws {
        let a: [Float] = [0,0,0,0]
        for spans in [[Span(startFrame: -1,endFrame: 3)], [Span(startFrame: 2,endFrame: 5)], [Span(startFrame: 2,endFrame: 2)], [Span(startFrame: 0,endFrame: 3),Span(startFrame: 2,endFrame: 4)]] {
            XCTAssertThrowsError(try measure(a,a,spans:spans))
        }
        XCTAssertThrowsError(try measure(a,[0],spans:[]))
        XCTAssertThrowsError(try measure(a,a,rate:.nan,spans:[]))
    }
    func testMissingOrInvalidSamplesAreNotSilence() throws {
        XCTAssertThrowsError(try measure([0,.nan],[0,0],spans:[Span(startFrame:0,endFrame:2)])) { error in
            XCTAssertEqual(error as? SectionLoudness.Failure,.nonFinitePCM)
        }
    }
    func testEmptySelectionAndSectionLimit() throws {
        XCTAssertEqual(try measure([],[],spans:[]),[])
        let spans = Array(repeating: Span(startFrame:0,endFrame:1),count:SectionLoudness.maximumSections+1)
        XCTAssertThrowsError(try measure([0],[0],spans:spans)) { error in
            XCTAssertEqual(error as? SectionLoudness.Failure,.sectionLimit)
        }
    }
}
