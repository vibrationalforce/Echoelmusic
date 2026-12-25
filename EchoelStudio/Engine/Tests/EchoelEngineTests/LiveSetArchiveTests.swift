import Foundation
import XCTest
@testable import EchoelEngine
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Read the published files as an independent consumer. All input is synthetic and
/// every test owns a new directory, including the deliberate write-failure case.
final class LiveSetArchiveTests: XCTestCase {
    private typealias Archive = LiveSetArchive
    private typealias Layout = Archive.Layout

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    private func write(_ samples: [Float], to archive: Archive) throws {
        try samples.withUnsafeBufferPointer { try archive.write($0) }
    }

    private func read<T: Decodable>(_ type: T.Type, _ folder: URL, _ name: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: folder.appendingPathComponent(name)))
    }

    private func exists(_ folder: URL, _ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    /// The fact and data sizes are unaligned. Read bytes rather than casting the address.
    private func wave(_ file: URL, channels: Int, rate: Int, frames: Int) throws -> [Float] {
        let data = try Data(contentsOf: file)
        let bytes = frames * channels * 4
        guard data.count == 58 + bytes else {
            XCTFail("Unexpected file length \(data.count) for \(file.lastPathComponent)")
            return []
        }
        func tag(_ offset: Int) -> String {
            String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
        }
        func word(_ offset: Int) -> Int { Int(data[offset]) | (Int(data[offset + 1]) << 8) }
        func dword(_ offset: Int) -> Int { word(offset) | (word(offset + 2) << 16) }
        XCTAssertEqual(tag(0), "RIFF")
        XCTAssertEqual(dword(4), data.count - 8)
        XCTAssertEqual(tag(8), "WAVE")
        XCTAssertEqual(tag(12), "fmt ")
        XCTAssertEqual(dword(16), 18)
        XCTAssertEqual(word(20), 3)
        XCTAssertEqual(word(22), channels)
        XCTAssertEqual(dword(24), rate)
        XCTAssertEqual(dword(28), rate * channels * 4)
        XCTAssertEqual(word(32), channels * 4)
        XCTAssertEqual(word(34), 32)
        XCTAssertEqual(word(36), 0)
        XCTAssertEqual(tag(38), "fact")
        XCTAssertEqual(dword(42), 4)
        XCTAssertEqual(dword(46), frames)
        XCTAssertEqual(tag(50), "data")
        XCTAssertEqual(dword(54), bytes)
        return stride(from: 58, to: data.count, by: 4).map { Float(bitPattern: UInt32(dword($0))) }
    }

    func testReorderedPairsKeepEveryFrameAcrossStagingAndTwoFileBoundaries() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 11_025, inputs: [15, 16, 5, 6], stereo: true, partSeconds: 1)
            let archive = try Archive(folder: folder, layout: layout)
            XCTAssertEqual(try read(Layout.self, folder, "layout.json"), layout)
            let frames = 2 * layout.partFrames + 23
            var source = [Float]()
            for i in 0..<frames {
                let x = Float(i + 1) / 16_384
                source.append(contentsOf: [x, -x, x + 2, x - 2])
            }
            try write(Array(source.prefix(12)), to: archive)
            try write(Array(source.dropFirst(12)), to: archive)
            XCTAssertEqual(archive.partCount, 2)
            XCTAssertEqual(archive.sealedFrames, 22_050)
            XCTAssertFalse(exists(folder, "end.json"))
            try archive.finish(reason: "route lost")
            let end = try read(Archive.End.self, folder, "end.json")
            XCTAssertEqual(end.frames, Int64(frames))
            XCTAssertEqual(end.parts, 3)
            XCTAssertEqual(end.reason, "route lost")
            let names = ["In-15-16.wav", "In-5-6.wav"]
            for index in 0..<3 {
                let dir = folder.appendingPathComponent("Part-00000\(index + 1)")
                let part = try read(Archive.Part.self, dir, "part.json")
                let start = layout.partFrames * index
                let length = min(frames - start, layout.partFrames)
                XCTAssertEqual(part.startFrame, Int64(start))
                XCTAssertEqual(part.frames, length)
                XCTAssertEqual(part.files, names)
                for (pair, name) in names.enumerated() {
                    let samples = try wave(dir.appendingPathComponent(name), channels: 2, rate: layout.rate, frames: length)
                    guard samples.count == 2 * length else { return }
                    for j in samples.indices {
                        let k = 4 * (start + j / 2) + pair * 2 + j % 2
                        if samples[j].bitPattern != source[k].bitPattern {
                            XCTFail("Sample mismatch in \(name) at source offset \(k)")
                            return
                        }
                    }
                }
            }
        }
    }

    func testThirtyTwoIndependentMonoInputsAndActualDiskRate() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 48_000, inputs: Array(33...64), stereo: false)
            XCTAssertEqual(layout.bytesPerSecond * 3_600, 22_118_400_000)
            let archive = try Archive(folder: folder, layout: layout)
            let first = (0..<32).map { Float($0) / 32 }
            try write(first + Array(first.reversed()), to: archive)
            try archive.finish(reason: "stop")
            let dir = folder.appendingPathComponent("Part-000001")
            let part = try read(Archive.Part.self, dir, "part.json")
            XCTAssertEqual(part.files.count, 32)
            for i in first.indices {
                let url = dir.appendingPathComponent("In-\(i + 33).wav")
                let audio = try wave(url, channels: 1, rate: 48_000, frames: 2)
                XCTAssertEqual(audio, [first[i], first[31 - i]])
            }
        }
    }

    func testPassesSongLimitAndStopsExactlyOnBoundaryWithoutEmptyPart() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 8_000, inputs: [1], stereo: false)
            let archive = try Archive(folder: folder, layout: layout)
            let block = [Float](repeating: 0.125, count: 8_000 * 10)
            for _ in 0..<66 { try write(block, to: archive) }
            try archive.finish(reason: "stop")
            XCTAssertEqual(archive.sealedFrames, 5_280_000)
            XCTAssertEqual(archive.partCount, 11)
            XCTAssertFalse(exists(folder, "Part-000012"))
            XCTAssertFalse(exists(folder, "Writing-12.partial"))
            let dir = folder.appendingPathComponent("Part-000011")
            let part = try read(Archive.Part.self, dir, "part.json")
            XCTAssertEqual(part.startFrame, 4_800_000)
            XCTAssertEqual(part.frames, 480_000)
        }
    }

    func testMalformedLayoutAndIncompleteFrameNeverPublishAudio() throws {
        for inputs in [[], [0], [65], [2, 2], Array(1...33)] {
            XCTAssertThrowsError(try Layout(rate: 48_000, inputs: inputs, stereo: false))
        }
        XCTAssertThrowsError(try Layout(rate: 48_000, inputs: [1, 2, 3], stereo: true))
        for rate in [7_999, 192_001] {
            XCTAssertThrowsError(try Layout(rate: rate, inputs: [1], stereo: false))
        }
        for seconds in [0, 61] {
            XCTAssertThrowsError(try Layout(rate: 48_000, inputs: [1], stereo: false, partSeconds: seconds))
        }
        try withFolder { folder in
            let layout = try Layout(rate: 44_100, inputs: [1, 2], stereo: true)
            let archive = try Archive(folder: folder, layout: layout)
            XCTAssertThrowsError(try write([0], to: archive)) {
                XCTAssertEqual($0 as? Archive.Failure, .invalidBlock)
            }
            try write([], to: archive)
            try archive.finish(reason: "cancelled")
            XCTAssertEqual(archive.partCount, 0)
            XCTAssertFalse(exists(folder, "Writing-1.partial"))
            XCTAssertThrowsError(try archive.finish(reason: "retry"))
            XCTAssertThrowsError(try write([0, 0], to: archive))
            XCTAssertEqual(try read(Archive.End.self, folder, "end.json").reason, "cancelled")
        }
    }

    func testAbandonedPartDoesNotInvalidatePublishedFilesOrMasqueradeAsComplete() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 8_000, inputs: [7], stereo: false, partSeconds: 1)
            do {
                let archive = try Archive(folder: folder, layout: layout)
                try write([Float](repeating: -0.5, count: 8_001), to: archive)
            }
            XCTAssertTrue(exists(folder, "Writing-2.partial"))
            XCTAssertFalse(exists(folder, "Part-000002"))
            XCTAssertFalse(exists(folder, "end.json"))
            XCTAssertThrowsError(try Archive(folder: folder, layout: layout))
            let first = folder.appendingPathComponent("Part-000001/In-7.wav")
            let audio = try wave(first, channels: 1, rate: 8_000, frames: 8_000)
            XCTAssertEqual(audio.count, 8_000)
            XCTAssertTrue(audio.allSatisfy { $0 == -0.5 })
        }
    }

    func testDamagedLastPairStaysPartialAndPreviousPartRemainsIntact() throws {
        for missing in [false, true] {
            try withFolder { folder in
                let layout = try Layout(rate: 8_000, inputs: [3, 4, 9, 10], stereo: true, partSeconds: 1)
                let archive = try Archive(folder: folder, layout: layout)
                try write([Float](repeating: 0.125, count: 8_004 * 4), to: archive)
                let prior = folder.appendingPathComponent("Part-000001/In-9-10.wav")
                let original = try Data(contentsOf: prior)
                let partial = folder.appendingPathComponent("Writing-2.partial/In-9-10.wav")
                if missing {
                    try FileManager.default.removeItem(at: partial)
                } else {
                    let file = try FileHandle(forWritingTo: partial)
                    let length = try file.seekToEnd()
                    try file.truncate(atOffset: length - 1)
                    try file.close()
                }
                XCTAssertThrowsError(try archive.finish(reason: "Stopped"))
                XCTAssertEqual(archive.partCount, 1)
                XCTAssertEqual(archive.sealedFrames, 8_000)
                XCTAssertTrue(exists(folder, "Writing-2.partial/In-3-4.wav"))
                XCTAssertFalse(exists(folder, "Part-000002"))
                XCTAssertFalse(exists(folder, "end.json"))
                XCTAssertEqual(try Data(contentsOf: prior), original)
                XCTAssertThrowsError(try archive.finish(reason: "Retry"))
            }
        }
    }

    func testReplacedTrackAtAutomaticBoundaryIsNeverPublished() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 8_000, inputs: [3], stereo: false, partSeconds: 1)
            let archive = try Archive(folder: folder, layout: layout)
            try write([Float](repeating: 0.5, count: 7_999), to: archive)
            let track = folder.appendingPathComponent("Writing-1.partial/In-3.wav")
            let replacement = Data(repeating: 0, count: 58 + 8_000 * 4)
            try replacement.write(to: track, options: .atomic)
            XCTAssertThrowsError(try write([0], to: archive))
            XCTAssertEqual(archive.sealedFrames, 0)
            XCTAssertEqual(archive.partCount, 0)
            XCTAssertFalse(exists(folder, "Part-000001"))
            XCTAssertEqual(try? Data(contentsOf: track), replacement)
        }
    }

    func testMatchingHeaderAndLengthCannotPublishAnEarlierTakeInPlaceOfAnOpenTrack() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 8_000, inputs: [1, 2], stereo: true, partSeconds: 1)
            let archive = try Archive(folder: folder, layout: layout)
            try write(Array(repeating: 0.125, count: 16_000), to: archive)
            let prior = folder.appendingPathComponent("Part-000001/In-1-2.wav")
            let copy = try Data(contentsOf: prior)
            try write(Array(repeating: 0.75, count: 15_998), to: archive)
            let active = folder.appendingPathComponent("Writing-2.partial/In-1-2.wav")
            try copy.write(to: active, options: .atomic)
            XCTAssertThrowsError(try write([0.75, 0.75], to: archive))
            XCTAssertEqual(archive.sealedFrames, 8_000)
            XCTAssertEqual(archive.partCount, 1)
            XCTAssertFalse(exists(folder, "Part-000002"))
            XCTAssertEqual(try Data(contentsOf: prior), copy)
            XCTAssertEqual(try? Data(contentsOf: active), copy)
        }
    }

    func testClosedInspectionDetectsSwappedStereoPairsEvenWithIdenticalHeaders() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 48_000, inputs: [1, 2, 3, 4, 5, 6], stereo: true)
            let archive = try Archive(folder: folder, layout: layout)
            try write([0, 0, 0.25, 0.25, 0.5, 0.5], to: archive)
            try archive.finish(reason: "Stopped")
            let first = folder.appendingPathComponent("Part-000001/In-1-2.wav")
            let second = folder.appendingPathComponent("Part-000001/In-3-4.wav")
            let temp = folder.appendingPathComponent("swap.wav")
            func swapPairs() throws {
                try FileManager.default.moveItem(at: first, to: temp)
                try FileManager.default.moveItem(at: second, to: first)
                try FileManager.default.moveItem(at: temp, to: second)
            }
            try archive.verifyClosedFiles(expectedReason: "Stopped")
            try swapPairs()
            XCTAssertFalse(archive.receipt(capturedFrames: 1, stop: .user, expectedReason: "Stopped").verified)
            try swapPairs()
            try archive.verifyClosedFiles(expectedReason: "Stopped")
        }
    }

    func testPromotionCollisionCannotOverwriteEitherSealedOrUnrelatedFiles() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 8_000, inputs: [1], stereo: false, partSeconds: 1)
            let archive = try Archive(folder: folder, layout: layout)
            let block = [Float](repeating: 0.25, count: 8_000)
            try write(block, to: archive)
            let first = folder.appendingPathComponent("Part-000001/In-1.wav")
            let saved = try Data(contentsOf: first)
            let collision = folder.appendingPathComponent("Part-000002")
            let sentinel = Data("existing".utf8)
            try sentinel.write(to: collision)
            XCTAssertThrowsError(try write(block, to: archive))
            XCTAssertThrowsError(try write([0], to: archive)) {
                XCTAssertEqual($0 as? Archive.Failure, .closed)
            }
            XCTAssertThrowsError(try archive.finish(reason: "retry"))
            XCTAssertEqual(archive.sealedFrames, 8_000)
            XCTAssertEqual(archive.partCount, 1)
            XCTAssertEqual(try Data(contentsOf: first), saved)
            XCTAssertEqual(try Data(contentsOf: collision), sentinel)
            XCTAssertFalse(exists(folder, "end.json"))
        }
    }

    /// Synthetic counts exercise just the decision boundary. They do not simulate
    /// two hours on a USB device or substitute for the file checks below.
    func testReceiptRequiresVerifiedUserStopAndTwoHoursOfMatchingFrames() {
        let target: Int64 = 48_000 * 7_200
        func measurement(_ saved: Int64, captured: Int64? = nil, parts: Int = 120,
                         stop: Archive.Receipt.Stop = .user, verified: Bool = true) -> Archive.Receipt {
            Archive.Receipt(rate: 48_000, channels: 12, stereo: true, partFrames: 2_880_000,
                            parts: parts, captured: captured ?? saved, saved: saved, stop: stop, verified: verified)
        }
        XCTAssertFalse(measurement(target - 1).passed)
        XCTAssertTrue(measurement(target).passed)
        XCTAssertTrue(measurement(target).report.contains("02:00:00"))
        XCTAssertTrue(measurement(target + 1, parts: 121).passed)
        XCTAssertFalse(measurement(target, parts: 119).passed)
        XCTAssertFalse(measurement(target, captured: target + 1).passed)
        XCTAssertFalse(measurement(target, captured: target - 1).passed)
        XCTAssertFalse(measurement(target, verified: false).passed)
        for stop in [Archive.Receipt.Stop.interruption, .storage, .stalled, .inputFault, .unknown] {
            XCTAssertFalse(measurement(target, stop: stop).passed)
        }
    }

    func testTwoHourThresholdTracksInterfaceRateAndPartSize() throws {
        for rate in [44_100, 48_000, 88_200, 96_000, 192_000] {
            for length in [7, 60] {
                let layout = try Layout(rate: rate, inputs: [3, 4, 9, 10, 11, 12], stereo: true, partSeconds: length)
                let target = Int64(rate) * 7_200
                for delta: Int64 in [-1, 0, 1] {
                    let count = target + delta
                    let parts = Int((count + Int64(layout.partFrames) - 1) / Int64(layout.partFrames))
                    let check = Archive.Receipt(rate: rate, channels: layout.inputs.count, stereo: true,
                                                partFrames: layout.partFrames, parts: parts,
                                                captured: count, saved: count, stop: .user, verified: true)
                    XCTAssertEqual(check.passed, delta >= 0)
                    XCTAssertTrue(check.report.contains(delta < 0 ? "01:59:59" : "02:00:00"))
                }
            }
        }
    }

    func testReceiptChecksTheClosedArchiveAndSharesOnlyMeasurements() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 8_000, inputs: [7, 9], stereo: true, partSeconds: 1)
            let archive = try Archive(folder: folder, layout: layout)
            try write(Array(repeating: 0.125, count: 8_123 * 2), to: archive)
            let note = "Audio interrupted at private-device-name"
            func report() -> Archive.Receipt {
                archive.receipt(capturedFrames: 8_123, stop: .interruption, expectedReason: note)
            }
            XCTAssertFalse(report().verified)
            try archive.finish(reason: note)
            let snapshot = report()
            XCTAssertTrue(snapshot.verified)
            XCTAssertTrue(snapshot.framesMatch)
            XCTAssertFalse(snapshot.passed)
            XCTAssertTrue(snapshot.report.contains("8123 captured · 8123 saved"))
            XCTAssertTrue(snapshot.report.contains("2 parts · Interrupted"))
            XCTAssertTrue(snapshot.report.contains("00:00:01"))
            for token in [folder.lastPathComponent, folder.path, "private-device-name", "In-7-9.wav"] {
                XCTAssertFalse(snapshot.report.contains(token))
            }
            let file = folder.appendingPathComponent("Part-000002/In-7-9.wav")
            try FileManager.default.removeItem(at: file)
            XCTAssertFalse(report().verified)
            XCTAssertTrue(snapshot.verified)
        }
    }
}

