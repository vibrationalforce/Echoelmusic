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

    /// The same after a tempo change, where one region reads on from where it was and others are over:
    /// a block finds what a look at the whole lane finds there.
    func testAfterATempoChangeABlockFindsTheSame() throws {
        var seed: UInt64 = 0xD1B5_4A32_D192_ED03
        func random(_ below: Int) -> Int {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Int(seed % UInt64(below))
        }
        let media = MediaFile(name: "Tone", path: "Media/tone.wav", frameCount: 480_000, sampleRate: 48_000)
        let buffer = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 0.1, count: media.frameCount), sampleRate: 48_000))
        func lane(_ project: Project, _ generation: UInt64) throws -> EngineSnapshot.AudioLane {
            try XCTUnwrap(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: [:], sampleRate: 48_000,
                                         generation: generation, samples: [media.id: buffer]).audioLanes.first)
        }
        var readOn = 0
        for (round, tempo) in [60.0, 90, 119, 121, 160, 240].enumerated() {
            var project = Project(tempo: 120)
            let track = TrackID()
            try Command.addMedia(media).apply(to: &project)
            try Command.addTrack(id: track, name: "A", kind: .audio, index: nil).apply(to: &project)
            project.tracks[0].regions = (0..<60).map { _ in
                AudioRegion(media: media.id, start: Tick(random(40_000)), offset: 0, length: 1_000 + random(30_000))
            }.sorted { $0.start < $1.start }
            let old = try lane(project, UInt64(2 * round + 1))
            try Command.setTempo(bpm: tempo).apply(to: &project)
            let new = try lane(project, UInt64(2 * round + 2))
            for _ in 0..<40 {
                let was = old.regions[random(old.regions.count)].startSample + Int64(1 + random(900))
                let now = Int64(Double(was) * 120 / tempo)
                let reading = LaneReading().following(old, at: was, in: new, at: now, retimed: true, glide: 0)
                var all: [(region: EngineSnapshot.Region, index: Int)] = []
                reading.forEachSounding(in: new, from: 0, to: .max) { all.append(($0, $1)) }
                if all.contains(where: { $0.region.startSample != new.regions[$0.index].startSample }) { readOn += 1 }
                for block in 0..<200 {
                    let start = block < 100 ? now + Int64(block) * 512 : Int64(random(1_600_000)), end = start + 512
                    var found: [Int] = []
                    reading.forEachSounding(in: new, from: start, to: end) { found.append($1) }
                    let expected = all.filter { $0.region.startSample < end && $0.region.endSample > start }.map(\.index)
                    XCTAssertEqual(found.sorted(), expected.sorted(), "tempo \(tempo), from \(start)")
                }
            }
        }
        XCTAssertGreaterThan(readOn, 40, "a region that reads on was among them")
    }
}
