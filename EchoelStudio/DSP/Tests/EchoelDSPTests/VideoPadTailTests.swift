import XCTest
@testable import EchoelDSP

final class VideoPadTailTests: XCTestCase {
    func testStereoStealKeepsEachSidesFilterAndOneReadPositionAcrossBlockSizes() throws {
        let left: [Float] = (0..<8192).map { $0.isMultiple(of: 2) ? 0.3 : -0.3 }
        let right: [Float] = (0..<8192).map { $0 < 4096 ? 0 : 0.2 }
        let pair = try XCTUnwrap(SampleBuffer(left: left, right: right, sampleRate: 48_000))
        let l = try XCTUnwrap(SampleBuffer(samples: left, sampleRate: 48_000))
        let r = try XCTUnwrap(SampleBuffer(samples: right, sampleRate: 48_000))
        func run(_ audio: SampleBuffer, stereo: Bool) throws -> ([Float], [Float]) {
            var sampler = Sampler(voiceCount: 1)
            var cuts = SampleSlices(starts: [0, 4096], frameCount: audio.frameCount, reversed: [true, false])
            cuts.videoPads = true
            sampler.setSlices(cuts)
            sampler.setSample(audio)
            var a: [Float] = [], b: [Float] = []
            func render(_ n: Int) {
                var x = [Float](repeating: 0, count: n)
                var y = x
                x.withUnsafeMutableBufferPointer { first in
                    y.withUnsafeMutableBufferPointer { second in
                        if stereo { XCTAssertTrue(sampler.renderVideoPair(left: first, right: second)) }
                        else { sampler.render(into: first) }
                    }
                }
                a += x
                b += y
            }
            let old = try XCTUnwrap(sampler.startNote(pitch: 37, velocity: 127))
            sampler.expressVideoPad(old, semitones: -2, pressure: 1, slide: -1)
            render(512)
            let new = try XCTUnwrap(sampler.startNote(pitch: 36, velocity: 100))
            sampler.expressVideoPad(new, semitones: -12, pressure: 0.75, slide: 1)
            if stereo {
                render(93)
                render(35)
                render(512)
            } else {
                render(640)
            }
            XCTAssertEqual(sampler.videoPadPosition?.frame, 4095 - 256)
            return (a, b)
        }
        let output = try run(pair, stereo: true)
        XCTAssertEqual(output.0, try run(l, stereo: false).0)
        XCTAssertEqual(output.1, try run(r, stereo: false).0)
        XCTAssertGreaterThan(output.1[520], 0.01)
        XCTAssertTrue(output.1.suffix(512).allSatisfy { $0 == 0 })
    }

    func testExtremeReadStepStopsBeforeIntegerConversionInVoiceAndStolenTail() throws {
        let audio = try XCTUnwrap(SampleBuffer(samples: [0.2, 0.4, 0.1], sampleRate: 48_000))
        var voice = SamplerVoice(envelope: .init(), sampleRate: 48_000)
        func render(_ count: Int) {
            var frames = [Float](repeating: 0, count: count)
            frames.withUnsafeMutableBufferPointer {
                voice.render(into: $0, sample: audio, level: 1, step: 0)
            }
            XCTAssertTrue(frames.allSatisfy(\.isFinite))
        }
        voice.start(pitch: 36, velocity: 127, increment: .greatestFiniteMagnitude, order: 1)
        render(1)
        voice.start(pitch: 37, velocity: 127, increment: .greatestFiniteMagnitude, order: 2)
        render(2)
        XCTAssertFalse(voice.isActive)
    }

    func testStealingKeepsTheOldMPEFilterAndStartsTheNewVoiceNeutral() throws {
        let samples: [Float] = (0..<4096).map { $0.isMultiple(of: 2) ? 0.5 : -0.5 }
        let audio = try XCTUnwrap(SampleBuffer(samples: samples, sampleRate: 48_000))
        var voice = SamplerVoice(envelope: .init(attack: 0.0001, decay: 0.0001, sustain: 1, release: 0.1),
                                 sampleRate: 48_000)
        func render(_ count: Int) -> [Float] {
            var buffer = [Float](repeating: 0, count: count)
            buffer.withUnsafeMutableBufferPointer {
                voice.render(into: $0, sample: audio, level: 1, step: 0, glide: 1)
            }
            return buffer
        }
        voice.start(pitch: 36, velocity: 127, increment: 1, order: 1)
        voice.express(semitones: 0, pressure: 1, slide: -1)
        let before = render(512)
        voice.start(pitch: 37, velocity: 127, increment: 1, order: 2)
        let tail = render(31) + render(SamplerVoice.stealFadeFrames - 31)
        let level = abs(before[511])
        XCTAssertGreaterThan(level, 0.04)
        XCTAssertLessThan(level, 0.05)
        for (frame, value) in tail.enumerated() {
            let ramp = 1 - Float(frame) / Float(tail.count)
            XCTAssertEqual(abs(value), level * ramp, accuracy: 0.00001)
        }
        XCTAssertEqual(abs(render(512)[511]), 0.5, accuracy: 0.00001)
    }
}
