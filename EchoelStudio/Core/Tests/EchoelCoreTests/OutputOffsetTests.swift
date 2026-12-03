import Foundation
import XCTest
@testable import EchoelCore

/// The offset of a pair of headphones from two tap-alongs: the lag behind the click on each, the
/// difference kept per output on the device.
final class OutputOffsetTests: XCTestCase {
    /// Positions in beats for taps that come `lag` seconds after each of `count` clicks, with a
    /// small steady wobble of ±`wobble` seconds.
    private func taps(lag: Double, secondsPerBeat: Double, count: Int = 12, wobble: Double = 0.01) -> [Double] {
        (0..<count).map { (index: Int) -> Double in
            let jitter: Double = index % 2 == 0 ? wobble : -wobble
            return Double(index + 4) + (lag + jitter) / secondsPerBeat
        }
    }

    func testTheLagIsTheMedianTimeBehindTheClick() throws {
        let lag = try XCTUnwrap(OutputOffset.lag(beatPositions: taps(lag: 0.25, secondsPerBeat: 1.5), secondsPerBeat: 1.5))
        XCTAssertEqual(lag, 0.25, accuracy: 0.011)
    }

    func testATapJustBeforeTheClickCountsAsEarlyNotAsABeatLate() throws {
        let lag = try XCTUnwrap(OutputOffset.lag(beatPositions: taps(lag: -0.05, secondsPerBeat: 1.5), secondsPerBeat: 1.5))
        XCTAssertEqual(lag, -0.05, accuracy: 0.011)
    }

    /// The wrap point at 100 BPM: a tap up to `anticipation` before a click is early, one just
    /// later belongs to the click before it.
    func testTheWrapPointSplitsEarlyTapsFromLateOnes() throws {
        let beat = 0.6
        let early = try XCTUnwrap(OutputOffset.lag(beatPositions: taps(lag: -0.14, secondsPerBeat: beat, wobble: 0),
                                                   secondsPerBeat: beat))
        XCTAssertEqual(early, -0.14, accuracy: 1e-9)
        let late = try XCTUnwrap(OutputOffset.lag(beatPositions: taps(lag: 0.44, secondsPerBeat: beat, wobble: 0),
                                                  secondsPerBeat: beat))
        XCTAssertEqual(late, 0.44, accuracy: 1e-9)
    }

    /// Taps split between both sides of the wrap point are a guess once a quarter of them lie on
    /// the other side; a stray one or two are outvoted.
    func testTapsSplitAcrossTheWrapPointSayNothing() throws {
        let beat = 0.6
        func split(wrapped: Int) -> [Double] {
            (0..<12).map { index in Double(index + 4) + (index < wrapped ? -0.1 : 0.05) / beat }
        }
        XCTAssertNil(OutputOffset.lag(beatPositions: split(wrapped: 4), secondsPerBeat: beat))
        let mostly = try XCTUnwrap(OutputOffset.lag(beatPositions: split(wrapped: 2), secondsPerBeat: beat))
        XCTAssertEqual(mostly, 0.05, accuracy: 1e-9)
    }

    func testALongLatencyIsMeasuredWithASlowClick() throws {
        // AirPlay can be about 1.2 s late; at 40 BPM a beat is 1.5 s.
        let lag = try XCTUnwrap(OutputOffset.lag(beatPositions: taps(lag: 1.2, secondsPerBeat: 1.5), secondsPerBeat: 1.5))
        XCTAssertEqual(lag, 1.2, accuracy: 0.011)
    }

    func testTooFewOrScatteredTapsSayNothing() {
        let few = Array(taps(lag: 0.2, secondsPerBeat: 1.5).prefix(OutputOffset.minimumTaps - 1))
        XCTAssertNil(OutputOffset.lag(beatPositions: few, secondsPerBeat: 1.5))
        XCTAssertNil(OutputOffset.lag(beatPositions: taps(lag: 0.2, secondsPerBeat: 1.5, wobble: 0.1), secondsPerBeat: 1.5))
    }

