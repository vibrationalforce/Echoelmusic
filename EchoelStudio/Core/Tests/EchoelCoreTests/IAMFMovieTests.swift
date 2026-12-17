import Foundation
import XCTest
@testable import EchoelCore

final class IAMFMovieTests: XCTestCase {
    private let fm = FileManager.default
    private let unit = 11_532

    private func word(_ value: Int) -> Data {
        var big = UInt32(value).bigEndian
        return withUnsafeBytes(of: &big) { Data($0) }
    }

    private func words(_ values: [Int]) -> Data {
        values.reduce(into: Data()) { $0 += word($1) }
    }

    private func box(_ type: String, _ payload: Data) -> Data {
        word(8 + payload.count) + Data(type.utf8) + payload
    }

    private func decode(_ encoded: String) throws -> Data {
        try XCTUnwrap(Data(base64Encoded: encoded))
    }

    // Three 32×32 blue x264 pictures (30 fps, no B frames). These are real AVC
    // samples, stripped of the optional encoder identification SEI.
    private func pictures() throws -> [Data] {
        try ["AAAAGGWIhAv//ttb8yyqUoqtDkb6MJL9Z2SC/Q==", "AAAAB0GaOxCv/lY=", "AAAAC0GaTwhkymEJ//5P"].map(decode)
    }

    // Test the container independently of the Apple frameworks and the engine.
    // 600 movie ticks per second, 48,000 media ticks per second, 2 padded chunks.
    private func picture(wide: Bool) throws -> Data {
        let frames = try pictures()
        let ftyp = box("ftyp", Data("iso6".utf8) + word(0) + Data("iso6avc1".utf8))
        let prefix = ftyp + box("free", Data(count: 2)) + box("free", Data(count: 4))
        let start = prefix.count + (wide ? 16 : 8) + 2
        let last = start + frames[0].count + frames[1].count + 5
        let gap = Data(repeating: 0xfe, count: 5)
        let bytes = Data(count: 2) + frames[0] + frames[1] + gap + frames[2] + gap
        let mdat = wide ? word(1) + Data("mdat".utf8) + words([0, bytes.count + 16]) + bytes : box("mdat", bytes)
        let version = wide ? 1 << 24 : 0
        let date = Data(count: wide ? 16 : 8)
        let matrix = words([65536, 0, 0, 0, 65536, 0, 0, 0, 1 << 30])
        func ticks(_ count: Int) -> Data { wide ? words([0, count]) : word(count) }
        let clock = word(600) + ticks(60)
        let mv = word(version) + date + clock + words([65536, 1 << 24, 0, 0])
        let mvhd = box("mvhd", mv + matrix + Data(count: 24) + word(2))
        let tk = word(version + 3) + date + words([1, 0]) + ticks(60)
        let tkhd = box("tkhd", tk + Data(count: 16) + matrix + words([32 << 16, 32 << 16]))
        let mdhd = box("mdhd", word(version) + date + word(48_000) + ticks(4800) + word(0x55c40000))
        let hdlr = box("hdlr", words([0, 0]) + Data("vide".utf8) + Data(count: 13))
        let elst = box("elst", words([version, 1]) + ticks(60) + ticks(0) + word(65536))
        let avc = try decode("AAAAM2F2Y0MBZAAK/+EAFmdkAAqsshLYCIAAAAMAgAAAHgeJEyQBAAZo68PLIsD9+PgA")
        let visual = words([0, 1]) + Data(count: 16) + words([0x00200020, 0x00480000, 0x00480000, 0])
        let entry = visual + Data([0, 1]) + Data(count: 32) + word(0x0018ffff) + avc + word(0)
        let stsd = box("stsd", words([0, 1]) + box("avc1", entry))
        let stts = box("stts", words([0, 2, 1, 1600, 2, 1600]))
        let stss = box("stss", words([0, 1, 1]))
        let stsc = box("stsc", words([0, 2, 1, 2, 1, 2, 1, 1]))
        let stsz = box("stsz", words([0, 0, 3] + frames.map(\.count)))
        let offsets = box(wide ? "co64" : "stco", words([0, 2]) + ticks(start) + ticks(last))
        let cslg = box("cslg", word(version) + Data(count: wide ? 32 : 16) + ticks(4800))
        let stbl = box("stbl", stsd + stts + stss + stsc + stsz + offsets + cslg)
        let dinf = box("dinf", box("dref", words([0, 1]) + box("url ", word(1))))
        let minf = box("minf", box("vmhd", words([1, 0, 0])) + dinf + stbl)
        let mdia = box("mdia", mdhd + hdlr + minf)
        let trak = box("trak", tkhd + box("edts", elst) + mdia)
        return prefix + mdat + box("moov", mvhd + trak)
    }

    // EchoelEngine descriptors, then five four-plane temporal units with unique byte markers.
    private func scene() throws -> Data {
        var data = try decode("+AZpYW1mAAAADwBpcGNtwAcAAAEYAAC7gAgQACAABAABAgMAAAQEAAECAxA1AAFlbgBFY2hvZWwgQXJjAAEBAEVjaG9lbCBBcmMAAABlgPcCgAAAZID3AoAAAAGAAO3O/PA=")
        for packet in 0..<5 {
            for plane in 0..<4 {
                data += Data([UInt8((6 + plane) << 3), 192, 22])
                data += Data(repeating: UInt8(4 * packet + plane), count: 2880)
            }
        }
        return data
    }

