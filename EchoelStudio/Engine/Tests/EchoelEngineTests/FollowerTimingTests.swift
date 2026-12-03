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
