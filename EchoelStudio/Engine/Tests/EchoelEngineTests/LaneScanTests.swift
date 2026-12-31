import EchoelCore
import EchoelDSP
import Foundation
import XCTest
@testable import EchoelEngine

/// A block plays every region that sounds in it and no other, wherever the song stands: the render
/// thread jumps over what is past instead of going through it.
final class LaneScanTests: XCTestCase {
    func testEveryBlockFindsWhatSoundsInIt() throws {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random(_ below: Int) -> Int {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Int(seed % UInt64(below))
        }
        let media = MediaFile(name: "Tone", path: "Media/tone.wav", frameCount: 480_000, sampleRate: 48_000)
        let buffer = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 0.1, count: media.frameCount), sampleRate: 48_000))
        for count in [0, 1, 2, 3, 17, 400] {
            var project = Project(tempo: 120)
            let track = TrackID()
            try Command.addMedia(media).apply(to: &project)
            try Command.addTrack(id: track, name: "A", kind: .audio, index: nil).apply(to: &project)
            // Short ones, and now and then one that lasts far beyond many that begin after it.
            project.tracks[0].regions = (0..<count).map { _ in
                AudioRegion(media: media.id, start: Tick(random(20_000)), offset: 0,
                            length: random(10) == 0 ? 200_000 + random(280_000) : 1 + random(5_000))
            }.sorted { $0.start < $1.start }
            let lane = try XCTUnwrap(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: [:],
                                                    sampleRate: 48_000, generation: 1, samples: [media.id: buffer]).audioLanes.first)
            XCTAssertEqual(lane.regions.count, count)
            var starts = (0..<400).map { _ in Int64(random(1_100_000)) }
            for region in lane.regions.prefix(60) { starts += [-1, 0, 1].flatMap { [region.startSample + $0, region.endSample + $0] } }
            for start in starts {
                for length in [Int64(0), 1, 64, 512] {
                    var found: [Int] = []
                    LaneReading().forEachSounding(in: lane, from: start, to: start + length) { _, index in found.append(index) }
                    let expected = lane.regions.indices.filter { lane.regions[$0].startSample < start + length && lane.regions[$0].endSample > start }
                    XCTAssertEqual(found, Array(expected), "\(count) regions, \(start) + \(length)")
                }
            }
        }
    }
}