    func testTheAllowedSpreadGrowsWithTheBeat() {
        // ±25 ms scatter: an interquartile range of 50 ms.
        XCTAssertNil(OutputOffset.lag(beatPositions: taps(lag: 0.2, secondsPerBeat: 0.5, wobble: 0.025), secondsPerBeat: 0.5),
                     "at 120 BPM the limit is 40 ms")
        XCTAssertNotNil(OutputOffset.lag(beatPositions: taps(lag: 0.2, secondsPerBeat: 1, wobble: 0.025), secondsPerBeat: 1),
                        "at 60 BPM it is 60 ms")
        XCTAssertEqual(OutputOffset.maximumSpread(secondsPerBeat: 0.25), 0.04)
    }

    func testNumbersThatAreNoneAreLeftOutOrRefused() {
        var positions = taps(lag: 0.2, secondsPerBeat: 1.5)
        positions.append(.nan)
        positions.append(.infinity)
        XCTAssertNotNil(OutputOffset.lag(beatPositions: positions, secondsPerBeat: 1.5), "the bad taps are dropped")
        for beat in [Double.nan, .infinity, 0, -1, 0.2] {
            XCTAssertNil(OutputOffset.lag(beatPositions: taps(lag: 0.1, secondsPerBeat: 1.5), secondsPerBeat: beat), "\(beat)")
        }
    }

    func testTheOffsetIsTheHeadphonesLagMinusTheSpeakers() {
        XCTAssertEqual(OutputOffset.offset(speakerLag: -0.03, headphonesLag: 0.17), 0.2, accuracy: 1e-9)
        XCTAssertEqual(OutputOffset.offset(speakerLag: 0.05, headphonesLag: 0.02), -0.03, accuracy: 1e-9,
                       "headphones that report more than they have")
        XCTAssertEqual(OutputOffset.offset(speakerLag: 0.5, headphonesLag: 0), -0.25, "at most a quarter second below")
        XCTAssertEqual(OutputOffset.offset(speakerLag: 0, headphonesLag: 5), 2, "at most two seconds")
        XCTAssertEqual(OutputOffset.offset(speakerLag: .nan, headphonesLag: 0.2), 0)
    }

    func testTheBookKeepsOneClampedOffsetPerOutput() {
        var book = OutputOffsetBook()
        XCTAssertEqual(book.offset(for: "Bluetooth A"), 0, "never measured")
        XCTAssertTrue(book.set(0.18, for: "Bluetooth A"))
        XCTAssertTrue(book.set(3, for: "AirPlay B"))
        XCTAssertEqual(book.offset(for: "Bluetooth A"), 0.18)
        XCTAssertEqual(book.offset(for: "AirPlay B"), 2)
        XCTAssertFalse(book.set(.nan, for: "Bluetooth A"))
        XCTAssertFalse(book.set(0.1, for: ""))
        XCTAssertEqual(book.offset(for: "Bluetooth A"), 0.18)
        book.remove("Bluetooth A")
        XCTAssertEqual(book.offset(for: "Bluetooth A"), 0)
    }

    func testTheBookStopsTakingNewOutputsAtItsCapacityButStillUpdatesKnownOnes() {
        var book = OutputOffsetBook()
        for index in 0..<OutputOffsetBook.capacity { XCTAssertTrue(book.set(0.1, for: "out \(index)")) }
        XCTAssertFalse(book.set(0.1, for: "one more"))
        XCTAssertTrue(book.set(0.3, for: "out 0"))
        XCTAssertEqual(book.offset(for: "out 0"), 0.3)
    }

    func testTheBookRoundTripsAndDropsWhatSetWouldNotKeep() throws {
        var book = OutputOffsetBook()
        book.set(0.2, for: "Bluetooth A")
        let data = try JSONEncoder().encode(book)
        XCTAssertEqual(try JSONDecoder().decode(OutputOffsetBook.self, from: data), book)
        let edited = Data(#"{"offsets":{"":0.1,"B":9,"C":-1,"D":0.25,"E":null,"F":"x"}}"#.utf8)
        let loaded = try JSONDecoder().decode(OutputOffsetBook.self, from: edited)
        XCTAssertEqual(loaded.offsets, ["B": 2, "C": -0.25, "D": 0.25])
        XCTAssertEqual(try JSONDecoder().decode(OutputOffsetBook.self, from: Data("{}".utf8)), OutputOffsetBook())
    }
}
