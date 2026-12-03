import EchoelCore
import EchoelKernels
import XCTest
@testable import EchoelEngine

/// A steady tone: `level` on both channels for every frame, at the track's gains.
private final class SteadyInstrument: HostedInstrument, @unchecked Sendable {
    let sampleRate: Double
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    init(sampleRate: Double) { self.sampleRate = sampleRate }
    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}
    func noteOn(pitch: UInt8, velocity: UInt8, offset: Int) {}
    func noteOff(pitch: UInt8, offset: Int) {}
    func control(status: UInt8, _ data1: UInt8, _ data2: UInt8, offset: Int) {}
    func allNotesOff(offset: Int) {}
    func render(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                gainLeft: Float, gainRight: Float) {
        for i in 0..<frames {
            left[i] += 0.5 * gainLeft
            right[i] += 0.5 * gainRight
        }
    }
}

/// An insert that reads a level as the Envelope Follower does, after each piece it processed: a
/// level that rises over a second of processed frames, so where it is read decides what is heard.
/// `pieces` holds the length of each piece.
private final class RisingFollower: HostedProcessor, @unchecked Sendable {
    let sampleRate: Double
    let isBypassed = false
    let insert: InsertID? = nil
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    private var processed = 0
    private(set) var pieces: [Int] = []
    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        pieces.reserveCapacity(4_096)
    }
    var modulationLevel: Double? { Swift.min(1, Double(processed) / sampleRate) }
    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}
    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        processed += frames
        pieces.append(frames)
    }
}

/// A route that reads the Envelope Follower reads it at the same points of the song whatever the
/// buffer: an export in 4,096-frame chunks moves the fader as playback in device buffers does.
final class FollowerTimingTests: XCTestCase {
    private let rate = 48_000.0