extension LiveSetArchiveTests {
    func testMovedArchiveCannotContinueInAnotherFolderAtTheOldName() throws {
        try withFolder { folder in
            let manager = FileManager.default
            let moved = folder.appendingPathExtension("moved")
            defer { try? manager.removeItem(at: moved) }
            let layout = try Layout(rate: 8_000, inputs: [1], stereo: false, partSeconds: 1)
            let archive = try Archive(folder: folder, layout: layout)
            try write(Array(repeating: 0.25, count: 8_000), to: archive)
            try manager.moveItem(at: folder, to: moved)
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            XCTAssertThrowsError(try write([0.75], to: archive))
            XCTAssertThrowsError(try archive.finish(reason: "Stopped"))
            XCTAssertEqual(try manager.contentsOfDirectory(atPath: folder.path), [])
            XCTAssertEqual(archive.sealedFrames, 8_000)
            let wav = moved.appendingPathComponent("Part-000001/In-1.wav")
            XCTAssertEqual(try wave(wav, channels: 1, rate: 8_000, frames: 8_000), Array(repeating: 0.25, count: 8_000))
        }
    }

    func testRedirectedPartialKeepsItsWaveWithoutPublishingALink() throws {
        try withFolder { folder in
            let manager = FileManager.default
            let archive = try Archive(folder: folder, layout: Layout(rate: 48_000, inputs: [1], stereo: false))
            try write([0.125, -0.5], to: archive)
            let partial = folder.appendingPathComponent("Writing-1.partial")
            let moved = folder.appendingPathComponent("Saved.partial")
            try manager.moveItem(at: partial, to: moved)
            try manager.createSymbolicLink(at: partial, withDestinationURL: moved)
            XCTAssertThrowsError(try archive.finish(reason: "Stopped"))
            XCTAssertEqual(archive.sealedFrames, 0)
            XCTAssertFalse(exists(folder, "Part-000001"))
            XCTAssertFalse(exists(folder, "end.json"))
            XCTAssertFalse(exists(moved, "part.json"))
            XCTAssertEqual(try wave(moved.appendingPathComponent("In-1.wav"), channels: 1, rate: 48_000, frames: 2),
                           [0.125, -0.5])
        }
    }

