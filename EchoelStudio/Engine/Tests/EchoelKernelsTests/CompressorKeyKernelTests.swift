import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelKernels

/// The compressor's key in its kernel: handed before a block, heard for that block, read at each
/// piece's own frames while a value glides.
final class CompressorKeyKernelTests: XCTestCase {
    private let rate = 48_000.0

    private func compressor() -> EffectKernel {
        let kernel = EffectKernel(effect: .compressor, sampleRate: rate)
        for (identifier, value) in [("threshold", -20), ("ratio", 8), ("attack", 0.001), ("release", 0.05), ("knee", 0)] as [(String, Float)] {
            guard let address = kernel.parameters.firstIndex(where: { $0.identifier == identifier }) else {
                XCTFail("no parameter \(identifier)")
                continue
            }
            kernel.setParameter(address, value)
        }
        return kernel
    }

    private func pad(frames: Int) -> [Float] {
        (0..<frames).map { 0.05 * Float(sin(Double($0) * 2 * .pi * 220 / 48_000)) }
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

    func testTheCompressorHearsItsKeyForOneCallAndAnEffectWithoutADetectorDoesNot() {
        XCTAssertEqual(StandardEffect.allCases.filter { EffectKernel(effect: $0, sampleRate: rate).hearsKey }, [.compressor, .squish],
                       "the compressor, and Squish's compressor (`SquishKeyKernelTests`)")
        let kernel = compressor()
        let sound = pad(frames: 4_800)
        let loud = [Float](repeating: 0.9, count: 4_800)
        let ducked = block(kernel, sound, key: loud)
        XCTAssertLessThan(ducked.suffix(2_400).map { Swift.abs($0) }.max() ?? 1, 0.02, "the key holds the pad down")
        XCTAssertLessThan(kernel.gainReduction, -8)
        // The key held for that call only: the next blocks key themselves, and after a second of
        // its 50 ms release the pad is back where it came in.
        var after = sound
        for _ in 0..<10 { after = block(kernel, sound, key: nil) }
        let apart = zip(after, sound).map { (pair: (Float, Float)) -> Float in Swift.abs(pair.0 - pair.1) }.max() ?? 1
        XCTAssertLessThan(apart, 1e-5, "no key any more: the pad is far under the threshold")
        XCTAssertGreaterThan(kernel.gainReduction, -0.01)
        // An effect that hears no key ignores one.
        let limiter = EffectKernel(effect: .limiter, sampleRate: rate), plain = EffectKernel(effect: .limiter, sampleRate: rate)
        XCTAssertEqual(block(limiter, sound, key: loud), block(plain, sound, key: nil))
    }

    func testAKeyIsReadAtEachPiecesOwnFramesWhileAValueGlides() {
        let kernel = compressor()
        let sound = pad(frames: 1_024)
        _ = block(kernel, sound, key: nil)
        // A turned makeup glides: the next block is rendered in pieces of 32 frames.
        guard let makeup = kernel.parameters.firstIndex(where: { $0.identifier == "makeup" }) else { return XCTFail("no makeup") }
        kernel.setParameter(makeup, 0.5)
        // The key is silent but for the block's last 256 frames. Read from the block's start in
        // every piece, it would be silence throughout and hold nothing.
        var key = [Float](repeating: 0, count: 1_024)
        for index in 768..<1_024 { key[index] = 0.9 }
        let out = block(kernel, sound, key: key)
        XCTAssertGreaterThan(out[512..<768].map { Swift.abs($0) }.max() ?? 0, 0.045, "before the key's part: not held")
        XCTAssertLessThan(out[960..<1_024].map { Swift.abs($0) }.max() ?? 1, 0.02, "under it: held")
    }
}
