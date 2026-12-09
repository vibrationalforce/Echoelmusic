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
    private func feed(_ accumulator: inout SectionLoudness.Accumulator, _ pcm: [Float]) throws {
        try pcm.withUnsafeBufferPointer { samples in
            guard let base = samples.baseAddress else { return }
            try accumulator.process(left: base, right: base, count: samples.count)
        }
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

    /// The same render cut into blocks of any size gives exactly the readings of one pass.
    func testAccumulatorGivesTheSameReadingsWhateverTheBlockSize() throws {
        let rate = 48_000
        let audio = tone(rate: rate, frames: rate, db: -23) + tone(rate: rate, frames: rate, db: -11)
            + tone(rate: rate, frames: rate / 2, db: -17)
        let spans = [Span(startFrame: 1_000, endFrame: rate), Span(startFrame: rate, endFrame: 2 * rate + 4_321),
                     Span(startFrame: 2 * rate + 10_000, endFrame: audio.count)]
        let whole = try measure(audio, audio, spans: spans)
        for block in [1, 7, 512, 4_800, 100_000] {
            var accumulator = try SectionLoudness.Accumulator(sampleRate: Double(rate), spans: spans)
            try audio.withUnsafeBufferPointer { pcm in
                guard let base = pcm.baseAddress else { return XCTFail("no samples") }
                var at = 0
                while at < pcm.count {
                    let count = Swift.min(block, pcm.count - at)
                    try accumulator.process(left: base + at, right: base + at, count: count)
                    at += count
                }
            }
            XCTAssertEqual(try accumulator.finish(), whole, "blocks of \(block)")
        }
    }

    func testAccumulatorRejectsASpanThatDidNotArriveWhole() throws {
        let audio = tone(rate: 48_000, frames: 48_000, db: -23)
        var accumulator = try SectionLoudness.Accumulator(sampleRate: 48_000,
                                                          spans: [Span(startFrame: 0, endFrame: 48_000)])
        try audio.withUnsafeBufferPointer { pcm in
            guard let base = pcm.baseAddress else { return XCTFail("no samples") }
            try accumulator.process(left: base, right: base, count: 47_999)
        }
        XCTAssertThrowsError(try accumulator.finish()) { error in
            XCTAssertEqual(error as? SectionLoudness.Failure, .invalidSpan)
        }
    }

    func testAccumulatorFindsNonFinitePCMInsideASpanOnly() throws {
        var accumulator = try SectionLoudness.Accumulator(sampleRate: 48_000, spans: [Span(startFrame: 2, endFrame: 4)])
        let ok: [Float] = [.nan, .infinity, 0, 0]
        try feed(&accumulator, ok)
        XCTAssertEqual(try accumulator.finish().count, 1, "frames outside every span are skipped, even when not finite")
        var again = try SectionLoudness.Accumulator(sampleRate: 48_000, spans: [Span(startFrame: 0, endFrame: 2)])
        let bad: [Float] = [0, .nan]
        XCTAssertThrowsError(try feed(&again, bad)) { error in
            XCTAssertEqual(error as? SectionLoudness.Failure, .nonFinitePCM)
        }
    }
}
