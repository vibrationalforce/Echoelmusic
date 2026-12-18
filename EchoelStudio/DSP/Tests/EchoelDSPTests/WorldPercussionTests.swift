import XCTest
@testable import EchoelDSP

final class WorldPercussionTests: XCTestCase {
    private func peak(_ samples: [Float]) -> Float {
        samples.reduce(Float.zero) { Swift.max($0, Swift.abs($1)) }
    }

    func testInvalidHitsAndClampedVelocity() {
        for pitch in [Int.min, 59, 68, Int.max] {
            XCTAssertTrue(WorldPercussion.bakeSample(note: pitch).isEmpty)
        }
        XCTAssertTrue(WorldPercussion.bakeSample(note: 64, velocity: Int.min).isEmpty)
        XCTAssertTrue(WorldPercussion.bakeSample(note: 64, velocity: 0).isEmpty)
        let loudest = WorldPercussion.bakeSample(note: 64, velocity: 127)
        XCTAssertTrue(loudest == WorldPercussion.bakeSample(note: 64, velocity: Int.max))
    }

    func testEveryStrokeIsRepeatableBoundedAndChangesColourWithForce() {
        for pitch in 60...67 {
            let full = WorldPercussion.bakeSample(note: pitch, velocity: 127)
            let soft = WorldPercussion.bakeSample(note: pitch, velocity: 48)
            XCTAssertTrue(full == WorldPercussion.bakeSample(note: pitch, velocity: 127))
            XCTAssertEqual(full.count, soft.count)
            XCTAssertTrue((4_800...48_000).contains(full.count))
            XCTAssertTrue(full.allSatisfy(\.isFinite))
            XCTAssertEqual(full.first, 0)
            XCTAssertEqual(full.last, 0)
            let loud = peak(full)
            let quiet = peak(soft)
            XCTAssertTrue((0.3...0.8).contains(loud))
            XCTAssertGreaterThan(quiet, 0.05)
            XCTAssertLessThan(quiet, loud / 2)
            let different = zip(soft, full).contains { pair in
                Swift.abs(pair.0 * loud - pair.1 * quiet) > 0.001
            }
            XCTAssertTrue(different, "Velocity only changed the gain on \(pitch)")
        }
    }

    func testMembranesAirAndMetalHaveDistinctShapes() throws {
        func reading(_ note: Int) throws -> SoundRuler.Reading {
            try XCTUnwrap(SoundRuler.measure(WorldPercussion.bakeSample(note: note)))
        }
        let dum = try reading(64)
        let tek = try reading(63)
        let slap = try reading(62)
        let shaker = try reading(65)
        let bell = try reading(66)
        XCTAssertLessThan(dum.crossingsLate, 220)
        XCTAssertGreaterThan(tek.crossingsLate, 300)
        XCTAssertLessThan(slap.fall20, dum.fall20)
        XCTAssertGreaterThan(shaker.crossingsEarly, 3_000)
        XCTAssertGreaterThan(bell.fall20, tek.fall20)
    }

    func testToneTiltsTheSpectrumWithoutChangingPadPeakOrLength() {
        // Difference energy relative to total energy increases with frequency.
        func brightness(_ samples: [Float]) -> Double {
            var previous = 0.0, difference = 0.0, energy = 0.0
            for sample in samples {
                let x = Double(sample)
                difference += (x - previous) * (x - previous)
                energy += x * x
                previous = x
            }
            return difference / Swift.max(energy, 1e-12)
        }
        for pitch in 60...67 {
            let warm = WorldPercussion.bakeSample(note: pitch, tone: -1)
            let neutral = WorldPercussion.bakeSample(note: pitch)
            let bright = WorldPercussion.bakeSample(note: pitch, tone: 1)
            XCTAssertEqual(warm.count, bright.count)
            XCTAssertEqual(peak(warm), peak(bright), accuracy: 1e-5)
            XCTAssertLessThan(brightness(warm), brightness(neutral))
            XCTAssertLessThan(brightness(neutral), brightness(bright))
        }
        XCTAssertTrue(WorldPercussion.bakeSample(note: 62, tone: .nan) == WorldPercussion.bakeSample(note: 62))
        XCTAssertTrue(WorldPercussion.bakeSample(note: 63, tone: 2) == WorldPercussion.bakeSample(note: 63, tone: 1))
    }

