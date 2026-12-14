import AVFoundation
import Foundation

/// A second source into the hardware mixer, never a connection into or out of the tapped
/// program source. Attach only while the graph is stopped, after the program node is routed
/// to the main mixer. The caller owns route lifetime and disconnects or drops the node on rebuild.
public enum PrivateMonitorNode {
    public typealias Render = @Sendable (
        _ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>,
        _ frames: Int, _ routeSampleRate: Double
    ) -> Void

    @MainActor
    public static func attach(to engine: AVAudioEngine, downstreamOf program: AVAudioSourceNode,
                              format: AVAudioFormat, render: @escaping Render) -> AVAudioSourceNode? {
        guard !engine.isRunning, format.channelCount == 2, format.commonFormat == .pcmFormatFloat32,
              !format.isInterleaved, (8_000...192_000).contains(format.sampleRate),
              engine.attachedNodes.contains(program) else { return nil }
        let mixer = engine.mainMixerNode
        let hardware = engine.outputNode
        let output = engine.isInManualRenderingMode ? engine.manualRenderingFormat : hardware.inputFormat(forBus: 0)
        guard output.channelCount == 2, output.sampleRate == format.sampleRate else { return nil }
        let devicePath = engine.outputConnectionPoints(for: mixer, outputBus: 0)
        guard devicePath.count == 1, devicePath.first?.node === hardware else { return nil }
        let paths = engine.outputConnectionPoints(for: program, outputBus: 0)
        guard paths.count == 1, let programPath = paths.first, programPath.node === mixer else { return nil }
        let privateBus = mixer.nextAvailableInputBus
        guard privateBus != programPath.bus else { return nil }
        let node = makeSource(format: format, render: render)
        engine.attach(node)
        engine.connect(node, to: mixer, fromBus: 0, toBus: privateBus, format: format)
        let local = engine.outputConnectionPoints(for: node, outputBus: 0)
        let unchanged = engine.outputConnectionPoints(for: program, outputBus: 0)
        guard local.count == 1, local.first?.node === mixer, local.first?.bus == privateBus,
              unchanged.count == 1, unchanged.first?.node === mixer, unchanged.first?.bus == programPath.bus else {
            engine.detach(node)
            return nil
        }
        return node
    }

    private static func makeSource(format: AVAudioFormat, render: @escaping Render) -> AVAudioSourceNode {
        let rate = format.sampleRate
        return AVAudioSourceNode(format: format) { @Sendable silence, _, frameCount, bufferList in
            let count = Int(frameCount)
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            let bytes = count * MemoryLayout<Float>.stride
            guard buffers.count == 2, count > 0, buffers[0].mNumberChannels == 1, buffers[1].mNumberChannels == 1,
                  Int(buffers[0].mDataByteSize) >= bytes, Int(buffers[1].mDataByteSize) >= bytes,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self), left != right else {
                for buffer in buffers {
                    if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
                }
                silence.pointee = ObjCBool(true)
                return noErr
            }
            render(left, right, count, rate)
            silence.pointee = ObjCBool(false)
            return noErr
        }
    }
}
