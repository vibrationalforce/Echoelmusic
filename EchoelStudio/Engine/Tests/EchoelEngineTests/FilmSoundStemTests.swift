import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation
import XCTest

final class FilmSoundStemTests: XCTestCase {
    func testSourceNotePersistsBesideCuesWithoutChangingAudio() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        for note in ["CC0 · Tür", "CC0 · Tür!"] {
            let writer = try WAVWriter(url: url, sampleRate: 48_000, bitDepth: .twentyFour, channels: 1)
            var sample: Float = 0.25
            try withUnsafePointer(to: &sample) { p in
                try writer.append(left: p, right: p, count: 1)
            }
            XCTAssertThrowsError(try writer.finish(sourceNote: "bad\0note"))
            XCTAssertThrowsError(try writer.finish(sourceNote: String(repeating: "a", count: 4_097)))
            try writer.finish(cues: [WAVCue(frame: 0, name: "cut")], sourceNote: note)
            let data = try Data(contentsOf: url)
            func size(at i: Int) -> Int {
                var value = 0
                for byte in 0..<4 { value |= Int(data[i + byte]) << (8 * byte) }
                return value
            }
            let tag = try XCTUnwrap(data.range(of: Data("INFOICMT".utf8))?.lowerBound)
            let bytes = note.utf8.count + 1
            XCTAssertEqual(size(at: 4), data.count - 8)
            XCTAssertEqual(size(at: 40), 3)
            XCTAssertEqual(Array(data[44..<48]), [0, 0, 32, 0])
            XCTAssertNotNil(data.range(of: Data("cue ".utf8)))
            XCTAssertEqual(size(at: tag - 4), 12 + bytes + bytes % 2)
            XCTAssertEqual(size(at: tag + 8), bytes)
            XCTAssertEqual(data[(tag + 12)..<(tag + 11 + bytes)], Data(note.utf8))
            XCTAssertEqual(data.last, 0)
            XCTAssertTrue(data.count.isMultiple(of: 2))
        }
    }

    func testRealStereoWAVPlacesPeakAndKeepsSourceGap() throws {
        let project = Project(tempo: 150)
        var samples = [Float](repeating: 0, count: 4_800)
        samples[480] = 0.75
        let buffer = try XCTUnwrap(SampleBuffer(samples: samples, sampleRate: 48_000))
        let file = MediaFile(name: "Tick", path: "Media/Tick.wav", frameCount: samples.count, sampleRate: 48_000)
        let event = FilmSoundPlan.Event(cue: .init(seconds: 0.407, kind: .click, strength: 1), file: file,
                                        anchor: 0.01, peak: 0.75)
        let plan = try FilmSoundPlan.arrange([event], in: project, targetDB: -15, protectCaptions: true, beatGrid: false)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try FilmSoundStem.writeOfflineWAV(plan, song: project, samples: [:], spatial: false, to: url))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try FilmSoundStem.writeOfflineWAV(plan, song: project, samples: [file.id: buffer], spatial: false, to: url)
        let data = try Data(contentsOf: url)
        let pcm = try XCTUnwrap(data.range(of: Data("data".utf8))?.upperBound) + 4
        let cue = try XCTUnwrap(data.range(of: Data("cue ".utf8))?.lowerBound)
        XCTAssertGreaterThan(cue - pcm, 19_536 * 6)
        var peak: Int = 0, position = -1
        for offset in stride(from: pcm, to: cue - 5, by: 6) {
            let code = Int(data[offset]) | (Int(data[offset + 1]) << 8) | (Int(data[offset + 2]) << 16)
            let magnitude = abs(code >= 0x800000 ? code - 0x1000000 : code)
            if magnitude > peak { peak = magnitude; position = (offset - pcm) / 6 }
        }
        XCTAssertGreaterThan(peak, 10_000)
        XCTAssertLessThan(abs(position - 19_536), 3)
        XCTAssertTrue(data[pcm..<(pcm + 18_000 * 6)].allSatisfy { $0 == 0 })
        XCTAssertThrowsError(try FilmSoundStem.writeOfflineWAV(plan, song: project, samples: [file.id: buffer], spatial: false, to: url))
        XCTAssertEqual(try Data(contentsOf: url), data)
    }
}
