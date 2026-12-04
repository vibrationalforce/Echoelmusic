import EchoelCore
import EchoelDSP
import EchoelKernels
import XCTest
@testable import EchoelEngine

/// A steady tone: `level` on both channels for every frame, at the track's gains.
private final class SteadyInstrument: HostedInstrument, @unchecked Sendable {
    let sampleRate: Double
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    private let level: Float
    init(sampleRate: Double, level: Float = 0.5) {
        self.sampleRate = sampleRate
        self.level = level
    }
    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}
    func noteOn(pitch: UInt8, velocity: UInt8, offset: Int) {}
    func noteOff(pitch: UInt8, offset: Int) {}
    func control(status: UInt8, _ data1: UInt8, _ data2: UInt8, offset: Int) {}
    func allNotesOff(offset: Int) {}
    func render(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                gainLeft: Float, gainRight: Float) {
        for i in 0..<frames {
            left[i] += level * gainLeft
            right[i] += level * gainRight
        }
    }
}

/// An insert that reads a level as the Envelope Follower does, after each piece it processed: a
/// level that rises over a second of processed frames, so where it is read decides what is heard
/// (`rises` false: a level that stays at zero, so a route on it moves nothing). `pieces` holds the
/// length of each piece; `onPiece` is called while a piece is processed, with how many there are.
private final class RisingFollower: HostedProcessor, @unchecked Sendable {
    let sampleRate: Double
    let isBypassed = false
    let insert: InsertID? = nil
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    private let rises: Bool
    private var processed = 0
    private(set) var pieces: [Int] = []
    var onPiece: ((Int) -> Void)?
    init(sampleRate: Double, rises: Bool = true) {
        self.sampleRate = sampleRate
        self.rises = rises
        pieces.reserveCapacity(4_096)
    }
    var modulationLevel: Double? { rises ? Swift.min(1, Double(processed) / sampleRate) : 0 }
    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}
    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        processed += frames
        pieces.append(frames)
        onPiece?(pieces.count)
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
        XCTAssertGreaterThanOrEqual(follower.pieces[before], Int(EngineCore.moveFadeFrames),
                                    "and it holds the whole fade the audio tracks start with")
    }

    // MARK: - The fades of a chunk keep their length

    /// One audio track with a region of a 220 Hz sine at the song's start, a clip of that sine half
    /// a beat long to launch (`clip`, in the track's `slot`) and an Envelope Follower that reads
    /// zero (`follower`), in an engine; `routed` adds a route that reads the follower. The route
    /// moves nothing, so the song sounds the same with it and without.
    private func audioEngine(routed: Bool, tempo: Double = 120, seconds: Double = 4)
        throws -> (engine: EngineCore, slot: Int, clip: ClipID, follower: RisingFollower) {
        var project = Project(tempo: tempo)
        let track = TrackID(), clip = ClipID()
        let count = Int(seconds * rate)
        let sine = (0..<count).map { (i: Int) -> Float in Float(0.5 * sin(2 * Double.pi * 220 * Double(i) / 48_000)) }
        let buffer = try XCTUnwrap(SampleBuffer(samples: sine, sampleRate: rate))
        let media = MediaFile(name: "Tone", path: "Media/tone.wav", frameCount: buffer.frameCount, sampleRate: rate)
        try Command.addTrack(id: track, name: "Audio", kind: .audio, index: nil).apply(to: &project)
        try Command.addMedia(media).apply(to: &project)
        try Command.placeAudio(track: track, id: RegionID(), media: media.id, start: 0).apply(to: &project)
        try Command.createAudioClip(track: track, id: clip, name: "Hit", length: MusicalTime.ticksPerQuarter,
                                    audio: ClipAudio(media: media.id, length: Int(30 * rate / tempo))).apply(to: &project)
        if routed {
            try Command.setModRoute(ModulationRoute(source: .envelope1, target: .volume(track), depth: -1)).apply(to: &project)
        }
        let engine = EngineCore(sampleRate: rate)
        engine.setClickEnabled(false)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: project)
        let slot = try XCTUnwrap(slots.slots[track], "an audio track gets a session slot")
        let follower = RisingFollower(sampleRate: rate, rises: false)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                      sampleRate: rate, generation: 1, samples: [media.id: buffer],
                                      effects: [track: [follower]]))
        return (engine, slot, clip, follower)
    }

    /// The left channel of `frames` rendered in device buffers of `block`.
    private func render(_ engine: EngineCore, frames: Int, block: Int = 512) -> [Float] {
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
        return left
    }

    /// What `scene` plays with a route that reads the follower against the same without one.
    private func assertTheRouteChangesNoFade(_ what: String, tempo: Double = 120, seconds: Double = 4,
                                             file: StaticString = #filePath, line: UInt = #line,
                                             _ scene: (EngineCore, Int, ClipID) -> [Float]) throws {
        let without = try audioEngine(routed: false, tempo: tempo, seconds: seconds)
        let with = try audioEngine(routed: true, tempo: tempo, seconds: seconds)
        let plain = scene(without.engine, without.slot, without.clip)
        let routed = scene(with.engine, with.slot, with.clip)
        XCTAssertEqual(plain.count, routed.count, file: file, line: line)
        XCTAssertGreaterThan(plain.map { Swift.abs($0) }.max() ?? 0, 0.2, "the region is heard", file: file, line: line)
        let worst = zip(plain, routed).map { Swift.abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(worst, 1e-4, "\(what): the fades are the ones the song has without a route", file: file, line: line)
    }

    /// The audio tracks fade in after a start and out at a stop inside the chunk that carries it.
    /// Cut on the grid one frame before a point, that chunk was one frame long: a click.
    func testAStartAndAStopBetweenTwoPointsFadeAsWithoutARoute() throws {
        try assertTheRouteChangesNoFade("start and stop") { engine, _, _ in
            engine.seek(toSample: 48_063)                    // inside the region, a frame before a point
            var out = self.render(engine, frames: 512)
            engine.play()
            out += self.render(engine, frames: 2_048)        // a frame before a point again
            engine.pause()
            out += self.render(engine, frames: 512)
            return out
        }
    }

    func testASeekBetweenTwoPointsFadesAsWithoutARoute() throws {
        try assertTheRouteChangesNoFade("seek while playing") { engine, _, _ in
            engine.play()
            var out = self.render(engine, frames: 2_048)
            engine.seek(toSample: 96_047)
            out += self.render(engine, frames: 2_048)
            return out
        }
    }

    /// At 128 BPM a bar is 90,000 frames: the loop over the second bar starts 16 frames after a
    /// point of the grid and ends 32 after one, so each wrap began a chunk of 32 frames.
    func testTheLoopsWrapBetweenTwoPointsFadesAsWithoutARoute() throws {
        let bar = MusicalTime.ticksPerBar(.common)
        try assertTheRouteChangesNoFade("loop wrap", tempo: 128, seconds: 5) { engine, _, _ in
            engine.setLoop(bar..<2 * bar)
            engine.play()
            return self.render(engine, frames: 280_000)
        }
    }

    /// A clip starts and stops on a beat, 22,500 frames at 128 BPM: 36 frames after a point of the
    /// grid, so the chunk it fell in ended 28 frames later, and the fade with it. (The device
    /// buffers start at 2,000 here, so neither beat is near a buffer's end, where the song
    /// without a route has a short fade of its own.)
    func testAClipLaunchedAndStoppedBetweenTwoPointsFadesAsWithoutARoute() throws {
        try assertTheRouteChangesNoFade("launch and stop of a clip", tempo: 128) { engine, slot, clip in
            engine.setLaunchQuantum(MusicalTime.ticksPerQuarter)
            engine.play()
            var out = self.render(engine, frames: 2_000)
            engine.launch(slot: slot, .launch(clip))
            out += self.render(engine, frames: 30_000)
            engine.launch(slot: slot, .stop)
            out += self.render(engine, frames: 30_000)
            return out
        }
    }

    /// A clip launched with no quantum while a device buffer is rendered waits for the next
    /// buffer, as a changed song does: taken by the short rest of this one, its fade was that rest
    /// long. The song without a route takes it with the next buffer's first frame, so the two
    /// sound the same.
    func testAClipLaunchedAtOnceWaitsForAChunkWithRoomForItsFade() throws {
        func scene(routed: Bool) throws -> [Float] {
            let (engine, slot, clip, follower) = try audioEngine(routed: routed)
            engine.setLaunchQuantum(0)
            engine.seek(toSample: 16)
            engine.play()
            var out = render(engine, frames: 512)
            // With a route the next buffer is rendered in pieces of 48, seven times 64, and 16:
            // the launch arrives while the last whole piece is processed, 16 frames left. Without
            // one the buffer is one piece, and the launch arrives while it is processed.
            let before = follower.pieces.count
            follower.onPiece = { count in
                if count == before + (routed ? 8 : 1) { engine.launch(slot: slot, .launch(clip)) }
            }
            out += render(engine, frames: 512)
            follower.onPiece = nil
            out += render(engine, frames: 1_024)
            return out
        }
        let plain = try scene(routed: false)
        let routed = try scene(routed: true)
        let worst = zip(plain, routed).map { Swift.abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(worst, 1e-4, "the clip comes in with the fade it has without a route")
    }

    /// A loop set behind the playhead takes the song back with a chunk that has room for the
    /// move's fade. In device buffers of 128 frames it went back with the rest of the buffer in
    /// which it was set, and the fade was that rest long.
    func testALoopSetBehindThePlayheadWrapsWithAChunkThatHoldsItsFade() throws {
        let bar = MusicalTime.ticksPerBar(.common)
        try assertTheRouteChangesNoFade("loop set behind the playhead") { engine, _, _ in
            engine.play()
            var out = self.render(engine, frames: 100_000, block: 128)
            engine.setLoop(0..<bar)
            out += self.render(engine, frames: 2_048, block: 128)
            return out
        }
    }

    /// A changed song that arrives while a device buffer is rendered is not taken by the short
    /// rest of that buffer: a mute's fade would be that rest long, one frame here.
    func testAChangedSongWaitsForAChunkWithRoomForItsFade() throws {
        var project = Project(tempo: 120)
        let pad = TrackID(), bass = TrackID()
        let plugin = PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("Pure"),
                                     manufacturer: PluginComponent.code("Test"), name: "Pure", manufacturerName: "Test")
        for (id, name) in [(pad, "Pad"), (bass, "Bass")] {
            try Command.addTrack(id: id, name: name, kind: .instrument, index: nil).apply(to: &project)
            try Command.setInstrumentPlugin(id, plugin).apply(to: &project)
        }
        try Command.setModRoute(ModulationRoute(source: .envelope1, target: .volume(pad), depth: -1)).apply(to: &project)
        var muted = project
        try Command.setMute(bass, true).apply(to: &muted)

        let engine = EngineCore(sampleRate: rate)
        engine.setClickEnabled(false)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: project)
        let follower = RisingFollower(sampleRate: rate, rises: false)
        let units: [TrackID: any HostedInstrument] = [pad: SteadyInstrument(sampleRate: rate, level: 0),
                                                      bass: SteadyInstrument(sampleRate: rate)]
        let assigned = slots.slots
        let rate = self.rate
        let publish: (Project, UInt64) -> Void = { song, generation in
            engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: song), project: song, slots: assigned,
                                          sampleRate: rate, generation: generation, units: units,
                                          effects: [pad: [follower]]))
        }
        publish(project, 1)
        engine.play()
        var out = render(engine, frames: 1)
        // The next buffer is rendered in pieces of 63, seven times 64, and 1: the mute arrives
        // while the last whole piece is processed, with one frame of the buffer left.
        let before = follower.pieces.count
        follower.onPiece = { count in
            if count == before + 8 { publish(muted, 2) }
        }
        out += render(engine, frames: 512)
        follower.onPiece = nil
        out += render(engine, frames: 512)

        let full = out[0]
        XCTAssertGreaterThan(full, 0.1, "the bass is heard")
        XCTAssertEqual(out.last ?? 1, 0, accuracy: 1e-6, "and muted in the end")
        let fading = out.filter { $0 > 1e-6 && $0 < full - 1e-6 }.count
        XCTAssertGreaterThanOrEqual(fading, EngineCore.followerSegment - 1, "the mute fades over a segment at least")
    }

    func testAnExportReadsTheFollowerAtTheSamePointsAsPlayback() throws {
        let (export, exportPieces) = try play(frames: 24_000, block: 4_096)
        let (live, _) = try play(frames: 24_000, block: 512)
        XCTAssertEqual(exportPieces.first, Int(EngineCore.moveFadeFrames), "the chunk that starts holds the start's fade")
        XCTAssertLessThanOrEqual(exportPieces.dropFirst().max() ?? 0, EngineCore.followerSegment,
                                 "after it a long chunk is cut on the song's grid while a route reads the follower")
        XCTAssertEqual(export.count, live.count)
        let worst = zip(export, live).map { Swift.abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(worst, 1e-6, "the same readings at the same points: the same fader")
        XCTAssertLessThan(export.last ?? 1, export[64], "the rising level takes the fader down")
    }

    func testABufferBetweenTwoPointsOnlyAddsAReading() throws {
        let (export, _) = try play(frames: 24_000, block: 4_096)
        let (odd, pieces) = try play(frames: 24_000, block: 100)
        XCTAssertLessThanOrEqual(pieces.dropFirst().max() ?? 0, EngineCore.followerSegment)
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