    func testManifestCollisionsPreserveExistingBytesAndKeepPublishedCountsHonest() throws {
        for atEnd in [false, true] {
            try withFolder { folder in
                let archive = try Archive(folder: folder, layout: Layout(rate: 8_000, inputs: [3], stereo: false))
                try write([0.5], to: archive)
                let path = atEnd ? "end.json" : "Writing-1.partial/part.json"
                let target = folder.appendingPathComponent(path)
                let prior = Data("existing".utf8)
                try prior.write(to: target)
                XCTAssertThrowsError(try archive.finish(reason: "Stopped"))
                XCTAssertEqual(try Data(contentsOf: target), prior)
                XCTAssertEqual(archive.sealedFrames, atEnd ? 1 : 0)
                XCTAssertEqual(archive.partCount, atEnd ? 1 : 0)
                XCTAssertEqual(exists(folder, "end.json"), atEnd)
                let dir = atEnd ? "Part-000001" : "Writing-1.partial"
                for location in [folder, folder.appendingPathComponent(dir)] {
                    let entries = try FileManager.default.contentsOfDirectory(atPath: location.path)
                    XCTAssertFalse(entries.contains { $0.hasSuffix(".tmp") })
                }
                XCTAssertEqual(try wave(folder.appendingPathComponent(dir + "/In-3.wav"),
                                        channels: 1, rate: 8_000, frames: 1), [0.5])
            }
        }
    }

