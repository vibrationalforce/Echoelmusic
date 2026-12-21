import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation
import XCTest

final class FilmSoundStemTests: XCTestCase {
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
