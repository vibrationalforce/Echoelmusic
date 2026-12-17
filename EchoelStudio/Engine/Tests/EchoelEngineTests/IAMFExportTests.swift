import EchoelCore
import EchoelDSP
import Foundation
import XCTest
@testable import EchoelEngine

final class IAMFExportTests: XCTestCase {
    private struct Frame {
        let channel: Int
        let trimEnd: Int
        let trimStart: Int
        let payload: [UInt8]
    }

    private func frames(_ data: Data) throws -> [Frame] {
        let bytes = Array(data)
        var index = 0
        func leb() throws -> Int {
            var value = 0
            for shift in stride(from: 0, through: 28, by: 7) {
                guard index < bytes.count else { throw CocoaError(.fileReadCorruptFile) }
                let byte = bytes[index]
                index += 1
                value |= Int(byte & 127) << shift
                if byte < 128 { return value }
            }
            throw CocoaError(.fileReadCorruptFile)
        }
        var result: [Frame] = []
        while index < bytes.count {
            let head = Int(bytes[index])
            index += 1
            let size = try leb()
            let end = index + size
            guard end <= bytes.count else { throw CocoaError(.fileReadCorruptFile) }
            let type = head >> 3
            if (6...9).contains(type) {
                let trimming = head & 2 != 0
                let last = trimming ? try leb() : 0
                let first = trimming ? try leb() : 0
                result.append(Frame(channel: type - 6, trimEnd: last, trimStart: first, payload: Array(bytes[index..<end])))
            }
            index = end
        }
        return result
    }

    private func fixture(_ count: Int, directory: URL) throws -> (ADMExport.Plan, [URL]) {
        let media = MediaFile(name: "Signal", path: "Media/signal.wav", frameCount: count, sampleRate: 48_000)
        var track = Track(name: "Left", kind: .audio, regions: [AudioRegion(media: media.id, start: 0, length: count)])
        track.mixer.pan = -1
        let project = Project(tempo: 120, tracks: [track], media: [media])
        let sample = try XCTUnwrap(SampleBuffer(samples: (0..<count).map { 0.25 * cosf(Float($0) * 0.04) }, sampleRate: 48_000))
        let samples = [media.id: sample]
        let plan = try XCTUnwrap(ADMExport.plan(for: project, samples: samples))
        let stem = directory.appendingPathComponent("stem.f32")
        try ADMExport.renderPart(try XCTUnwrap(plan.parts.first), of: plan, frameCount: count, sampleRate: 48_000, samples: samples, to: stem)
        return (plan, [stem])
    }

