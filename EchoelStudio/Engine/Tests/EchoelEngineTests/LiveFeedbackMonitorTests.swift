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
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: song), project: song, slots: [:],
                                      sampleRate: rate, generation: 1, monitoring: [id: 2], monitoringRight: [id: 3]))
        for i in 0..<40 {
            let (left, right) = render(engine, start: i * 256)
            XCTAssertEqual(left, right)
        }
        XCTAssertEqual(engine.feedbackFrequency, 0)
        engine.setFeedbackInput(2)
        for i in 0..<40 { _ = render(engine, start: i * 256) }
        let (filtered, dry) = render(engine, start: 40 * 256)
        XCTAssertEqual(engine.feedbackFrequency, 1_000, accuracy: 1)
        let rightPeak = try XCTUnwrap(dry.max())
        XCTAssertGreaterThan(rightPeak, 0.14)
        XCTAssertLessThan(try XCTUnwrap(filtered.max()), 0.5 * rightPeak)

        engine.setFeedbackInput(nil)
        XCTAssertEqual(engine.feedbackFrequency, 0)
        _ = render(engine, start: 41 * 256)
        let (left, right) = render(engine, start: 42 * 256)
        XCTAssertEqual(left, right)
        engine.setFeedbackInput(3)
        for i in 0..<40 { _ = render(engine, start: i * 256) }
        let (original, suppressed) = render(engine, start: 40 * 256)
        XCTAssertEqual(engine.feedbackFrequency, 1_000, accuracy: 1)
        let leftPeak = try XCTUnwrap(original.max())
        XCTAssertGreaterThan(leftPeak, 0.14)
        XCTAssertLessThan(try XCTUnwrap(suppressed.max()), 0.5 * leftPeak)

        // Off and back on within one callback must forget the previous cut.
        engine.setFeedbackInput(nil)
        engine.setFeedbackInput(3)
        XCTAssertEqual(engine.feedbackFrequency, 0)
        let (afterLeft, afterRight) = render(engine, start: 41 * 256)
        XCTAssertEqual(afterLeft, afterRight)
        engine.setFeedbackInput(Int.max)
        for i in 0..<40 { _ = render(engine, start: i * 256) }
        XCTAssertEqual(engine.feedbackFrequency, 0)
        XCTAssertFalse(engine.inputs.isWanted(1))
    }
}