    func testMatchingEndAddedAfterFailedCloseCannotCertifyTheTake() throws {
        try withFolder { folder in
            let manager = FileManager.default
            let archive = try Archive(folder: folder, layout: Layout(rate: 8_000, inputs: [1], stereo: false))
            try write([0.5], to: archive)
            let end = folder.appendingPathComponent("end.json")
            try manager.createDirectory(at: end, withIntermediateDirectories: false)
            XCTAssertThrowsError(try archive.finish(reason: "Stopped"))
            XCTAssertEqual(archive.sealedFrames, 1)
            try manager.removeItem(at: end)
            try JSONEncoder().encode(Archive.End(frames: 1, parts: 1, reason: "Stopped")).write(to: end)
            XCTAssertFalse(archive.receipt(capturedFrames: 1, stop: .user, expectedReason: "Stopped").verified)
        }
    }

    func testMovedArchiveAtExactBoundaryRejectsFinishOrVerificationInReplacement() throws {
        for alreadyFinished in [false, true] {
            try withFolder { folder in
                let manager = FileManager.default
                let moved = folder.appendingPathExtension("moved")
                defer { try? manager.removeItem(at: moved) }
                let layout = try Layout(rate: 8_000, inputs: [1], stereo: false, partSeconds: 1)
                let archive = try Archive(folder: folder, layout: layout)
                try write(Array(repeating: 0.125, count: 8_000), to: archive)
                if alreadyFinished { try archive.finish(reason: "Stopped") }
                try manager.moveItem(at: folder, to: moved)
                try manager.createDirectory(at: folder, withIntermediateDirectories: false)
                // Even with all the original WAVs and manifests, this is a different folder.
                for name in try manager.contentsOfDirectory(atPath: moved.path) {
                    try manager.moveItem(at: moved.appendingPathComponent(name), to: folder.appendingPathComponent(name))
                }
                if !alreadyFinished {
                    XCTAssertThrowsError(try archive.finish(reason: "Stopped"))
                    XCTAssertFalse(exists(folder, "end.json"))
                }
                XCTAssertThrowsError(try archive.verifyClosedFiles(expectedReason: "Stopped"))
                XCTAssertEqual(archive.sealedFrames, 8_000)
            }
        }
    }
}