    private func song(routed: Bool) throws -> (Project, TrackID) {
        var project = Project(tempo: 120)
        let track = TrackID()
        let plugin = PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("Pure"),
                                     manufacturer: PluginComponent.code("Test"), name: "Pure", manufacturerName: "Test")
        try Command.addTrack(id: track, name: "Pad", kind: .instrument, index: nil).apply(to: &project)
        try Command.setInstrumentPlugin(track, plugin).apply(to: &project)
        if routed {
            try Command.setModRoute(ModulationRoute(source: .envelope1, target: .volume(track), depth: -1)).apply(to: &project)
        }
        return (project, track)
    }

    /// Plays `frames` in buffers of `block`; the left channel and the follower's pieces.
    private func play(routed: Bool = true, frames: Int, block: Int) throws -> ([Float], [Int]) {
        let (project, track) = try song(routed: routed)
        let engine = EngineCore(sampleRate: rate)
        engine.setClickEnabled(false)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: project)
        let follower = RisingFollower(sampleRate: rate)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                      sampleRate: rate, generation: 1, units: [track: SteadyInstrument(sampleRate: rate)],
                                      effects: [track: [follower]]))
        engine.play()
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        var start = 0
        while start < frames {
            let n = Swift.min(block, frames - start)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    engine.render(frameCount: n, left: lp + start, right: rp + start)
                }
            }
            start += n
        }
        return (left, follower.pieces)
    }

    /// The routed song in an engine that plays, its follower, and a way to publish the song again
    /// (as an edit does) and to render one device buffer.
    private func rig() throws -> (engine: EngineCore, follower: RisingFollower, republish: (UInt64) -> Void) {
        let (project, track) = try song(routed: true)
        let engine = EngineCore(sampleRate: rate)
        engine.setClickEnabled(false)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: project)
        let follower = RisingFollower(sampleRate: rate)
        let unit = SteadyInstrument(sampleRate: rate)
        let assigned = slots.slots
        let rate = self.rate
        let republish: (UInt64) -> Void = { generation in
            engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: assigned,
                                          sampleRate: rate, generation: generation, units: [track: unit],
                                          effects: [track: [follower]]))
        }
        republish(1)
        engine.play()
        return (engine, follower, republish)
    }

    private func buffer(_ engine: EngineCore, frames: Int) {
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                engine.render(frameCount: frames, left: lp, right: rp)
            }
        }
    }

    /// A fixed gain (a mute, a fader, a solo) fades over the chunk that takes the changed song. One
    /// frame before a point of the grid that chunk was one frame long: a step instead of a fade.
    func testTheChunkThatTakesAChangedSongIsNoShorterThanASegment() throws {
        let (engine, follower, republish) = try rig()
        buffer(engine, frames: 63)
        let before = follower.pieces.count
        republish(2)
        buffer(engine, frames: 512)
        let taking = follower.pieces[before]
        XCTAssertGreaterThanOrEqual(taking, EngineCore.followerSegment, "the fade keeps at least a segment")
        XCTAssertEqual((63 + taking) % EngineCore.followerSegment, 0, "and the chunk still ends on the song's grid")
        XCTAssertLessThanOrEqual(follower.pieces.dropFirst(before + 1).max() ?? 0, EngineCore.followerSegment,
                                 "after it the follower is read on the grid again")
    }

    /// A song that stands does not move along its grid. Paused one frame before a point, every
    /// chunk was one frame long: the whole graph ran 512 times for one device buffer.
    func testASongThatStandsIsRenderedInWholeSegments() throws {
        let (engine, follower, _) = try rig()
        buffer(engine, frames: 63)
        engine.pause()
        buffer(engine, frames: 512)
        let before = follower.pieces.count
        buffer(engine, frames: 512)
        let standing = Array(follower.pieces.dropFirst(before))
        XCTAssertEqual(standing, [Int](repeating: EngineCore.followerSegment, count: 512 / EngineCore.followerSegment),
                       "whole segments while nothing moves")
    }

    /// Play from where the song stood cuts on the grid with its first chunk, as an export from
    /// there does, instead of one more whole segment from between two points.
    func testPlayFromWhereTheSongStoodIsOnTheGridAtOnce() throws {
        let (engine, follower, _) = try rig()
        buffer(engine, frames: 63)
        engine.pause()
        buffer(engine, frames: 512)
        buffer(engine, frames: 512)
        engine.play()
        let before = follower.pieces.count
        buffer(engine, frames: 512)
        XCTAssertEqual((63 + follower.pieces[before]) % EngineCore.followerSegment, 0, "the first chunk ends on a point")
    }

    func testAnExportReadsTheFollowerAtTheSamePointsAsPlayback() throws {
        let (export, exportPieces) = try play(frames: 24_000, block: 4_096)
        let (live, _) = try play(frames: 24_000, block: 64)
        XCTAssertLessThanOrEqual(exportPieces.max() ?? 0, EngineCore.followerSegment,
                                 "a long chunk is cut on the song's grid while a route reads the follower")
        XCTAssertEqual(export.count, live.count)
        let worst = zip(export, live).map { Swift.abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(worst, 1e-6, "the same readings at the same points: the same fader")
        XCTAssertLessThan(export.last ?? 1, export[64], "the rising level takes the fader down")
    }

    func testABufferBetweenTwoPointsOnlyAddsAReading() throws {
        let (export, _) = try play(frames: 24_000, block: 4_096)
        let (odd, pieces) = try play(frames: 24_000, block: 100)
        XCTAssertLessThanOrEqual(pieces.max() ?? 0, EngineCore.followerSegment)
        // An extra reading inside a segment of 64 frames moves the fader there by what the level
        // rose in less than 64 frames: −1 depth over the fader's travel, a level rising 1/48,000 a frame.
        let worst = zip(export, odd).map { Swift.abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(worst, 0.01, "within one segment of the export")
    }

    func testWithoutARouteTheEngineKeepsItsLongChunks() throws {
        let (_, pieces) = try play(routed: false, frames: 24_000, block: 4_096)
        XCTAssertEqual(pieces.max(), 4_096, "only a song that reads the follower pays for the short pieces")
        XCTAssertEqual(pieces.first, 4_096, "its first chunk too: a new song alone cuts nothing")
    }
}
