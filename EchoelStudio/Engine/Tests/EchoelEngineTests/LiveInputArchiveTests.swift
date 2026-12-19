import Foundation
import XCTest
@testable import EchoelEngine

/// Exercise the same producer and consumer boundary as a device, then read the result
/// without the archive's encoder. Input order, wrap, drain and part lengths differ.
final class LiveInputArchiveTests: XCTestCase {
    func testSixteenInputsRemainSampleAlignedThroughDiskRotation() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let inputs = [15, 16] + Array(1...14)
        let layout = try LiveSetArchive.Layout(rate: 8_000, inputs: inputs, stereo: true, partSeconds: 1)
        let archive = try LiveSetArchive(folder: folder, layout: layout)
        let ring = try XCTUnwrap(LiveInputRing(channels: inputs.map { $0 - 1 }, capacityFrames: 811))
        let total = 16_125
        let width = inputs.count
        var interleaved = [Float](repeating: 0, count: 509 * width)
        var copied = [Float](repeating: 0, count: 197 * width)
        func signal(_ frame: Int, _ lane: Int) -> Float {
            Float(frame * 16 + lane) / 262_144
        }
        for start in stride(from: 0, to: total, by: 509) {
            let length = min(509, total - start)
            for i in 0..<length {
                for lane in 0..<width {
                    interleaved[i * width + lane] = signal(start + i, lane)
                }
            }
            interleaved.withUnsafeBufferPointer { block in
                guard let p = block.baseAddress else { return XCTFail("Missing fixture") }
                ring.append(frames: length, sampleTime: Int64(start)) { lane in
                    .init(first: p + lane, stride: width, frames: length)
                }
            }
            try copied.withUnsafeMutableBufferPointer { block in
                guard let p = block.baseAddress else { return XCTFail("Missing scratch") }
                while true {
                    let n = ring.read(into: p, maxFrames: 197)
                    if n == 0 { break }
                    try archive.write(UnsafeBufferPointer(start: p, count: n * width))
                }
            }
        }
        ring.stop()
        XCTAssertTrue(ring.isFinished)
        XCTAssertNil(ring.fault)
        try archive.finish(reason: "test")
        XCTAssertEqual(archive.sealedFrames, Int64(total))
        XCTAssertEqual(archive.partCount, 3)

        for number in 1...3 {
            let part = folder.appendingPathComponent(String(format: "Part-%06d", number))
            let start = (number - 1) * 8_000
            let length = min(total - start, 8_000)
            let json = try Data(contentsOf: part.appendingPathComponent("part.json"))
            let meta = try JSONDecoder().decode(LiveSetArchive.Part.self, from: json)
            XCTAssertEqual(meta.startFrame, Int64(start))
            XCTAssertEqual(meta.frames, length)
            XCTAssertEqual(meta.files.count, 8)
            for offset in stride(from: 0, to: width, by: 2) {
                let left = inputs[offset], right = inputs[offset + 1]
                let file = part.appendingPathComponent("In-\(left)-\(right).wav")
                let data = try Data(contentsOf: file)
                guard data.count == 58 + length * 8 else { return XCTFail("Wrong stereo WAV length") }
                data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                    func word(_ index: Int) -> UInt32 {
                        UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: index, as: UInt32.self))
                    }
                    XCTAssertEqual(word(4), UInt32(data.count - 8))
                    XCTAssertEqual(word(24), 8_000)
                    XCTAssertEqual(word(46), UInt32(length))
                    XCTAssertEqual(word(54), UInt32(length * 8))
                    for i in 0..<length {
                        let position = 58 + i * 8
                        guard word(position) == signal(start + i, left - 1).bitPattern,
                              word(position + 4) == signal(start + i, right - 1).bitPattern else {
                            return XCTFail("Frame mismatch at \(start + i), input pair \(left)/\(right)")
                        }
                    }
                }
            }
        }
    }
}
