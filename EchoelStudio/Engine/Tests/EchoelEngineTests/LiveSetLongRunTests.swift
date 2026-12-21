import Foundation
import XCTest
import EchoelEngine

/// Exercise the production writer on disk. Neither fixture measures real-time USB performance.
final class LiveSetLongRunTests: XCTestCase {
    private typealias Archive = LiveSetArchive

    private func read<T: Decodable>(_ type: T.Type, _ folder: URL, _ name: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: folder.appendingPathComponent(name)))
    }

    /// Keep all 120 file promotions, including the 99 → 100 rollover. Shorten each
    /// part to one second at 8 kHz so the entire deterministic fixture fits in 4 MB.
    func testTwoHourRotationCountAndEveryPublishedFrameAtReducedRate() throws {
        let live = try Archive.Layout(rate: 48_000, inputs: Array(1...12), stereo: true)
        let parts = 120
        XCTAssertEqual(live.partFrames, 2_880_000)
        XCTAssertEqual(Int64(live.partFrames) * Int64(parts), 345_600_000)
        XCTAssertEqual(live.bytesPerSecond * 7_200, 16_588_800_000)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let layout = try Archive.Layout(rate: 8_000, inputs: [7], stereo: false, partSeconds: 1)
        let archive = try Archive(folder: folder, layout: layout)
        let total = 8_000 * parts
        // Distinct, exactly representable sample for every frame, including both sides of each join.
        func sample(_ index: Int) -> Float { Float(index + 1) / 1_048_576 }
        for start in stride(from: 0, to: total, by: 8_192) {
            let block = (start..<min(start + 8_192, total)).map(sample)
            try block.withUnsafeBufferPointer { try archive.write($0) }
        }
        XCTAssertEqual(archive.partCount, parts)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("end.json").path))
        try archive.finish(reason: "Stopped")

        try archive.verifyClosedFiles(expectedReason: "Stopped")
        var cursor: Int64 = 0
        for number in 1...parts {
            let dir = folder.appendingPathComponent(String(format: "Part-%06d", number))
            let part = try read(Archive.Part.self, dir, "part.json")
            XCTAssertEqual(part.startFrame, cursor)
            XCTAssertEqual(part.frames, 8_000)
            XCTAssertEqual(part.files, ["In-7.wav"])
            let wav = try Data(contentsOf: dir.appendingPathComponent("In-7.wav"))
            guard wav.count == 58 + 8_000 * 4 else { return XCTFail("Truncated part \(number)") }
            wav.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                for i in 0..<8_000 {
                    let bits = bytes.loadUnaligned(fromByteOffset: 58 + i * 4, as: UInt32.self)
                    guard UInt32(littleEndian: bits) == sample(Int(cursor) + i).bitPattern else {
                        return XCTFail("Discontinuity in part \(number), frame \(i)")
                    }
                }
            }
            cursor += Int64(part.frames)
        }
        let end = try read(Archive.End.self, folder, "end.json")
        XCTAssertEqual(end.frames, cursor)
        XCTAssertEqual(end.frames, Int64(total))
        XCTAssertEqual(end.parts, parts)
        XCTAssertEqual(end.reason, "Stopped")
        let entries = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(entries.count, parts + 2) // layout, exactly 120 complete parts and end
    }

    /// Keep one full 48 kHz minute. A missing frame after the next block must stop
    /// the input while the writer still has both sides of the boundary to drain.
    func testHardwareGapWhileMinuteBoundaryIsQueuedSealsOnlyTheValidPrefix() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let layout = try Archive.Layout(rate: 48_000, inputs: [1, 2], stereo: true)
        let archive = try Archive(folder: folder, layout: layout)
        let silence = [Float](repeating: 0, count: 8_192 * 2)
        var remaining = 2_880_000 - 256
        while remaining > 0 {
            let frames = min(remaining, 8_192)
            try silence.withUnsafeBufferPointer { block in
                try archive.write(UnsafeBufferPointer(rebasing: block.prefix(frames * 2)))
            }
            remaining -= frames
        }
        let ring = try XCTUnwrap(LiveInputRing(channels: [0, 1], capacityFrames: 1_024))
        let anchor = Int64(Int32.max) - 127
        func append(_ level: Float, time: Int64?) {
            let block = (0..<512).map { $0.isMultiple(of: 2) ? level : -level }
            block.withUnsafeBufferPointer { data in
                guard let first = data.baseAddress else { return XCTFail("Missing samples") }
                ring.append(frames: 256, sampleTime: time) { lane in
                    .init(first: first + lane, stride: 2, frames: 256)
                }
            }
        }
        append(0.25, time: anchor)
        append(0.5, time: nil)
        append(0.75, time: anchor + 513)
        append(1, time: anchor + 769)
        let fault = try XCTUnwrap(ring.fault)
        XCTAssertEqual(fault, .discontinuity)
        XCTAssertTrue(ring.isStopped)
        XCTAssertFalse(ring.isFinished)
        XCTAssertEqual(ring.totalFrames, 512)
        var drained = [Float](repeating: 0, count: 2_048)
        try drained.withUnsafeMutableBufferPointer { data in
            let first = try XCTUnwrap(data.baseAddress)
            let frames = ring.read(into: first, maxFrames: 1_024)
            XCTAssertEqual(frames, 512)
            try archive.write(UnsafeBufferPointer(start: first, count: frames * 2))
        }
        XCTAssertTrue(ring.isFinished)
        XCTAssertEqual(archive.sealedFrames, 2_880_000)
        try archive.finish(reason: fault.rawValue)
        let end = try read(Archive.End.self, folder, "end.json")
        XCTAssertEqual(end.parts, 2)
        XCTAssertEqual(end.frames, 2_880_256)
        XCTAssertEqual(end.reason, "discontinuity")

        for number in 1...2 {
            let dir = folder.appendingPathComponent(String(format: "Part-%06d", number))
            let part = try read(Archive.Part.self, dir, "part.json")
            let frames = number == 1 ? 2_880_000 : 256
            XCTAssertEqual(part.frames, frames)
            XCTAssertEqual(part.startFrame, number == 1 ? 0 : 2_880_000)
            let file = try FileHandle(forReadingFrom: dir.appendingPathComponent("In-1-2.wav"))
            defer { try? file.close() }
            let size = try file.seekToEnd()
            XCTAssertEqual(size, UInt64(58 + frames * 8))
            try file.seek(toOffset: UInt64(58 + (frames - 256) * 8))
            let tail = try XCTUnwrap(file.readToEnd())
            guard tail.count == 2_048 else { return XCTFail("Missing last block of part \(number)") }
            let level: Float = number == 1 ? 0.25 : 0.5
            tail.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                for i in 0..<512 {
                    let bits = bytes.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                    let expected = i.isMultiple(of: 2) ? level : -level
                    guard UInt32(littleEndian: bits) == expected.bitPattern else {
                        return XCTFail("Unexpected sample \(i) in part \(number)")
                    }
                }
            }
        }
    }

    func testEndManifestFailureStillCountsPublishedTail() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: folder) }
        let layout = try Archive.Layout(rate: 8_000, inputs: [3], stereo: false, partSeconds: 1)
        let archive = try Archive(folder: folder, layout: layout)
        let block = [Float](repeating: 0.125, count: 8_123)
        try block.withUnsafeBufferPointer { try archive.write($0) }
        XCTAssertEqual(archive.sealedFrames, 8_000)
        // Force a real filesystem error only after the final part has been promoted.
        let end = folder.appendingPathComponent("end.json", isDirectory: true)
        try manager.createDirectory(at: end, withIntermediateDirectories: false)
        try Data([1]).write(to: end.appendingPathComponent("keep"))
        XCTAssertThrowsError(try archive.finish(reason: "Stopped"))
        XCTAssertEqual(archive.sealedFrames, 8_123)
        XCTAssertEqual(archive.partCount, 2)
        let dir = folder.appendingPathComponent("Part-000002")
        let part = try read(Archive.Part.self, dir, "part.json")
        XCTAssertEqual(part.startFrame, 8_000)
        XCTAssertEqual(part.frames, 123)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("In-3.wav")).count, 58 + 123 * 4)
        XCTAssertThrowsError(try archive.verifyClosedFiles(expectedReason: "Stopped"))
    }

    func testNextPartCreationFailurePreservesPrefixFromSameWrite() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: folder) }
        let layout = try Archive.Layout(rate: 8_000, inputs: [1], stereo: false, partSeconds: 1)
        let archive = try Archive(folder: folder, layout: layout)
        try Data([1]).write(to: folder.appendingPathComponent("Writing-2.partial"))
        let block = [Float](repeating: 0.25, count: 8_192)
        XCTAssertThrowsError(try block.withUnsafeBufferPointer { try archive.write($0) })
        XCTAssertEqual(archive.sealedFrames, 8_000)
        XCTAssertEqual(archive.partCount, 1)
        let part = try read(Archive.Part.self, folder.appendingPathComponent("Part-000001"), "part.json")
        XCTAssertEqual(part.frames, 8_000)
        XCTAssertThrowsError(try archive.finish(reason: "Stopped"))
    }

    func testOnDeviceVerificationRejectsBrokenFilesAndWrongPartOffsets() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let layout = try Archive.Layout(rate: 48_000, inputs: [3, 4, 9, 10, 11, 12], stereo: true)
        let archive = try Archive(folder: folder, layout: layout)
        let block = [Float](repeating: 0.125, count: 6 * 512)
        try block.withUnsafeBufferPointer { try archive.write($0) }
        XCTAssertThrowsError(try archive.verifyClosedFiles(expectedReason: "Stopped"))
        try archive.finish(reason: "Stopped")
        try archive.verifyClosedFiles(expectedReason: "Stopped")
        XCTAssertThrowsError(try archive.verifyClosedFiles(expectedReason: "Interrupted"))
        let dir = folder.appendingPathComponent("Part-000001")
        let path = dir.appendingPathComponent("In-11-12.wav")
        let good = try Data(contentsOf: path)
        var damaged = good
        damaged[0] = 0
        try damaged.write(to: path)
        XCTAssertThrowsError(try archive.verifyClosedFiles(expectedReason: "Stopped"))
        try Data(good.dropLast()).write(to: path)
        XCTAssertThrowsError(try archive.verifyClosedFiles(expectedReason: "Stopped"))
        try good.write(to: path)
        try archive.verifyClosedFiles(expectedReason: "Stopped")
        let manifest = dir.appendingPathComponent("part.json")
        let prior = try Data(contentsOf: manifest)
        var values = try XCTUnwrap(JSONSerialization.jsonObject(with: prior) as? [String: Any])
        values["startFrame"] = 1
        try JSONSerialization.data(withJSONObject: values).write(to: manifest)
        XCTAssertThrowsError(try archive.verifyClosedFiles(expectedReason: "Stopped"))
        try prior.write(to: manifest)
        try archive.verifyClosedFiles(expectedReason: "Stopped")
        try FileManager.default.removeItem(at: path)
        XCTAssertThrowsError(try archive.verifyClosedFiles(expectedReason: "Stopped"))
    }
}