    func testFieldMeterGetsOnlyRealSamplesAndDoesNotChangeTheScene() throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let (plan, stems) = try fixture(1937, directory: work)
        let raw = work.appendingPathComponent("audio.iamf")
        let movie = work.appendingPathComponent("metered.iamf")
        var blocks: [Int] = []
        var audible = false
        _ = try IAMFExport.assemble(plan, title: "Test", partFiles: stems, frameCount: 1937, to: raw)
        _ = try IAMFExport.assemble(plan, title: "Test", partFiles: stems, frameCount: 1937, to: movie) { l, r in
            XCTAssertEqual(l.count, r.count)
            XCTAssertTrue(l.allSatisfy { $0.isFinite } && r.allSatisfy { $0.isFinite })
            if l.contains(where: { $0 != 0 }) { audible = true }
            blocks.append(l.count)
        }
        XCTAssertEqual(blocks, [960, 960, 17])
        XCTAssertTrue(audible)
        XCTAssertEqual(try Data(contentsOf: raw), try Data(contentsOf: movie))
    }

    func testTailTrimsEveryACNStreamAndKeepsTheSilentLastStream() throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        for length in [1, 959, 960, 961, 1937] {
            let (plan, stems) = try fixture(length, directory: work)
            let file = work.appendingPathComponent("scene-\(length).iamf")
            XCTAssertEqual(try IAMFExport.assemble(plan, title: "Left 🎛", partFiles: stems, frameCount: length, to: file), 1)
            let first = try Data(contentsOf: file)
            let packets = try frames(first)
            XCTAssertEqual(packets.count, ((length + 959) / 960) * 4)
            for channel in 0..<4 {
                let stream = packets.filter { $0.channel == channel }
                XCTAssertEqual(stream.reduce(0) { $0 + $1.payload.count / 3 - $1.trimStart - $1.trimEnd }, length)
                XCTAssertEqual(stream.last?.trimEnd, (960 - length % 960) % 960)
                XCTAssertTrue(stream.allSatisfy { $0.payload.count == 2880 && $0.trimStart == 0 })
                XCTAssertTrue(stream.dropLast().allSatisfy { $0.trimEnd == 0 })
                if channel >= 2 { XCTAssertTrue(stream.allSatisfy { $0.payload.allSatisfy { $0 == 0 } }) }
            }
            // "Correct length" also requires the audible tail of W to be present before the padding.
            let stem = try Data(contentsOf: XCTUnwrap(stems.first))
            let expectedW: [UInt8] = stem.withUnsafeBytes { raw in
                (0..<length).flatMap { i -> [UInt8] in
                    let l = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 8 * i, as: UInt32.self)))
                    let r = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 8 * i + 4, as: UInt32.self)))
                    let code = WAVFile.integer((l + r) * Float(0.5.squareRoot()), bits: 24)
                    return (0..<3).map { UInt8(truncatingIfNeeded: code >> (8 * $0)) }
                }
            }
            let decodedW = packets.filter { $0.channel == 0 }.flatMap { $0.payload.dropLast(3 * $0.trimEnd) }
            XCTAssertEqual(decodedW, expectedW)
            let second = work.appendingPathComponent("repeat-\(length).iamf")
            try IAMFExport.assemble(plan, title: "Left 🎛", partFiles: stems, frameCount: length, to: second)
            XCTAssertEqual(try Data(contentsOf: second), first)
        }
    }

    func testStereoBedUsesTheFrontPairAndOneCommonHeadroomGain() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let (original, files) = try fixture(2, directory: work)
        var song = original.song
        song.tracks[0].output = 2
        let media = try XCTUnwrap(song.media.first)
        let sample = try XCTUnwrap(SampleBuffer(samples: [0.25, 0.25], sampleRate: 48_000))
        let plan = try XCTUnwrap(ADMExport.plan(for: song, samples: [media.id: sample]))
        XCTAssertEqual(plan.parts.first?.role, .bed)
        let field: [Float] = [2, 0, 0, 2]
        let bytes = field.flatMap { value in
            (0..<4).map { UInt8(truncatingIfNeeded: value.bitPattern >> ($0 * 8)) }
        }
        try Data(bytes).write(to: try XCTUnwrap(files.first))
        let url = work.appendingPathComponent("bed.iamf")
        let gain = try IAMFExport.assemble(plan, title: "Stereo bed", partFiles: files, frameCount: 2, to: url)
        XCTAssertEqual(gain, 0.5)
        let audio = try frames(Data(contentsOf: url))
        func sampleCode(_ channel: Int, _ index: Int) throws -> Int {
            let bytes = try XCTUnwrap(audio.first { $0.channel == channel }).payload
            let offset = index * 3
            let unsigned = Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2]) << 16
            return (unsigned ^ 0x800000) - 0x800000
        }
        for i in 0..<2 {
            XCTAssertEqual(try sampleCode(0, i), 8_388_607)
            XCTAssertEqual(try sampleCode(1, i), i == 0 ? 4_194_304 : -4_194_304, accuracy: 1)
            XCTAssertEqual(try sampleCode(2, i), 0)
            XCTAssertEqual(try sampleCode(3, i), Int((8_388_607 * cos(Double.pi / 6)).rounded()), accuracy: 1)
        }
    }

    private func directionPackets(rotation: FirstOrderRotation = .identity, _ edit: (inout Project, TrackID) throws -> Void) throws -> [Frame] {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let count = 2_100
        let (source, stems) = try fixture(count, directory: work)
        var song = source.song
        let id = song.tracks[0].id
        try edit(&song, id)
        let media = try XCTUnwrap(song.media.first)
        let sample = try XCTUnwrap(SampleBuffer(samples: [0.25], sampleRate: 48_000))
        let plan = try XCTUnwrap(ADMExport.plan(for: song, samples: [media.id: sample]))
        let littleEndian = [UInt32](repeating: Float(0.25).bitPattern.littleEndian, count: 2 * count)
        try littleEndian.withUnsafeBytes { try Data($0).write(to: stems[0]) }
        let file = work.appendingPathComponent("Object.iamf")
        try IAMFExport.assemble(plan, title: "Object", partFiles: stems, frameCount: count, rotation: rotation, to: file)
        return try frames(Data(contentsOf: file))
    }

    private func assertDirection(_ axes: [Double], at frame: Int, in packets: [Frame],
                                 file: StaticString = #filePath, line: UInt = #line) throws {
        func code(_ channel: Int) throws -> Double {
            let packet = try XCTUnwrap(packets.filter { $0.channel == channel }.dropFirst(frame / 960).first)
            let start = (frame % 960) * 3
            let value = Int(packet.payload[start]) | Int(packet.payload[start + 1]) << 8 | Int(packet.payload[start + 2]) << 16
            return Double((value ^ 0x800000) - 0x800000)
        }
        let w = try code(0)
        XCTAssertEqual(w, 2_965_821, accuracy: 1, file: file, line: line)
        for (axis, gain) in axes.enumerated() {
            XCTAssertEqual(try code(axis + 1), w * gain, accuracy: 1, file: file, line: line)
        }
    }

    func testAuthoredDirectionsAndRadiusSurviveAcrossIAMFPacketBoundaries() throws {
        let packets = try directionPackets { song, track in
            let high = SpatialPosition(azimuth: 0, elevation: 90, distance: 0.5)
            let back = SpatialPosition(azimuth: 180, elevation: 0, distance: 1)
            let centre = SpatialPosition(azimuth: 90, elevation: 0, distance: 0)
            try Command.setSpatialPosition(track: track, position: high).apply(to: &song)
            for (tick, position) in [(Tick(40), back), (Tick(80), centre)] {
                for command in song.spatialCommands(track: track, position: position, at: tick) {
                    try command.apply(to: &song)
                }
            }
        }
        try assertDirection([0, 0.5, 0], at: 0, in: packets)
        try assertDirection([0, 0, -1], at: 1_000, in: packets)
        try assertDirection([0, 0, 0], at: 2_000, in: packets)
    }

    func testRecordedMotionOnLegacyPanPreservesTheNeutralGap() throws {
        let packets = try directionPackets { song, track in
            song.tracks[0].mixer.pan = 0
            let route = ModulationRoute(source: .motionTiltX, target: .pan(track), depth: 1, polarity: .bipolar)
            try Command.setModRoute(route).apply(to: &song)
            let take = BodyTake(source: .motionTiltX, enabled: true, runs: [
                .init(points: [.init(tick: 0, value: 0), .init(tick: 20, value: 0)]),
                .init(points: [.init(tick: 60, value: 1), .init(tick: 80, value: 1)])
            ])
            try Command.setBodyTake(take).apply(to: &song)
        }
        try assertDirection([1, 0, 0], at: 250, in: packets)
        try assertDirection([0, 0, 1], at: 1_000, in: packets)
        try assertDirection([-1, 0, 0], at: 1_750, in: packets)
    }

    func testWholeFieldRollThenPitchThenYawPreservesTheOmnidirectionalChannel() throws {
        // Start left. Roll lifts it overhead, pitch turns it to the back, yaw sends it right.
        let turn = FirstOrderRotation(yawDegrees: 90, pitchDegrees: 90, rollDegrees: 90)
        let packets = try directionPackets(rotation: turn) { song, track in
            try Command.setSpatialPosition(track: track, position: .init(azimuth: 90, elevation: 0, distance: 0.75)).apply(to: &song)
        }
        for frame in [0, 959, 960, 2_099] {
            try assertDirection([-0.75, 0, 0], at: frame, in: packets)
        }
    }

    func testMixedBedAndObjectAreRotatedBeforeTheirCommonPeakGain() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let (original, stems) = try fixture(1, directory: work)
        var song = original.song
        song.tracks[0].mixer.pan = 0
        var bed = Track(name: "Bed", kind: .audio, regions: song.tracks[0].regions)
        bed.output = 2
        song.tracks.append(bed)
        let media = try XCTUnwrap(song.media.first)
        let sample = try XCTUnwrap(SampleBuffer(samples: [0.5], sampleRate: 48_000))
        let plan = try XCTUnwrap(ADMExport.plan(for: song, samples: [media.id: sample]))
        let files = [try XCTUnwrap(stems.first), work.appendingPathComponent("bed.f32")]
        for (part, file) in zip(plan.parts, files) {
            let channels: [Float] = part.role == .bed ? [0.9, -0.9] : [0.9 / sqrtf(2), 0.9 / sqrtf(2)]
            try channels.map { $0.bitPattern.littleEndian }.withUnsafeBytes { try Data($0).write(to: file) }
        }
        let identityFile = work.appendingPathComponent("identity.iamf")
        XCTAssertEqual(try IAMFExport.assemble(plan, title: "Mix", partFiles: files, frameCount: 1, to: identityFile), 1)
        let file = work.appendingPathComponent("rotated.iamf")
        let turn = FirstOrderRotation(yawDegrees: 45, pitchDegrees: 0, rollDegrees: 0)
        let gain = try IAMFExport.assemble(plan, title: "Mix", partFiles: files, frameCount: 1, rotation: turn, to: file)
        XCTAssertEqual(gain, 1 / (0.9 * sqrtf(2)), accuracy: 1e-6)
        let packets = try frames(Data(contentsOf: file))
        let expected = [1 / sqrt(2.0), 1, 0, 0] // W, Y, Z, X after peak scaling.
        for (axis, level) in expected.enumerated() {
            let data = try XCTUnwrap(packets.first { $0.channel == axis }).payload
            let word = Int(data[0]) | Int(data[1]) << 8 | Int(data[2]) << 16
            XCTAssertEqual(Double((word ^ 0x800000) - 0x800000), level * 8_388_607, accuracy: 2)
        }
    }

    func testIncompleteStemLeavesNoDeliverableAndExistingDeliverySurvives() throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let (plan, stems) = try fixture(961, directory: work)
        let url = work.appendingPathComponent("immutable.iamf")
        let original = Data([12, 34, 56])
        try original.write(to: url)
        XCTAssertThrowsError(try IAMFExport.assemble(plan, title: "", partFiles: stems, frameCount: 961, to: url))
        XCTAssertEqual(try Data(contentsOf: url), original)
        let partial = work.appendingPathComponent("incomplete.iamf")
        try Data([0]).write(to: try XCTUnwrap(stems.first))
        XCTAssertThrowsError(try IAMFExport.assemble(plan, title: "", partFiles: stems, frameCount: 961, to: partial))
        XCTAssertFalse(fm.fileExists(atPath: partial.path))
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: work.path)), ["stem.f32", "immutable.iamf"])
    }
}