extension LiveSetArchiveTests {
    func testStopRejectsMissingEarlierPairButPreservesLastFramesForRecovery() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 8_000, inputs: [1, 2, 3, 4, 5, 6], stereo: true, partSeconds: 1)
            let archive = try Archive(folder: folder, layout: layout)
            try write(Array(repeating: 0.125, count: 8_000 * 6), to: archive)
            let original = folder.appendingPathComponent("Part-000001/In-3-4.wav")
            let moved = folder.appendingPathComponent("moved.wav")
            try FileManager.default.moveItem(at: original, to: moved)
            try write([0, 0, 0.25, -0.5, 0, 0], to: archive)
            XCTAssertThrowsError(try archive.finish(reason: "Stopped"))
            XCTAssertFalse(exists(folder, "end.json"))
            XCTAssertEqual(archive.sealedFrames, 8_001)
            XCTAssertEqual(archive.partCount, 2)
            let last = folder.appendingPathComponent("Part-000002/In-3-4.wav")
            XCTAssertEqual(try wave(last, channels: 2, rate: 8_000, frames: 1), [0.25, -0.5])
            XCTAssertEqual(try wave(moved, channels: 2, rate: 8_000, frames: 8_000).count, 16_000)
            try FileManager.default.moveItem(at: moved, to: original)
            XCTAssertThrowsError(try archive.finish(reason: "retry"))
            let check = archive.receipt(capturedFrames: 8_001, stop: .user, expectedReason: "Stopped")
            XCTAssertFalse(check.verified)
            XCTAssertFalse(check.passed)
            XCTAssertTrue(check.report.contains("8001 captured · 8001 written, unverified"))
            XCTAssertFalse(check.report.contains("Saved duration"))
            XCTAssertFalse(check.report.contains("moved.wav"))
        }
    }

    func testBoundaryStopRechecksLayoutAndEarlierOffsetsBeforeWritingEnd() throws {
        for replaceLayout in [false, true] {
            try withFolder { folder in
                let layout = try Layout(rate: 8_000, inputs: [1], stereo: false, partSeconds: 1)
                let archive = try Archive(folder: folder, layout: layout)
                try write(Array(repeating: 0.125, count: 16_000), to: archive)
                let file = folder.appendingPathComponent(replaceLayout ? "layout.json" : "Part-000001/part.json")
                let bytes: Data
                if replaceLayout {
                    bytes = try JSONEncoder().encode(Layout(rate: 8_000, inputs: [2], stereo: false, partSeconds: 1))
                } else {
                    bytes = try JSONEncoder().encode(Archive.Part(startFrame: 1, frames: 8_000, files: ["In-1.wav"]))
                }
                try bytes.write(to: file)
                XCTAssertThrowsError(try archive.finish(reason: "Interrupted"))
                XCTAssertFalse(exists(folder, "end.json"))
                XCTAssertEqual(try Data(contentsOf: file), bytes)
                XCTAssertEqual(archive.sealedFrames, 16_000)
                XCTAssertTrue(exists(folder, "Part-000002/In-1.wav"))
            }
        }
    }
}

extension LiveSetArchiveTests {
    func testHardwareCountCannotChangeBehindTheChannelPickerLimit() throws {
        let layout = try Layout(rate: 48_000, inputs: [3, 4, 9, 10, 11, 12], stereo: true)
        for inspected in [10, 12, 16, 63, 64, 65, 96, 128] {
            for active in [10, 12, 16, 63, 64, 65, 96, 128] {
                for hz in [nil, 44_100, 48_000] as [Double?] {
                    let allowed = active == inspected && active >= 12 && hz == 48_000
                    XCTAssertEqual(layout.matchesInspectedInput(sampleRate: hz, channelCount: active,
                                                                inspectedChannelCount: inspected), allowed)
                }
            }
        }
        let last = try Layout(rate: 48_000, inputs: [63, 64], stereo: true)
        XCTAssertTrue(last.matchesInspectedInput(sampleRate: 48_000, channelCount: 96, inspectedChannelCount: 96))
        XCTAssertFalse(last.matchesInspectedInput(sampleRate: 48_000, channelCount: 63, inspectedChannelCount: 63))
    }

    func testCheckedUSBFormatMustStillMatchWhenArmingTheTap() throws {
        let layout = try Layout(rate: 48_000, inputs: [3, 4, 9, 10, 11, 12], stereo: true)
        XCTAssertTrue(layout.matchesCheckedInput(sampleRate: 48_000, channelCount: 12, checkedChannels: 12))
        XCTAssertFalse(layout.matchesCheckedInput(sampleRate: 44_100, channelCount: 12, checkedChannels: 12))
        XCTAssertFalse(layout.matchesCheckedInput(sampleRate: nil, channelCount: 12, checkedChannels: 12))
        XCTAssertFalse(layout.matchesCheckedInput(sampleRate: 48_000, channelCount: 16, checkedChannels: 12))
        XCTAssertFalse(layout.matchesCheckedInput(sampleRate: 48_000, channelCount: 10, checkedChannels: 10))
        XCTAssertTrue(layout.matchesCheckedInput(sampleRate: 48_000, channelCount: 96, checkedChannels: 64))
    }

    func testPartialResizedBetweenWritesCannotHideLostAudioOrAdvanceOtherPairs() throws {
        for grow in [false, true] {
            try withFolder { folder in
                let layout = try Layout(rate: 48_000, inputs: [3, 4, 9, 10, 11, 12], stereo: true, partSeconds: 1)
                let archive = try Archive(folder: folder, layout: layout)
                try write(Array(repeating: 0.125, count: (layout.partFrames + 512) * 6), to: archive)
                let previous = folder.appendingPathComponent("Part-000001/In-11-12.wav")
                let saved = try Data(contentsOf: previous)
                let first = folder.appendingPathComponent("Writing-2.partial/In-3-4.wav")
                let original = try Data(contentsOf: first)
                let last = folder.appendingPathComponent("Writing-2.partial/In-11-12.wav")
                let other = try FileHandle(forWritingTo: last)
                let end = try other.seekToEnd()
                try other.truncate(atOffset: grow ? end + 1 : end - 8)
                try other.close()
                let resized = try Data(contentsOf: last)

                XCTAssertThrowsError(try write(Array(repeating: 0.5, count: 256 * 6), to: archive)) {
                    XCTAssertEqual($0 as? Archive.Failure, .invalidBlock)
                }
                XCTAssertThrowsError(try archive.finish(reason: "Stopped"))
                XCTAssertEqual(archive.partCount, 1)
                XCTAssertEqual(archive.sealedFrames, 48_000)
                XCTAssertEqual(try Data(contentsOf: previous), saved)
                XCTAssertEqual(try Data(contentsOf: first), original)
                XCTAssertEqual(try Data(contentsOf: last), resized)
                XCTAssertFalse(exists(folder, "Part-000002"))
                XCTAssertFalse(exists(folder, "end.json"))
            }
        }
    }

