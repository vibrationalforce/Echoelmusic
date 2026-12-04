import EchoelCore
import EchoelDSP
import EchoelKernels
import XCTest
@testable import EchoelEngine

/// Echoel's Compressor on an insert, the way its Audio Unit plays it: what the engine hands it to
/// hear goes on to the kernel.
private final class KeyedCompressor: HostedProcessor, @unchecked Sendable {
    let kernel: EffectKernel
    let isBypassed = false
    let insert: InsertID?
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    var sampleRate: Double { kernel.sampleRate }
    /// The runs that had a key, and whether a key is held right now.
    private(set) var keyedRuns = 0
    private(set) var holdsKey = false

    /// Hard and fast, so a key above the threshold takes the sound down at once: threshold −40 dB,
    /// ratio 20, attack 1 ms, release 50 ms, no knee.
    init(_ insert: InsertID, sampleRate: Double) {
        self.insert = insert
        kernel = EffectKernel(effect: .compressor, sampleRate: sampleRate)
        for (index, value) in [Float(-40), 20, 0.001, 0.05, 0].enumerated() { kernel.setParameter(index, value) }
    }

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}

    func hear(keyLeft: UnsafePointer<Float>?, keyRight: UnsafePointer<Float>?) {
        holdsKey = keyLeft != nil && keyRight != nil
        kernel.hear(keyLeft: keyLeft, keyRight: keyRight)
    }

    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        if holdsKey { keyedRuns += 1 }
        kernel.process(left: left, right: right, frames: frames)
    }
}

/// A compressor that hears another track (`Insert.keyInput`), through the engine and the export.
final class KeyInputTests: XCTestCase {
    private let rate = 48_000.0
    private let bar = MusicalTime.ticksPerBar(.common)

    /// A kick on the first beat of the second half of the bar and a bass that holds through the
    /// bar, the compressor on the bass. `kickFirst` decides which track the engine mixes first.
    private func song(kickFirst: Bool = true, key: Bool = true) throws -> (Project, kick: TrackID, bass: TrackID, InsertID) {
        var project = Project(tempo: 120)
        let kick = TrackID(), bass = TrackID(), insert = InsertID()
        for (track, name) in kickFirst ? [(kick, "Kick"), (bass, "Bass")] : [(bass, "Bass"), (kick, "Kick")] {
            try Command.addTrack(id: track, name: name, kind: .instrument, index: nil).apply(to: &project)
            let clip = ClipID()
            try Command.createClip(track: track, id: clip, name: name, length: bar).apply(to: &project)
            let note = track == kick ? Note(pitch: 36, start: bar / 2, length: 240) : Note(pitch: 40, start: 0, length: bar)
            try Command.addNotes(clip, [note]).apply(to: &project)
            try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        }
        try Command.setInstrumentDevice(kick, .drums).apply(to: &project)
        try Command.addInsert(track: bass, id: insert, plugin: StandardEffect.compressor.component, index: nil).apply(to: &project)
        if key { try Command.setInsertKeyInput(track: bass, insert, key: kick).apply(to: &project) }
        return (project, kick, bass, insert)
    }

    private func render(_ project: Project, bass: TrackID, _ insert: InsertID, isolating: TrackID? = nil)
        -> (OfflineRender.Result, KeyedCompressor) {
        let compressor = KeyedCompressor(insert, sampleRate: rate)
        let result = OfflineRender.render(project, sampleRate: rate, tailSeconds: 0, ringOutSeconds: 0,
                                          effects: [bass: [compressor]], isolating: isolating)
        return (result, compressor)
    }

    private func level(_ samples: [Float], from seconds: Double, for length: Double = 0.03) -> Float {
        let start = Int(seconds * rate), count = Int(length * rate)
        guard start >= 0, start + count <= samples.count, count > 0 else { return .nan }
        var sum: Float = 0
        for i in start..<(start + count) { sum += samples[i] * samples[i] }
        return 20 * log10f(Swift.max((sum / Float(count)).squareRoot(), 1e-9))
    }

