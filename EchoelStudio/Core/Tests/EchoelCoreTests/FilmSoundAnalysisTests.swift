import EchoelCore
import XCTest

final class FilmSoundAnalysisTests: XCTestCase {
    func testIntentInBothLanguages() {
        XCTAssertEqual(FilmSoundKind.infer("Ein kurzer Mausklick."), .click)
        XCTAssertEqual(FilmSoundKind.infer("an airy SWIPE!"), .whoosh)
        XCTAssertEqual(FilmSoundKind.infer("Glockenton"), .chime)
        XCTAssertEqual(FilmSoundKind.infer("ansteigendes Rauschen"), .rise)
        XCTAssertEqual(FilmSoundKind.infer("deep impact"), .hit)
        XCTAssertEqual(FilmSoundKind.infer(""), .hit)
    }

    func testAlignmentIncludesPrerollAndIgnoresIsolatedNoiseSpike() throws {
        var mono = [Float](repeating: 0, count: 8_000)
        mono[240] = 0.001
        mono[800] = -0.5
        mono[1_600] = 1
        for i in 2_400...2_439 { mono[i] = i == 2_410 ? 0.95 : 0.6 }
        let measured = try XCTUnwrap(FilmSoundAnalysis.measure(mono, rate: 8_000))
        XCTAssertEqual(measured.onsetSeconds, 0.1, accuracy: 1e-10)
        XCTAssertEqual(measured.peakSeconds, 2_410.0 / 8_000, accuracy: 1e-10)
        XCTAssertEqual(measured.duration, 1)
        XCTAssertEqual(measured.peak, 1)
        XCTAssertEqual(measured.activeDuration, 1_640.0 / 8_000, accuracy: 1e-10)
    }

    func testAcousticMatchIsIndependentOfGainAndTrailingSilence() throws {
        let source = FilmSoundAnalysis.synthesize(.click, seed: 1, rate: 44_100)
        let padded = source.map { $0 * 0.25 } + [Float](repeating: 0, count: 10_000)
        let original = try XCTUnwrap(FilmSoundAnalysis.measure(source, rate: 44_100))
        let quieter = try XCTUnwrap(FilmSoundAnalysis.measure(padded, rate: 44_100))
        let prompt = "short bright click"
        XCTAssertEqual(FilmSoundAnalysis.score(original, prompt: prompt),
                       FilmSoundAnalysis.score(quieter, prompt: prompt), accuracy: 1e-8)
    }

    func testEachDesignRanksAheadOfOtherDesignsAndChangesWithSeed() throws {
        for rate in [44_100.0, 48_000.0] {
            let candidates = try FilmSoundKind.allCases.map { kind -> FilmSoundFeatures in
                let samples = FilmSoundAnalysis.synthesize(kind, seed: 42, rate: rate)
                XCTAssertEqual(samples, FilmSoundAnalysis.synthesize(kind, seed: 42, rate: rate))
                XCTAssertNotEqual(samples, FilmSoundAnalysis.synthesize(kind, seed: 43, rate: rate))
                XCTAssertEqual(samples.first, 0)
                XCTAssertEqual(samples.last, 0)
                let features = try XCTUnwrap(FilmSoundAnalysis.measure(samples, rate: rate))
                XCTAssertLessThanOrEqual(features.onsetSeconds, features.peakSeconds)
                XCTAssertLessThan(features.peakSeconds, features.duration)
                XCTAssertTrue((0.3...0.5).contains(features.peak))
                return features
            }
            for (index, kind) in FilmSoundKind.allCases.enumerated() {
                let values = candidates.map { FilmSoundAnalysis.score($0, prompt: kind.rawValue) }
                XCTAssertTrue(values.allSatisfy { (0...1).contains($0) })
                for other in values.indices where other != index {
                    XCTAssertGreaterThan(values[index], values[other], kind.rawValue)
                }
            }
        }
    }

    func testInvalidAudioAndRatesAreRejected() {
        for rate in [Double.nan, .infinity, -44_100, 0, 1_000_000] {
            XCTAssertNil(FilmSoundAnalysis.measure([0, 1], rate: rate))
            XCTAssertTrue(FilmSoundAnalysis.synthesize(.chime, seed: .max, rate: rate).isEmpty)
        }
        let bad: [[Float]] = [[], [0, 0], [1, 1, 1], [0, .nan, 1], [.infinity, 1],
                              [Float](repeating: 1, count: 480_001)]
        for samples in bad { XCTAssertNil(FilmSoundAnalysis.measure(samples, rate: 8_000)) }
    }
}