    func testEqualLengthExternalEditBeforeNextWriteOrSealPreservesOtherPairs() throws {
        for resume in [true, false] {
            for refill in [true, false] {
                try withFolder { folder in
                    let layout = try Layout(rate: 48_000, inputs: [3, 4, 9, 10, 11, 12], stereo: true)
                    let archive = try Archive(folder: folder, layout: layout)
                    try write(Array(repeating: 0.125, count: 512 * 6), to: archive)
                    let first = folder.appendingPathComponent("Writing-1.partial/In-3-4.wav")
                    let last = folder.appendingPathComponent("Writing-1.partial/In-11-12.wav")
                    let before = try Data(contentsOf: first)
                    let source = try Data(contentsOf: last)
                    let other = try FileHandle(forWritingTo: last)
                    let end = try other.seekToEnd()
                    if refill {
                        try other.truncate(atOffset: end - 1024)
                        try other.truncate(atOffset: end)
                    } else {
                        try other.seek(toOffset: 100)
                        try other.write(contentsOf: Data(repeating: 0x7f, count: 32))
                    }
                    try other.close()
                    // Use a distinct timestamp even on coarse file systems.
                    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1234567890)],
                                                          ofItemAtPath: last.path)
                    let changed = try Data(contentsOf: last)
                    XCTAssertEqual(changed.count, source.count)
                    XCTAssertNotEqual(changed, source)
                    if resume {
                        XCTAssertThrowsError(try write(Array(repeating: 0.25, count: 256 * 6), to: archive)) {
                            XCTAssertEqual($0 as? Archive.Failure, .invalidBlock)
                        }
                    }
                    XCTAssertThrowsError(try archive.finish(reason: "Stopped"))
                    XCTAssertEqual(try Data(contentsOf: first), before)
                    XCTAssertEqual(try Data(contentsOf: last), changed)
                    XCTAssertEqual(archive.partCount, 0)
                    XCTAssertFalse(exists(folder, "end.json"))
                }
            }
        }
    }

    // Preserve nanoseconds. A Foundation Date round-trip can change mtime and
    // exercise the unconditional rejection path instead of the PCM comparison.
    private func restoreModificationTime(_ url: URL, changingByteAt offset: UInt64? = nil) throws {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        var old = stat()
        guard fstat(file.fileDescriptor, &old) == 0 else { throw Archive.Failure.invalidBlock }
        if let offset {
            try file.seek(toOffset: offset)
            let byte = try XCTUnwrap(try file.read(upToCount: 1)?.first)
            try file.seek(toOffset: offset)
            try file.write(contentsOf: Data([byte ^ 1]))
        }
        #if canImport(Darwin)
        let times = [old.st_atimespec, old.st_mtimespec]
        #else
        let times = [old.st_atim, old.st_mtim]
        #endif
        // Even when no samples change, explicitly setting the access time
        // updates the status timestamp on filesystems with this distinction.
        let stamps = [timespec(tv_sec: times[0].tv_sec - 60, tv_nsec: 0), times[1]]
        guard futimens(file.fileDescriptor, stamps) == 0 else { throw Archive.Failure.invalidBlock }
        var updated = stat()
        guard fstat(file.fileDescriptor, &updated) == 0 else { throw Archive.Failure.invalidBlock }
        XCTAssertEqual(old.st_size, updated.st_size)
        #if canImport(Darwin)
        let modified = updated.st_mtimespec, before = old.st_ctimespec, after = updated.st_ctimespec
        #else
        let modified = updated.st_mtim, before = old.st_ctim, after = updated.st_ctim
        #endif
        XCTAssertEqual(modified.tv_sec, times[1].tv_sec)
        XCTAssertEqual(modified.tv_nsec, times[1].tv_nsec)
        try XCTSkipIf(before.tv_sec == after.tv_sec && before.tv_nsec == after.tv_nsec,
                      "File system did not expose a distinct status timestamp")
    }

    func testStatusOnlyChangeOnOpenTrackPreservesCursorAndHashAcrossAppendAndSeal() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 48_000, inputs: [3, 4], stereo: true)
            let archive = try Archive(folder: folder, layout: layout)
            var source = (0..<(8_193 * 2)).map { Float($0 % 23) / 32 }
            try write(source, to: archive)
            let open = folder.appendingPathComponent("Writing-1.partial/In-3-4.wav")
            try restoreModificationTime(open)
            try write([0.75, -0.5], to: archive)
            source += [0.75, -0.5]
            try restoreModificationTime(open)
            try archive.finish(reason: "Stopped")
            let closed = folder.appendingPathComponent("Part-000001/In-3-4.wav")
            XCTAssertEqual(try wave(closed, channels: 2, rate: layout.rate, frames: 8_194), source)
            try archive.verifyClosedFiles(expectedReason: "Stopped")
        }
    }

    func testRestoredModificationTimeCannotHideOpenHeaderOrPayloadEdits() throws {
        for offset in [0, 58, 58 + 65_536] as [UInt64] {
            try withFolder { folder in
                let layout = try Layout(rate: 48_000, inputs: [3, 4, 9, 10], stereo: true)
                let archive = try Archive(folder: folder, layout: layout)
                try write(Array(repeating: 0.125, count: 8_193 * 4), to: archive)
                let first = folder.appendingPathComponent("Writing-1.partial/In-3-4.wav")
                let last = folder.appendingPathComponent("Writing-1.partial/In-9-10.wav")
                let before = try Data(contentsOf: first)
                try restoreModificationTime(last, changingByteAt: offset)
                let edited = try Data(contentsOf: last)
                XCTAssertThrowsError(try write([0, 0, 0, 0], to: archive)) {
                    XCTAssertEqual($0 as? Archive.Failure, .invalidBlock)
                }
                XCTAssertEqual(try Data(contentsOf: first), before)
                XCTAssertEqual(try Data(contentsOf: last), edited)
                XCTAssertFalse(exists(folder, "end.json"))
                XCTAssertEqual(archive.partCount, 0)
            }
        }
    }

    // Keep every byte and the same underlying file. Only the time of this
    // external metadata change varies across the three recording phases.
    private func changeTrackTimeOnly(_ url: URL) throws -> Data {
        func infoAtPath() throws -> stat {
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            var info = stat()
            guard fstat(input.fileDescriptor, &info) == 0 else { throw Archive.Failure.invalidBlock }
            return info
        }

        let manager = FileManager.default
        let bytes = try Data(contentsOf: url)
        let before = try infoAtPath()
        let attributes = try manager.attributesOfItem(atPath: url.path)
        let date = try XCTUnwrap(attributes[.modificationDate] as? Date)
        try manager.setAttributes([.modificationDate: date.addingTimeInterval(-60)], ofItemAtPath: url.path)
        let updated = try manager.attributesOfItem(atPath: url.path)
        XCTAssertNotEqual(try XCTUnwrap(updated[.modificationDate] as? Date), date)
        let after = try infoAtPath()
        XCTAssertEqual(after.st_dev, before.st_dev)
        XCTAssertEqual(after.st_ino, before.st_ino)
        XCTAssertEqual(after.st_size, before.st_size)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        return bytes
    }

    func testTimeOnlyChangeOnOpenTrackPreventsSeal() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 8_000, inputs: [1], stereo: false, partSeconds: 1)
            let archive = try Archive(folder: folder, layout: layout)
            try write([0], to: archive)
            let file = folder.appendingPathComponent("Writing-1.partial/In-1.wav")
            let bytes = try changeTrackTimeOnly(file)
            XCTAssertThrowsError(try archive.finish(reason: "Stopped")) {
                XCTAssertEqual($0 as? Archive.Failure, .invalidBlock)
            }
            XCTAssertEqual(archive.partCount, 0)
            XCTAssertFalse(exists(folder, "end.json"))
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }

    func testTimeOnlyChangeOnSealedPartWhileWritingNextPairPreservesAllFrames() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 11_025, inputs: [3, 4], stereo: true, partSeconds: 1)
            let archive = try Archive(folder: folder, layout: layout)
            // Write the original PCM in uneven blocks. Its reread crosses 64 KiB.
            let source = (0..<(layout.partFrames * 2)).map { Float($0 % 29) / 32 }
            try write(Array(source.prefix(514)), to: archive)
            try write(Array(source.dropFirst(514)) + [0.25, -0.5], to: archive)
            XCTAssertEqual(archive.partCount, 1)
            let file = folder.appendingPathComponent("Part-000001/In-3-4.wav")
            let bytes = try changeTrackTimeOnly(file)
            try write([-0.25, 0.5], to: archive)
            try archive.finish(reason: "Stopped")
            let end = try read(Archive.End.self, folder, "end.json")
            XCTAssertEqual(end.frames, Int64(layout.partFrames + 2))
            XCTAssertEqual(end.parts, 2)
            XCTAssertEqual(try Data(contentsOf: file), bytes)
            XCTAssertEqual(try wave(file, channels: 2, rate: layout.rate, frames: layout.partFrames), source)
            let last = folder.appendingPathComponent("Part-000002/In-3-4.wav")
            XCTAssertEqual(try wave(last, channels: 2, rate: layout.rate, frames: 2), [0.25, -0.5, -0.25, 0.5])
            let receipt = archive.receipt(capturedFrames: end.frames, stop: .user, expectedReason: "Stopped")
            XCTAssertTrue(receipt.verified && receipt.framesMatch)
            XCTAssertFalse(receipt.passed)
        }
    }

    func testSameLengthEditAtEndOfSealedPayloadStillBlocksManifestAndKeepsLaterFrames() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 11_025, inputs: [3, 4], stereo: true, partSeconds: 1)
            let archive = try Archive(folder: folder, layout: layout)
            try write(Array(repeating: 0, count: layout.partFrames * 2), to: archive)
            let file = folder.appendingPathComponent("Part-000001/In-3-4.wav")
            let handle = try FileHandle(forWritingTo: file)
            let length = try handle.seekToEnd()
            XCTAssertGreaterThan(length, 65_536 + 58)
            try handle.seek(toOffset: length - 1)
            try handle.write(contentsOf: Data([1]))
            try handle.close()
            let edited = try changeTrackTimeOnly(file)
            try write([0.25, -0.5], to: archive)
            XCTAssertThrowsError(try archive.finish(reason: "Stopped")) {
                XCTAssertEqual($0 as? Archive.Failure, .invalidBlock)
            }
            XCTAssertEqual(archive.sealedFrames, Int64(layout.partFrames + 1))
            XCTAssertEqual(archive.partCount, 2)
            XCTAssertFalse(exists(folder, "end.json"))
            XCTAssertEqual(try Data(contentsOf: file), edited)
            let last = folder.appendingPathComponent("Part-000002/In-3-4.wav")
            XCTAssertEqual(try wave(last, channels: 2, rate: layout.rate, frames: 1), [0.25, -0.5])
        }
    }

    func testSealedTrackReplacementWithIdenticalBytesCannotPublishEnd() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 8_000, inputs: [1], stereo: false, partSeconds: 1)
            let archive = try Archive(folder: folder, layout: layout)
            try write(Array(repeating: 0.125, count: layout.partFrames), to: archive)
            let file = folder.appendingPathComponent("Part-000001/In-1.wav")
            let moved = folder.appendingPathComponent("moved.wav")
            try FileManager.default.moveItem(at: file, to: moved)
            let original = try Data(contentsOf: moved)
            try original.write(to: file, options: .withoutOverwriting)
            XCTAssertThrowsError(try archive.finish(reason: "Stopped")) {
                XCTAssertEqual($0 as? Archive.Failure, .invalidBlock)
            }
            XCTAssertFalse(exists(folder, "end.json"))
            XCTAssertEqual(try Data(contentsOf: file), original)
            XCTAssertEqual(try Data(contentsOf: moved), original)
        }
    }

    func testTimeOnlyChangeAfterFinishAllowsUnchangedPayload() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 8_000, inputs: [1], stereo: false, partSeconds: 1)
            let archive = try Archive(folder: folder, layout: layout)
            try write(Array(repeating: 0, count: layout.partFrames), to: archive)
            try archive.finish(reason: "Stopped")
            let file = folder.appendingPathComponent("Part-000001/In-1.wav")
            let bytes = try changeTrackTimeOnly(file)
            try archive.verifyClosedFiles(expectedReason: "Stopped")
            XCTAssertTrue(exists(folder, "end.json"))
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }

    func testEditedClosedFileWithUnchangedLengthCannotCertifyTake() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 48_000, inputs: [3, 4], stereo: true)
            let archive = try Archive(folder: folder, layout: layout)
            try write(Array(repeating: 0.125, count: 512 * 2), to: archive)
            try archive.finish(reason: "Stopped")
            try archive.verifyClosedFiles(expectedReason: "Stopped")
            let track = folder.appendingPathComponent("Part-000001/In-3-4.wav")
            let other = try FileHandle(forWritingTo: track)
            try other.seek(toOffset: 98)
            try other.write(contentsOf: Data(repeating: 0xff, count: 8))
            try other.close()
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1234567890)],
                                                  ofItemAtPath: track.path)
            XCTAssertThrowsError(try archive.verifyClosedFiles(expectedReason: "Stopped"))
            XCTAssertFalse(archive.receipt(capturedFrames: 512, stop: .user, expectedReason: "Stopped").verified)
        }
    }

    func testRepairedPayloadMustMatchAcrossDifferentBlockSizesAndPartBoundaries() throws {
        try withFolder { folder in
            let layout = try Layout(rate: 48_000, inputs: [3, 4, 9, 10], stereo: true, partSeconds: 1)
            let archive = try Archive(folder: folder, layout: layout)
            for frames in [1, 257, 8_191, 16_385, 24_001] {
                let samples = (0..<(frames * 4)).map { Float($0 % 29) / 32 }
                try write(samples, to: archive)
            }
            try archive.finish(reason: "Stopped")
            XCTAssertEqual(archive.partCount, 2)
            let manager = FileManager.default
            for name in ["Part-000001/In-9-10.wav", "Part-000002/In-3-4.wav"] {
                let path = folder.appendingPathComponent(name)
                let original = try Data(contentsOf: path)
                var edited = original
                edited[edited.count - 1] ^= 1
                try edited.write(to: path)
                try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1234567890)],
                                          ofItemAtPath: path.path)
                XCTAssertThrowsError(try archive.verifyClosedFiles(expectedReason: "Stopped"))
                try original.write(to: path)
                try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1234567890)],
                                          ofItemAtPath: path.path)
                try archive.verifyClosedFiles(expectedReason: "Stopped")
            }
        }
    }

    func testSixSelectedUSBChannelsSurviveRingWrapAndArchiveBoundaryAtBothBufferSizes() throws {
        for blockSize in [512, 256] {
            try withFolder { folder in
                let inputs = [3, 4, 9, 10, 11, 12]
                let layout = try Layout(rate: 48_000, inputs: inputs, stereo: true, partSeconds: 1)
                let archive = try Archive(folder: folder, layout: layout)
                let ring = try XCTUnwrap(LiveInputRing(channels: inputs.map { $0 - 1 }, capacityFrames: 773))
                let total = layout.partFrames + 17
                var block = [Float](repeating: 0, count: 12 * blockSize)
                var output = [Float](repeating: 0, count: 6 * blockSize)
                for start in stride(from: 0, to: total, by: blockSize) {
                    let count = min(blockSize, total - start)
                    for i in 0..<(count * 12) { block[i] = Float(start * 12 + i) / 1_048_576 }
                    block.withUnsafeBufferPointer { data in
                        guard let base = data.baseAddress else { return XCTFail("Missing input") }
                        ring.append(frames: count, sampleTime: Int64(start)) { lane in
                            .init(first: base + lane, stride: 12, frames: count)
                        }
                    }
                    let received = output.withUnsafeMutableBufferPointer { data in
                        data.baseAddress.map { ring.read(into: $0, maxFrames: blockSize) } ?? 0
                    }
                    XCTAssertEqual(received, count)
                    try write(Array(output.prefix(received * inputs.count)), to: archive)
                }
                ring.stop()
                XCTAssertNil(ring.fault)
                XCTAssertTrue(ring.isFinished)
                try archive.finish(reason: "Stopped")
                let receipt = archive.receipt(capturedFrames: Int64(ring.totalFrames), stop: .user, expectedReason: "Stopped")
                XCTAssertTrue(receipt.verified && receipt.framesMatch)
                XCTAssertFalse(receipt.passed) // A short regression run is never a two-hour check.
                for left in [3, 9, 11] {
                    let name = "In-\(left)-\(left + 1).wav"
                    let first = folder.appendingPathComponent("Part-000001/" + name)
                    let last = folder.appendingPathComponent("Part-000002/" + name)
                    var audio = try wave(first, channels: 2, rate: layout.rate, frames: layout.partFrames)
                    audio += try wave(last, channels: 2, rate: layout.rate, frames: 17)
                    for (i, sample) in audio.enumerated() {
                        let index = (i / 2) * 12 + left - 1 + (i % 2)
                        if sample != Float(index) / 1_048_576 {
                            XCTFail("Unexpected PCM at pair \(left), sample \(i), block size \(blockSize)")
                            break
                        }
                    }
                }
            }
        }
    }
}