    /// The bass alone (its stem): steady before the kick, taken down while the kick sounds, and back
    /// up when it has rung out. The bass on its own is not loud enough to do that: with a
    /// compressor that hears nothing but the bass, the level stays where it is.
    func testABassDucksUnderTheKickThatKeysItsCompressor() throws {
        let (keyedSong, _, bass, insert) = try song()
        let (keyed, compressor) = render(keyedSong, bass: bass, insert, isolating: bass)
        let kickAt = 1.0
        let before = level(keyed.left, from: kickAt - 0.1), under = level(keyed.left, from: kickAt + 0.01)
        XCTAssertGreaterThan(before - under, 10, "the kick takes the bass down: \(before) dB before, \(under) dB under it")
        XCTAssertGreaterThan(compressor.keyedRuns, 0)
        XCTAssertFalse(compressor.holdsKey, "after the chain ran, the insert holds no pointer into the engine")

        let (plainSong, _, plainBass, plainInsert) = try song(key: false)
        let (plain, alone) = render(plainSong, bass: plainBass, plainInsert, isolating: plainBass)
        XCTAssertEqual(level(plain.left, from: kickAt + 0.01), level(plain.left, from: kickAt - 0.1), accuracy: 1,
                       "without a key the kick changes nothing on the bass")
        XCTAssertEqual(alone.keyedRuns, 0)
        XCTAssertGreaterThan(level(plain.left, from: kickAt + 0.01) - under, 10)
    }

    /// The key is the track before its own inserts and fader: a muted kick still keys, the bass's
    /// stem carries the ducking of the mix, and the stems add up to the mix.
    func testAMutedKickStillKeysAndTheStemsAddUpToTheMix() throws {
        let (project, kick, bass, insert) = try song()
        let (mix, _) = render(project, bass: bass, insert)
        let (bassStem, _) = render(project, bass: bass, insert, isolating: bass)
        let (kickStem, _) = render(project, bass: bass, insert, isolating: kick)
        XCTAssertEqual(mix.left.count, bassStem.left.count)
        var worst: Float = 0
        for i in 0..<Swift.min(mix.left.count, bassStem.left.count, kickStem.left.count) {
            worst = Swift.max(worst, abs(mix.left[i] - bassStem.left[i] - kickStem.left[i]))
        }
        XCTAssertLessThan(worst, 1e-5, "the stems add up to the mix")

        var muted = project
        try Command.setMute(kick, true).apply(to: &muted)
        let (withoutKick, _) = render(muted, bass: bass, insert)
        XCTAssertEqual(withoutKick.left, bassStem.left, "a muted kick keys as it did")
    }

    /// The engine takes every key before any chain runs, so the order of the two tracks decides
    /// nothing.
    func testTheOrderOfTheTwoTracksDecidesNothing() throws {
        let (first, _, bassA, insertA) = try song(kickFirst: true)
        let (second, _, bassB, insertB) = try song(kickFirst: false)
        let (a, _) = render(first, bass: bassA, insertA, isolating: bassA)
        let (b, _) = render(second, bass: bassB, insertB, isolating: bassB)
        XCTAssertEqual(a.left, b.left)
        XCTAssertEqual(a.right, b.right)
    }

    /// The engine takes a key from an instrument track. A key from an audio track is kept in the
    /// song and plays as no key, sample for sample; so does a key whose lane the engine has no
    /// slot for.
    func testAKeyTheEngineCannotTakeLeavesTheEffectHearingItself() throws {
        var (project, kick, bass, insert) = try song(key: false)
        let (plain, _) = render(project, bass: bass, insert)
        let audio = TrackID()
        try Command.addTrack(id: audio, name: "Take", kind: .audio, index: nil).apply(to: &project)
        try Command.setInsertKeyInput(track: bass, insert, key: audio).apply(to: &project)
        let (fromAudio, compressor) = render(project, bass: bass, insert)
        XCTAssertEqual(fromAudio.left, plain.left)
        XCTAssertEqual(compressor.keyedRuns, 0)

        try Command.setInsertKeyInput(track: bass, insert, key: kick).apply(to: &project)
        let unit = KeyedCompressor(insert, sampleRate: rate)
        let slots = [kick: 1, bass: 0]
        let snapshot = EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots,
                                      sampleRate: rate, generation: 1, effects: [bass: [unit]])
        XCTAssertEqual(snapshot.keySlots, [1])
        XCTAssertEqual(snapshot.lanes.first { $0.track == bass }?.keyed.map(\.slot), [1])
        let small = snapshot.limited(toSlots: 1)
        XCTAssertEqual(small.keySlots, [])
        XCTAssertEqual(small.lanes.map(\.keyed.count), [0], "the kick's lane is gone, and the key with it")
    }
}