    func testExpressionFollowsOneVoiceWithoutDrivingAVideoCursor() throws {
        let tek = WorldPercussion.bakeSample(note: 63)
        let dum = WorldPercussion.bakeSample(note: 64)
        let buffer = try XCTUnwrap(SampleBuffer(samples: tek + dum, sampleRate: 48_000))

        func play(_ pitches: [UInt8], rhythm: Bool = true, bend: Float = 0,
                  pressure: Float = 0, slide: Float = 0) throws -> [Float] {
            var pads = SampleSlices(starts: [0, tek.count], frameCount: buffer.frameCount)
            pads.rhythmPads = rhythm
            var player = Sampler(patch: SamplerPatch(oneShot: true))
            player.setSample(buffer)
            player.setSlices(pads)
            for pitch in pitches {
                let handle = try XCTUnwrap(player.startNote(pitch: pitch, velocity: 100))
                if pitch == 36 {
                    player.expressVideoPad(handle, semitones: bend, pressure: pressure, slide: slide)
                }
            }
            var output = [Float](repeating: 0, count: 4_096)
            output.withUnsafeMutableBufferPointer { player.render(into: $0) }
            XCTAssertNil(player.videoPadPosition)
            return output
        }

        let plain = try play([36])
        let bent = try play([36], bend: 2)
        let harder = try play([36], pressure: 1)
        let softer = try play([36], slide: -1)
        XCTAssertTrue(bent != plain)
        XCTAssertGreaterThan(peak(harder), peak(plain))
        XCTAssertTrue(softer != plain)
        let legacy = try play([36], rhythm: false, bend: 2, pressure: 1, slide: -1)
        XCTAssertTrue(legacy == plain)
        let left = try play([36], bend: 2, pressure: 1, slide: -1)
        let right = try play([37])
        let together = try play([36, 37], bend: 2, pressure: 1, slide: -1)
        XCTAssertTrue(zip(together, zip(left, right)).allSatisfy { row in
            Swift.abs(row.0 - (row.1.0 + row.1.1)) < 1e-6
        })
    }

    func testRealSamplerPlaysEachSliceAndStopsBeforeTheNextOne() throws {
        var bank: [Float] = []
        var starts: [Int] = []
        for pitch in 60...67 {
            starts.append(bank.count)
            bank += WorldPercussion.bakeSample(note: pitch)
        }
        let buffer = try XCTUnwrap(SampleBuffer(samples: bank, sampleRate: Double(WorldPercussion.sampleRate)))
        let pads = SampleSlices(starts: starts, frameCount: bank.count)
        var player = Sampler(patch: SamplerPatch(oneShot: true))
        player.setSample(buffer)
        player.setSlices(pads)
        XCTAssertNil(player.startNote(pitch: 35, velocity: 127))
        XCTAssertNil(player.startNote(pitch: 44, velocity: 127))
        for index in 0..<8 {
            let pitch = UInt8(36 + index)
            let frames = Int(pads.stops[index] - pads.starts[index])
            var output = [Float](repeating: 0, count: frames + 1_024)
            player.noteOn(pitch: pitch, velocity: 115)
            player.noteOff(pitch: pitch)
            output.withUnsafeMutableBufferPointer { player.render(into: $0) }
            XCTAssertGreaterThan(peak(output), 0.05)
            XCTAssertTrue(output[frames...].allSatisfy { $0 == 0 })
            XCTAssertEqual(player.activeVoiceCount, 0)
        }
    }
}
