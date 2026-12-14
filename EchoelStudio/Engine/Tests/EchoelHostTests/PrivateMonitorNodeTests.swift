import AVFoundation
import Foundation
import EchoelHost
import XCTest

final class PrivateMonitorNodeTests: XCTestCase {
    @MainActor
    func testProgramNodeTapCannotSeeTheSeparateHardwareMonitorBus() async throws {
        let engine = AVAudioEngine()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let program = Self.constant(format, 0.125)
        engine.attach(program)
        engine.connect(program, to: engine.mainMixerNode, format: format)
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1_024)
        let received = Samples()
        program.installTap(onBus: 0, bufferSize: 1_024, format: format) { @Sendable buffer, _ in
            received.push(buffer)
        }
        defer {
            engine.stop()
            program.removeTap(onBus: 0)
        }

        let monitor = try XCTUnwrap(PrivateMonitorNode.attach(to: engine, downstreamOf: program, format: format) {
            left, right, frames, _ in
            left.update(repeating: 0.25, count: frames)
            right.update(repeating: -0.25, count: frames)
        })
        let programBus = try XCTUnwrap(engine.outputConnectionPoints(for: program, outputBus: 0).first)
        let privateBus = try XCTUnwrap(engine.outputConnectionPoints(for: monitor, outputBus: 0).first)
        XCTAssertTrue(programBus.node === engine.mainMixerNode)
        XCTAssertTrue(privateBus.node === engine.mainMixerNode)
        XCTAssertNotEqual(programBus.bus, privateBus.bus)

        try engine.start()
        let block = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_024))
        var localCount = 0
        for _ in 0..<8 {
            let status = try engine.renderOffline(1_024, to: block)
            guard status == .success else { continue }
            let sides = try XCTUnwrap(block.floatChannelData)
            for i in 0..<Int(block.frameLength) where sides[0][i] > 0.3 && sides[1][i] < -0.05 {
                localCount += 1
            }
        }
        XCTAssertGreaterThan(localCount, 512, "The private branch is audible at the device mixer")
        let tapped = received.read()
        XCTAssertGreaterThan(tapped.count, 512, "Do not infer isolation from a tap that never ran")
        XCTAssertTrue(tapped.allSatisfy { abs($0 - 0.125) < 1e-6 })
    }

    @MainActor
    func testUnconnectedProgramAndNonStereoFailClosed() async throws {
        let engine = AVAudioEngine()
        let stereo = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let mono = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let program = Self.constant(stereo, 0.125)
        engine.attach(program)
        XCTAssertNil(PrivateMonitorNode.attach(to: engine, downstreamOf: program, format: stereo) { _, _, _, _ in })
        engine.connect(program, to: engine.mainMixerNode, format: stereo)
        XCTAssertNil(PrivateMonitorNode.attach(to: engine, downstreamOf: program, format: mono) { _, _, _, _ in })
    }

    private static func constant(_ format: AVAudioFormat, _ value: Float) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { @Sendable silence, _, frames, list in
            for buffer in UnsafeMutableAudioBufferListPointer(list) {
                buffer.mData?.assumingMemoryBound(to: Float.self).update(repeating: value, count: Int(frames))
            }
            silence.pointee = ObjCBool(false)
            return noErr
        }
    }

    private final class Samples: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Float] = []

        // Test recorder only; product graph callback has no lock or collection.
        func push(_ block: AVAudioPCMBuffer) {
            guard let sides = block.floatChannelData else { return }
            lock.lock()
            values.append(contentsOf: UnsafeBufferPointer(start: sides[0], count: Int(block.frameLength)))
            lock.unlock()
        }

        func read() -> [Float] {
            lock.lock()
            defer { lock.unlock() }
            return values
        }
    }
}
