import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelKernels

/// Squish's key in its kernel: handed before a block, heard by its compressor for that block, read
/// at each piece's own frames while a value glides.
final class SquishKeyKernelTests: XCTestCase {
    private let rate = 48_000.0

    /// The whole compressor mixed in, hard and fast: threshold −30 dB, ratio 16, attack 1 ms,
    /// release 20 ms, the detector open from 20 Hz.
    private func squish() -> EffectKernel {
        let kernel = EffectKernel(effect: .squish, sampleRate: rate)
        let values: [(String, Float)] = [("threshold", -30), ("ratio", 16), ("attack", 0.001), ("release", 0.02),
                                         ("detectorHighpass", 20), ("compMix", 1)]
        for (identifier, value) in values {
            guard let address = kernel.parameters.firstIndex(where: { $0.identifier == identifier }) else {
                XCTFail("no parameter \(identifier)")
                continue
            }
            kernel.setParameter(address, value)
        }
        return kernel
    }

    /// A 200 Hz tone at −34 dBFS: under the threshold by itself.
    private func pad(frames: Int) -> [Float] {
        (0..<frames).map { 0.02 * Float(sin(Double($0) * 2 * .pi * 200 / 48_000)) }
    }

    /// One block of `sound` through `kernel`, with `key` handed first when there is one.
    private func block(_ kernel: EffectKernel, _ sound: [Float], key: [Float]?) -> [Float] {
        var l = sound, r = sound
        let k = key ?? []
        l.withUnsafeMutableBufferPointer { a in
            r.withUnsafeMutableBufferPointer { b in
                k.withUnsafeBufferPointer { keyBuffer in
                    guard let x = a.baseAddress, let y = b.baseAddress else { return }
                    if key != nil { kernel.hear(keyLeft: keyBuffer.baseAddress, keyRight: keyBuffer.baseAddress) }
                    kernel.process(left: x, right: y, frames: a.count)
                }
            }
        }
        return l
    }

    /// The same tone at −1 dBFS: the detector hears above its high-pass, so a key of constant
    /// level would be heard as none.
    private func loudTone(frames: Int) -> [Float] {
        pad(frames: frames).map { 45 * $0 }
    }

    private func peak(_ samples: ArraySlice<Float>) -> Float {
        samples.map { Swift.abs($0) }.max() ?? 0
    }

    func testSquishHearsItsKeyForOneCall() {
        let kernel = squish()
        XCTAssertTrue(kernel.hearsKey)
        let sound = pad(frames: 4_800)
        let loud = loudTone(frames: 4_800)
        _ = block(kernel, sound, key: nil)
        let ducked = block(kernel, sound, key: loud)
        XCTAssertLessThan(peak(ducked.suffix(2_400)), 0.002, "the key holds the pad down by more than 20 dB")
        XCTAssertLessThan(kernel.gainReduction, -20)
        // The key held for that call only: the next blocks key themselves, and the pad, under the
        // threshold, comes back to the level it has without a key.
        var after = sound
        for _ in 0..<10 { after = block(kernel, sound, key: nil) }
        let plain = squish()
        var alone = sound
        for _ in 0..<12 { alone = block(plain, sound, key: nil) }
        XCTAssertEqual(peak(after[...]), peak(alone[...]), accuracy: 1e-4, "no key any more: the pad is back")
        XCTAssertGreaterThan(peak(alone[...]), 0.019, "the pad alone is not compressed")
        XCTAssertGreaterThan(kernel.gainReduction, -0.01)
    }

    func testAKeyIsReadAtEachPiecesOwnFramesWhileAValueGlides() {
        let kernel = squish()
        let sound = pad(frames: 1_024)
        _ = block(kernel, sound, key: nil)
        // A turned output glides: the next block is rendered in pieces of 32 frames.
        guard let output = kernel.parameters.firstIndex(where: { $0.identifier == "output" }) else { return XCTFail("no output") }
        kernel.setParameter(output, -1)
        // The key is silent but for the block's last 256 frames. Read from the block's start in
        // every piece, it would be silence throughout and hold nothing.
        let tone = loudTone(frames: 1_024)
        var key = [Float](repeating: 0, count: 1_024)
        for index in 768..<1_024 { key[index] = tone[index] }
        let out = block(kernel, sound, key: key)
        XCTAssertGreaterThan(peak(out[512..<768]), 0.015, "before the key's part: not held")
        XCTAssertLessThan(peak(out[960..<1_024]), 0.002, "under it: held")
    }
}
