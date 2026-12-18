import Foundation
import XCTest
@testable import EchoelCore

/// A natural cycle heard as a tone: one over its period, doubled by whole octaves into octave 3;
/// its tempo is that tone seven octaves lower; its concert pitch puts it exactly on its key.
final class CycleToneTests: XCTestCase {
    func testAnExplicitPeriodProducesUsableSongSettings() throws {
        for seconds in [0.001, 0.1, 0.7, 1, 4, 800, 1000000] {
            let tone = try XCTUnwrap(CycleTone(periodSeconds: seconds))
            XCTAssertGreaterThanOrEqual(tone.hertz, CycleTone.lowestHertz)
            XCTAssertLessThan(tone.hertz, CycleTone.highestHertz)
            XCTAssertTrue((48...59).contains(tone.pitch))
            XCTAssertLessThanOrEqual(abs(tone.centsFromKey), 50 + 1e-9)
            XCTAssertTrue(MusicalContext.concertPitchRange.contains(tone.concertPitch))
            XCTAssertEqual(tone.tempo, tone.hertz * 60 / 128, accuracy: 1e-9)
        }
    }

    func testExistingSongKeepsItsNumericTuningAndTempo() throws {
        var song = Project(name: "Saved tuning")
        song.context.concertPitch = 432.10
        song.context.root = 1
        song.tempo = 150
        let restored = try ProjectCodec.decode(ProjectCodec.encode(song))
        XCTAssertEqual(restored.context, song.context)
        XCTAssertEqual(restored.tempo, song.tempo)
    }

    func testAnOctaveOfThePeriodIsTheSameTone() throws {
        let day = try XCTUnwrap(CycleTone(periodSeconds: 86_400))
        let half = try XCTUnwrap(CycleTone(periodSeconds: 43_200))
        let double = try XCTUnwrap(CycleTone(periodSeconds: 172_800))
        XCTAssertEqual(half.hertz, day.hertz, accuracy: 1e-9)
        XCTAssertEqual(double.hertz, day.hertz, accuracy: 1e-9)
        XCTAssertEqual(half.octaves, day.octaves - 1)
        XCTAssertEqual(double.octaves, day.octaves + 1)
        XCTAssertEqual(day.cycleHertz, 1.0 / 86_400, accuracy: 1e-15)
    }

    func testACycleFasterThanTheWindowIsHalvedIntoIt() throws {
        let fast = try XCTUnwrap(CycleTone(periodSeconds: 1.0 / 1_000), "1 kHz")
        XCTAssertEqual(fast.hertz, 250, accuracy: 1e-9)
        XCTAssertEqual(fast.octaves, -2)
    }

    func testAPeriodThatIsNotATimeHasNoTone() {
        XCTAssertNil(CycleTone(periodSeconds: 0))
        XCTAssertNil(CycleTone(periodSeconds: -86_400))
        XCTAssertNil(CycleTone(periodSeconds: .nan))
        XCTAssertNil(CycleTone(periodSeconds: .infinity))
        XCTAssertNil(CycleTone(periodSeconds: .greatestFiniteMagnitude), "too slow to double into hearing")
        XCTAssertNil(CycleTone(periodSeconds: .leastNonzeroMagnitude), "too fast to halve into hearing")
    }
}
