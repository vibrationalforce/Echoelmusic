import EchoelCore
import Foundation
import XCTest
@testable import EchoelEngine

final class LiveFeedbackMonitorTests: XCTestCase {
    private let rate = 48_000.0

    /// Deliver the same growing tone to both sides of one stereo input.
    private func render(_ engine: EngineCore, start: Int) -> ([Float], [Float]) {
        let frames = 256
        let input = (0..<frames).map { (offset: Int) -> Float in
            let t = Double(start + offset) / rate
            let gain = Swift.min(0.25, 0.03 * exp(20 * t))
            return Float(gain * sin(2 * Double.pi * 1_000 * t))
        }
        engine.inputs.writeBlock {
            input.withUnsafeBufferPointer { data in
                guard let base = data.baseAddress else { return }
                engine.inputs.write(channel: 2, base, count: frames)
                engine.inputs.write(channel: 3, base, count: frames)
            }
        }
        var left = [Float](repeating: 0, count: frames), right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                engine.render(frameCount: frames, left: lp, right: rp)
            }
        }
        return (left, right)
    }

    func testOnlyTheSelectedMonitorChannelChangesAndBypassRestoresIt() throws {
        var song = Project()
        let id = TrackID()
        try Command.addTrack(id: id, name: "Stereo", kind: .audio, index: nil).apply(to: &song)
        let engine = EngineCore(sampleRate: rate)
        let reference = EngineCore(sampleRate: rate)
        for instance in [engine, reference] {
            instance.publish(EngineSnapshot(plan: PlaybackPlan(compiling: song), project: song, slots: [:],
                                            sampleRate: rate, generation: 1, monitoring: [id: 2], monitoringRight: [id: 3]))
        }
        // Centre pan can round the left and right gains differently. Compare each side
        // bit for bit with its own unfiltered counterpart at the same sample instead.
        func compare(_ block: Int, filtering channel: Int? = nil) -> ([Float], [Float]) {
            let actual = render(engine, start: block * 256)
            let dry = render(reference, start: block * 256)
            if channel != 2 { XCTAssertTrue(actual.0 == dry.0, "left changed at block \(block)") }
            if channel != 3 { XCTAssertTrue(actual.1 == dry.1, "right changed at block \(block)") }
            return actual
        }
        for i in 0..<40 { _ = compare(i) }
        XCTAssertEqual(engine.feedbackFrequency, 0)
        engine.setFeedbackInput(2)
        for i in 0..<40 { _ = compare(i, filtering: 2) }
        let (filtered, dry) = compare(40, filtering: 2)
        XCTAssertEqual(engine.feedbackFrequency, 1_000, accuracy: 1)
        let rightPeak = try XCTUnwrap(dry.max())
        XCTAssertGreaterThan(rightPeak, 0.14)
        XCTAssertLessThan(try XCTUnwrap(filtered.max()), 0.5 * rightPeak)

        engine.setFeedbackInput(nil)
        XCTAssertEqual(engine.feedbackFrequency, 0)
        _ = compare(41, filtering: 2) // allow the 5 ms release
        _ = compare(42)
        engine.setFeedbackInput(3)
        for i in 0..<40 { _ = compare(i, filtering: 3) }
        let (original, suppressed) = compare(40, filtering: 3)
        XCTAssertEqual(engine.feedbackFrequency, 1_000, accuracy: 1)
        let leftPeak = try XCTUnwrap(original.max())
        XCTAssertGreaterThan(leftPeak, 0.14)
        XCTAssertLessThan(try XCTUnwrap(suppressed.max()), 0.5 * leftPeak)

        // Off and back on within one callback must forget the previous cut.
        engine.setFeedbackInput(nil)
        engine.setFeedbackInput(3)
        XCTAssertEqual(engine.feedbackFrequency, 0)
        _ = compare(41)
        engine.setFeedbackInput(Int.max)
        for i in 0..<40 { _ = compare(i) }
        XCTAssertEqual(engine.feedbackFrequency, 0)
        XCTAssertFalse(engine.inputs.isWanted(1))
    }
}
