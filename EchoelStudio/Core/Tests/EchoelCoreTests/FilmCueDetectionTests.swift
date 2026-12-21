import XCTest
@testable import EchoelCore

final class FilmCueDetectionTests: XCTestCase {
    private func movement() -> FilmCueDetection {
        var detection = FilmCueDetection()
        let frames: [(Double, Float)] = [
            (0.012, 0), (0.05, 0), (0.085, 0), (0.126, 0), (0.158, 0),
            (0.190, 0.05), (0.2295, 0.26), (0.262, 0.30), (0.310, 0.30),
            (0.341, 0.30), (0.37, 0.30), (0.410, 0.30), (0.505, 0.30)
        ]
        for (timestamp, position) in frames {
            XCTAssertTrue(detection.add([position, 1 - position], at: timestamp))
        }
        return detection
    }

    func testBurstRetainsPresentationTimestampIncludingInPointGap() throws {
        let cues = movement().suggestions(cuts: [])
        XCTAssertEqual(cues.count, 1)
        let peak = try XCTUnwrap(cues.first)
        XCTAssertEqual(peak.kind, .whoosh)
        XCTAssertEqual(peak.seconds, 0.2295)
        XCTAssertEqual(peak.strength, 0.42, accuracy: 1e-6)
    }

    func testFastSwipeCreatesOneBurstEvenWhenCutDetectorFlagsItsPeak() {
        let cues = movement().suggestions(cuts: [0.2295])
        XCTAssertEqual(cues.map(\.kind), [.whoosh])
    }

    func testCutWinsOverNearbyMotionAndOnlyKnownFramesCanBeCued() throws {
        let cues = movement().suggestions(cuts: [-1, 0.012, 0.2, 0.310, 0.310, 50, .nan])
        XCTAssertEqual(cues.count, 1)
        let cut = try XCTUnwrap(cues.first)
        XCTAssertEqual(cut.kind, .hit)
        XCTAssertEqual(cut.seconds, 0.310)
    }

    func testStaticFootageFadeFlashAndSteadyMovementStayQuiet() {
        var still = FilmCueDetection(), pan = FilmCueDetection(), flash = FilmCueDetection()
        for index in 0..<60 {
            let time = Double(index) / 30
            let phase: Float = index.isMultiple(of: 2) ? 0.4 : 0.6
            let exposure = Float(index) / 60
            XCTAssertTrue(still.add([exposure, exposure, exposure], at: time))
            XCTAssertTrue(pan.add([phase, 1 - phase], at: time))
            XCTAssertTrue(flash.add(index == 31 ? [1, 0] : [0, 1], at: time))
        }
        for detector in [still, pan, flash] {
            XCTAssertEqual(detector.suggestions(cuts: []), [])
        }
    }

    func testRejectsBadGridAndTimestampWithoutAlteringHistory() {
        var scan = FilmCueDetection()
        XCTAssertFalse(scan.add([], at: 0))
        XCTAssertFalse(scan.add([.nan], at: 0))
        XCTAssertFalse(scan.add([0], at: -.infinity))
        XCTAssertTrue(scan.add([0], at: 0.04))
        XCTAssertFalse(scan.add([0], at: 0.04))
        XCTAssertFalse(scan.add([0], at: 0.03))
        XCTAssertFalse(scan.add([0], at: 30))
        XCTAssertFalse(scan.add([1, 0], at: 0.5))
        XCTAssertFalse(scan.add([1.1], at: 0.5))
        XCTAssertTrue(scan.add([1], at: 0.5))
        XCTAssertEqual(scan.suggestions(cuts: [0.5]), [FilmPictureCue(seconds: 0.5, kind: .hit, strength: 1)])
    }

    func testFrameBudgetRejectsExtraSamples() {
        var detection = FilmCueDetection()
        for index in 0..<FilmCueDetection.frameLimit {
            XCTAssertTrue(detection.add([0], at: Double(index) / 300))
        }
        XCTAssertFalse(detection.add([1], at: 29))
        XCTAssertEqual(detection.suggestions(cuts: [29]), [])
    }

    func testStrongestCutsSurviveBudgetInChronologicalOrder() {
        var scan = FilmCueDetection()
        XCTAssertTrue(scan.add([0], at: 0))
        let cuts = (1...18).map { Double($0) * 0.5 }
        for (index, time) in cuts.enumerated() {
            XCTAssertTrue(scan.add([index == 17 ? 1 : 0.1], at: time))
        }
        let cues = scan.suggestions(cuts: cuts)
        XCTAssertEqual(cues.count, FilmCueDetection.cueLimit)
        XCTAssertEqual(cues.map(\.seconds), Array(cuts.prefix(11)) + [9])
        XCTAssertEqual(cues, scan.suggestions(cuts: cuts))
    }
}
