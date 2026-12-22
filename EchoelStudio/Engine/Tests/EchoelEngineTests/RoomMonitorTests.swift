import EchoelCore
import EchoelDSP
import Foundation
import XCTest
@testable import EchoelEngine

final class RoomMonitorTests: XCTestCase {
    private let rate = 48_000.0
    private let cut = RoomCut(hz: 160, gainDB: -6, q: 4)

    /// Independent, non-interleaved planes. A repeated pointer would hide output leakage.
    private func render(_ channels: Int, source: [Float],
                        _ body: (UnsafePointer<UnsafeMutablePointer<Float>>) -> Void) -> [[Float]] {
        let planes = (0..<channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: source.count) }
        defer { planes.forEach { $0.deallocate() } }
        source.withUnsafeBufferPointer { data in
            guard let start = data.baseAddress else { return }
            for plane in planes { plane.initialize(from: start, count: data.count) }
        }
        planes.withUnsafeBufferPointer { data in
            if let start = data.baseAddress { body(start) }
        }
        return planes.map { Array(UnsafeBufferPointer(start: $0, count: source.count)) }
    }

    private func power(_ audio: [Float]) -> Double {
        audio.suffix(4_800).reduce(0.0) { $0 + Double($1) * Double($1) }
    }

    func testTwoIndependentOutputsOnAnEightChannelInterfaceAndPermanentDetach() throws {
        let shallow = RoomCut(hz: 160, gainDB: -3, q: 4)
        let monitor = try XCTUnwrap(RoomMonitor(sampleRate: rate, channels: 8, cuts: [2: [shallow], 7: [cut]]))
        let tone = (0..<12_000).map { (i: Int) -> Float in
            Float(0.25 * sin(2 * Double.pi * Double(i) / 300))
        }
        func play(_ count: Int) -> [[Float]] {
            render(count, source: tone) { monitor.process($0, channels: count, frames: tone.count) }
        }
        XCTAssertTrue(play(8).allSatisfy { $0 == tone }, "initially bypassed")
        monitor.enable(true)
        XCTAssertTrue(play(2).allSatisfy { $0 == tone }, "a different layout cannot use this profile")
        let wet = play(8)
        for channel in [0, 1, 3, 4, 5, 6] { XCTAssertTrue(wet[channel] == tone) }
        XCTAssertEqual(10 * log10(power(wet[2]) / power(tone)), -3, accuracy: 0.1)
        XCTAssertEqual(10 * log10(power(wet[7]) / power(tone)), -6, accuracy: 0.1)

        monitor.enable(false)
        let fade = play(8)
        XCTAssertNotEqual(fade[7][75], tone[75], "the cut fades out")
        XCTAssertTrue(fade[7].dropFirst(800).elementsEqual(tone.dropFirst(800)))
        XCTAssertTrue(play(8).allSatisfy { $0 == tone })
        monitor.enable(true)
        XCTAssertTrue(play(8)[7] == wet[7], "restarting begins with empty filter memory")
        monitor.detach()
        monitor.enable(true)
        XCTAssertTrue(play(8).allSatisfy { $0 == tone }, "a detached route cannot be re-enabled")
    }

    func testRejectsUnsafeFiltersAndInvalidHardwareLayouts() throws {
        for hz in [Double.nan, .infinity, 0, 22_050, 384_000] {
            XCTAssertNil(RoomMonitor(sampleRate: hz, channels: 2, cuts: [0: [cut]]))
            XCTAssertNil(RoomProbe(sampleRate: hz, channels: 2))
        }
        for count in [0, Track.outputChannelLimit + 1] {
            XCTAssertNil(RoomMonitor(sampleRate: rate, channels: count, cuts: [0: [cut]]))
            XCTAssertNil(RoomProbe(sampleRate: rate, channels: count))
        }
        XCTAssertNil(RoomMonitor(sampleRate: rate, channels: 2, cuts: [:]))
        XCTAssertNil(RoomMonitor(sampleRate: rate, channels: 2, cuts: [2: [cut]]))
        let invalid: [[RoomCut]] = [
            [], [cut, cut, cut, cut], [RoomCut(hz: 160, gainDB: 0.1, q: 4)],
            [RoomCut(hz: .nan, gainDB: -1, q: 4)], [RoomCut(hz: 160, gainDB: -7, q: 4)],
            [RoomCut(hz: 160, gainDB: -1, q: .infinity)]
        ]
        for bands in invalid {
            XCTAssertNil(RoomMonitor(sampleRate: rate, channels: 2, cuts: [0: [cut], 1: bands]))
        }
        let probe = try XCTUnwrap(RoomProbe(sampleRate: rate, channels: 2))
        XCTAssertFalse(probe.start(input: -1, output: 0))
        XCTAssertFalse(probe.start(input: Track.inputChannelLimit, output: 1))
        XCTAssertFalse(probe.start(input: 0, output: 2))
        XCTAssertFalse(probe.start(input: 0, output: 1, verify: [cut, cut, cut, cut]))
        XCTAssertNil(probe.requestedInput)
        XCTAssertTrue(probe.start(input: 0, output: 1))
    }

    private func feed(_ probe: RoomProbe, _ samples: [Float]) {
        samples.withUnsafeBufferPointer { data in
            if let base = data.baseAddress { probe.receive(base, count: data.count) }
        }
    }

    private func outputs(_ probe: RoomProbe, count: Int, frames: Int) -> [[Float]] {
        render(count, source: [Float](repeating: 1, count: frames)) {
            probe.render($0, count: count, frames: frames)
        }
    }

    private func silent(_ audio: [[Float]]) -> Bool {
        audio.allSatisfy { $0.allSatisfy { $0 == 0 } }
    }

    func testDisconnectedClippingAndCancellationStaySilentAndDiscardPartialMeasurements() throws {
        for bad in [Float.nan, .infinity, -0.99, 1] {
            let probe = try XCTUnwrap(RoomProbe(sampleRate: rate, channels: 2))
            XCTAssertTrue(probe.start(input: 0, output: 1))
            feed(probe, [0, bad, 0])
            XCTAssertTrue(probe.invalid)
            XCTAssertTrue(silent(outputs(probe, count: 2, frames: 16_384)))
            XCTAssertNil(probe.take())
        }
        let changed = try XCTUnwrap(RoomProbe(sampleRate: rate, channels: 2))
        XCTAssertTrue(changed.start(input: 0, output: 1))
        feed(changed, [0])
        XCTAssertTrue(silent(outputs(changed, count: 1, frames: 16_384)))
        XCTAssertTrue(changed.invalid)

        let stalled = try XCTUnwrap(RoomProbe(sampleRate: rate, channels: 2))
        XCTAssertTrue(stalled.start(input: 1, output: 0))
        feed(stalled, [Float](repeating: 0, count: Int(rate * 4.25)))
        XCTAssertTrue(stalled.invalid, "the input filled up without a complete output sweep")
        XCTAssertNil(stalled.take())

        let lostMic = try XCTUnwrap(RoomProbe(sampleRate: rate, channels: 2))
        XCTAssertFalse(lostMic.hasStarted)
        XCTAssertTrue(lostMic.start(input: 0, output: 1))
        XCTAssertTrue(lostMic.hasStarted)
        feed(lostMic, [0])
        for _ in 0..<20 { XCTAssertTrue(silent(outputs(lostMic, count: 2, frames: 512))) }
        XCTAssertTrue(lostMic.invalid)
        XCTAssertNil(lostMic.take())

        let stopped = try XCTUnwrap(RoomProbe(sampleRate: rate, channels: 2))
        XCTAssertTrue(stopped.start(input: 1, output: 0))
        feed(stopped, [Float](repeating: 0, count: 16_384))
        XCTAssertFalse(silent(outputs(stopped, count: 2, frames: 16_384)))
        stopped.cancel()
        feed(stopped, [0])
        XCTAssertTrue(silent(outputs(stopped, count: 2, frames: 16_384)))
        XCTAssertNil(stopped.requestedInput)
        XCTAssertNil(stopped.take())
        XCTAssertFalse(stopped.start(input: 1, output: 0))
    }

    /// Simulate a 512-frame return path with an 8 dB resonance. Feed only the selected
    /// output back to the mic, with both callbacks running until the recording is full.
    private func measure(_ probe: RoomProbe, input: Int, output: Int, verify: [RoomCut]) throws -> RoomResponse {
        XCTAssertTrue(probe.start(input: input, output: output, verify: verify))
        XCTAssertFalse(probe.start(input: 0, output: 0))
        XCTAssertEqual(probe.requestedInput, input)
        XCTAssertTrue(silent(outputs(probe, count: 8, frames: 16_384)), "wait for the microphone")
        XCTAssertNil(probe.take())
        var room = Biquad.make(.bell, hz: 160, gain: 8, q: 4, sampleRate: rate)
        var microphone = [Float](repeating: 0, count: 512)
        let length = Int(rate * 4.25)
        var expected: [Float] = []
        for _ in stride(from: 0, to: length, by: 512) {
            feed(probe, microphone)
            expected.append(contentsOf: microphone)
            let block = outputs(probe, count: 8, frames: 512)
            for i in block.indices where i != output {
                XCTAssertTrue(block[i].allSatisfy { $0 == 0 }, "leak on output \(i)")
            }
            XCTAssertTrue(block[output].allSatisfy { abs($0) <= 0.015 })
            microphone = block[output].map { room.process($0) }
        }
        XCTAssertTrue(probe.complete)
        XCTAssertNil(probe.requestedInput)
        XCTAssertTrue(silent(outputs(probe, count: 8, frames: 512)))
        XCTAssertFalse(probe.start(input: input, output: output), "an unread result cannot be overwritten")
        let actual = try XCTUnwrap(probe.take())
        XCTAssertTrue(actual.elementsEqual(expected.prefix(length)))
        XCTAssertNil(probe.take())
        XCTAssertFalse(probe.complete)
        return try RoomMeasurement.analyze(actual, sampleRate: rate, calibration: nil)
    }

    func testRemeasuringThroughTheProposedCutReducesThePeakAndTheNextOutputStartsDry() throws {
        let probe = try XCTUnwrap(RoomProbe(sampleRate: rate, channels: 8))
        let original = try measure(probe, input: 2, output: 7, verify: [])
        let peak = try XCTUnwrap(original.frequencies.firstIndex { abs($0 - 160) < 1 })
        XCTAssertGreaterThan(original.levelsDB[peak], 7)
        let cuts = RoomMeasurement.corrections([original])
        XCTAssertEqual(cuts.count, 1)
        let verified = try measure(probe, input: 2, output: 7, verify: cuts)
        XCTAssertEqual(original.levelsDB[peak] - verified.levelsDB[peak], 3, accuracy: 0.35)
        XCTAssertTrue(RoomMeasurement.acceptsVerification(before: original, after: verified, cuts: cuts))
        XCTAssertFalse(RoomMeasurement.acceptsVerification(before: original, after: original, cuts: cuts))
        XCTAssertFalse(RoomMeasurement.acceptsVerification(before: verified, after: original, cuts: cuts))
        let next = try measure(probe, input: 0, output: 1, verify: [])
        XCTAssertEqual(next.levelsDB[peak], original.levelsDB[peak], accuracy: 0.01)
    }
}