    private func folder(_ test: (URL, URL, URL) throws -> Void) throws {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        try test(root.appendingPathComponent("input.mp4"), root.appendingPathComponent("scene.iamf"),
                 root.appendingPathComponent("output.mp4"))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains(where: { $0.hasPrefix(".iamf-") }))
    }

    private func payload(_ tag: String, in data: Data) throws -> Int {
        try XCTUnwrap(data.range(of: Data(tag.utf8))).upperBound
    }

    func testPlanUsesFirstCommonBoundaryIncludingAudioTail() throws {
        let tail = try IAMFMovie.plan(audioSamples: 144_137, pictureFrames: 90, fps: 30)
        XCTAssertEqual(tail.audioSamples, 148_800)
        XCTAssertEqual(tail.pictureFrames, 93)
        for rate in [24, 25, 30, 48, 50, 60] {
            for frames in [1, 2, 3, 73, 125, 192, 285_001] {
                let step = 48_000 / rate
                let planned = try IAMFMovie.plan(audioSamples: 1, pictureFrames: frames, fps: rate)
                XCTAssertEqual(planned.audioSamples, planned.pictureFrames * step)
                XCTAssertGreaterThanOrEqual(planned.pictureFrames, frames)
                XCTAssertEqual(planned.audioSamples % 960, 0)
                for earlier in frames..<planned.pictureFrames { XCTAssertNotEqual((earlier * step) % 960, 0) }
            }
        }
        XCTAssertThrowsError(try IAMFMovie.plan(audioSamples: 0, pictureFrames: 1, fps: 30))
        XCTAssertThrowsError(try IAMFMovie.plan(audioSamples: 1, pictureFrames: Int.max, fps: 30))
        XCTAssertThrowsError(try IAMFMovie.plan(audioSamples: Int.max, pictureFrames: 1, fps: 30))
        XCTAssertThrowsError(try IAMFMovie.plan(audioSamples: 1, pictureFrames: 1, fps: 29))
    }

    func testV0AndV1IdentityEditsPaddedChunksAndExactInterleaving() throws {
        for wide in [false, true] {
            try folder { input, audio, output in
                let video = try picture(wide: wide), raw = try scene(), frames = try pictures()
                try video.write(to: input)
                try raw.write(to: audio)
                try IAMFMovie.write(picture: input, iamf: audio, to: output)
                let result = try Data(contentsOf: output)
                XCTAssertNil(result.range(of: Data("edts".utf8)))
                let scale = try payload("mvhd", in: result) + (wide ? 20 : 12)
                XCTAssertEqual(result[scale..<(scale + 4)], word(48_000))
                let tables = try payload("stts", in: result)
                XCTAssertEqual(result[tables..<(tables + 24)], words([0, 2, 1, 1600, 2, 1600]))
                let config = try payload("iacb", in: result)
                XCTAssertEqual(result[config..<(config + 100)], Data([1, 98]) + raw.prefix(98))
                let bytes = try payload("mdat", in: result)
                XCTAssertLessThan(try payload("moov", in: result), bytes)
                var expected = Data()
                // Video DTS 0, 1600, 3200. Audio DTS 0, 960, 1920, 2880, 3840.
                for i in 0..<5 {
                    if i.isMultiple(of: 2) { expected += frames[i / 2] }
                    let offset = 98 + unit * i
                    expected += raw[offset..<(offset + unit)]
                }
                XCTAssertEqual(result[bytes...], expected)
                XCTAssertEqual(try Data(contentsOf: input), video)
                XCTAssertEqual(try Data(contentsOf: audio), raw)
                XCTAssertThrowsError(try IAMFMovie.write(picture: input, iamf: audio, to: output))
                XCTAssertEqual(try Data(contentsOf: output), result)
            }
        }
    }

    func testRejectsEditsOffsetsTimingAndDamagedNALs() throws {
        try folder { input, audio, output in
            try scene().write(to: audio)
            let original = try picture(wide: false)
            let changes = [
                ("elst", 8, 59), ("elst", 12, 1), ("elst", 16, 32768), ("elst", 4, 2),
                ("stco", 8, 0), ("stco", 12, 1), ("stsc", 12, 4), ("stsz", 12, 2),
                ("stts", 20, 1601), ("mdhd", 12, 44100), ("mdat", 2, 999), ("avcC", 0, 0),
                ("url ", 0, 0), ("cslg", 4, 1), ("cslg", 20, 4799)
            ]
            for (tag, delta, value) in changes {
                var changed = original
                let offset = try payload(tag, in: changed) + delta
                changed.replaceSubrange(offset..<(offset + 4), with: word(value))
                try changed.write(to: input)
                XCTAssertThrowsError(try IAMFMovie.write(picture: input, iamf: audio, to: output), tag)
                XCTAssertFalse(fm.fileExists(atPath: output.path))
            }
            var invalid = try picture(wide: true)
            let off = try payload("co64", in: invalid) + 8
            invalid.replaceSubrange(off..<(off + 8), with: Data(repeating: 255, count: 8))
            try invalid.write(to: input)
            XCTAssertThrowsError(try IAMFMovie.write(picture: input, iamf: audio, to: output))
            XCTAssertFalse(fm.fileExists(atPath: output.path))
        }
    }

    func testRejectsDamagedOrMisalignedAudioAndCleansUpPartialOutput() throws {
        try folder { input, audio, output in
            try picture(wide: false).write(to: input)
            let original = try scene()
            for index in [6, 24, 44, 98, 98 + 4 * unit, original.count - 2883] {
                var changed = original
                changed[index] ^= 2
                try changed.write(to: audio)
                XCTAssertThrowsError(try IAMFMovie.write(picture: input, iamf: audio, to: output))
                XCTAssertFalse(fm.fileExists(atPath: output.path))
            }
            for count in [1, unit, original.count - 85] {
                try original.dropLast(count).write(to: audio)
                XCTAssertThrowsError(try IAMFMovie.write(picture: input, iamf: audio, to: output))
                XCTAssertFalse(fm.fileExists(atPath: output.path))
            }
        }
    }
}
