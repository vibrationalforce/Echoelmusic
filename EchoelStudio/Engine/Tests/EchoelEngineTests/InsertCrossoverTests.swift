import EchoelCore
import EchoelDSP
@testable import EchoelKernels
import XCTest
@testable import EchoelEngine

/// One of Echoel's effects on an insert, as `HostedEffect` plays it.
private final class KernelInsert: HostedProcessor, @unchecked Sendable {
    private let kernel: EffectKernel
    private(set) var hasPlayed = false
    let isBypassed = false
    let insert: InsertID? = nil
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    var sampleRate: Double { kernel.sampleRate }
    var latencyFrames: Int { PluginLatency.frames(seconds: kernel.latencySeconds, sampleRate: kernel.sampleRate) }

    init(_ effect: StandardEffect, values: [Float]) {
        kernel = EffectKernel(effect: effect, sampleRate: 48_000, values: values)
        kernel.follow(tempo: 120)
    }

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}
    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        kernel.process(left: left, right: right, frames: frames)
        hasPlayed = true
    }
}

/// A plain level with a ceiling, which remembers nothing: what is heard says exactly which inserts
/// play, and in which order.
private final class LevelInsert: HostedProcessor, @unchecked Sendable {
    let level: Float, ceiling: Float
    private(set) var frames = 0
    var hasPlayed: Bool { frames > 0 }
    let sampleRate = 48_000.0
    let isBypassed = false
    let latencyFrames = 0
    let insert: InsertID? = nil
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]

    init(_ level: Float, ceiling: Float = 10) {
        self.level = level
        self.ceiling = ceiling
    }

    func played(_ sample: Float) -> Float { Swift.min(Swift.max(sample * level, -ceiling), ceiling) }
    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}
    func process(frames count: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        for index in 0..<count {
            left[index] = played(left[index])
            right[index] = played(right[index])
        }
        frames += count
    }
}

/// An echo: what it hears, and most of what it heard 7,000 frames before.
private final class EchoInsert: HostedProcessor, @unchecked Sendable {
    private var heard = [(left: Float, right: Float)](repeating: (0, 0), count: 7_000)
    private var at = 0
    private(set) var hasPlayed = false
    let sampleRate = 48_000.0
    let isBypassed = false
    let latencyFrames = 0
    let insert: InsertID? = nil
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}
    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        for index in 0..<frames {
            let now = (left[index], right[index])
            left[index] += 0.8 * heard[at].left
            right[index] += 0.8 * heard[at].right
            heard[at] = now
            at = (at + 1) % heard.count
        }
        hasPlayed = true
    }
}

/// An insert that hears another track and whose level a lane moves: its sound at that level, and
/// half of its key.
private final class KeyedInsert: HostedProcessor, @unchecked Sendable {
    let insert: InsertID?
    let parameterRanges: [UInt64: ClosedRange<Float>] = [1: 0...1]
    let sampleRate = 48_000.0
    let isBypassed = false
    let latencyFrames = 0
    private(set) var hasPlayed = false
    private let share: Float
    private var level: Float = 1
    private var changes: [(offset: Int, level: Float)] = []
    private var keyLeft: UnsafePointer<Float>?, keyRight: UnsafePointer<Float>?

    init(_ insert: InsertID, share: Float) {
        self.insert = insert
        self.share = share
    }

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) { changes.append((offset, value)) }
    func hear(keyLeft: UnsafePointer<Float>?, keyRight: UnsafePointer<Float>?) {
        self.keyLeft = keyLeft
        self.keyRight = keyRight
    }
    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        for index in 0..<frames {
            for change in changes where change.offset == index { level = change.level }
            left[index] = left[index] * level * share + 0.5 * (keyLeft?[index] ?? 0)
            right[index] = right[index] * level * share + 0.5 * (keyRight?[index] ?? 0)
        }
        changes.removeAll(keepingCapacity: true)
        hasPlayed = true
    }
}

/// An insert that is added, taken off, bypassed, brought back, replaced or moved while the song plays
/// crosses over (`PathSwitch`), whether it has a latency or not: no edit of a chain clicks.
/// `DelayCompensationTests` holds the ones with a latency, and the waits they bring, to more.
final class InsertCrossoverTests: XCTestCase {
    private let rate = 48_000.0

    /// The inserts of the one track, from frame `at` on.
    private struct Edit {
        let at: Int
        let inserts: [any HostedProcessor]
    }

    private struct Song {
        let project: Project
        let track: TrackID
        let samples: [MediaID: SampleBuffer]
    }

    private struct Numbers {
        var state: UInt64
        mutating func next(_ range: ClosedRange<Int>) -> Int {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return range.lowerBound + Int((state >> 11) % UInt64(range.count))
        }

        mutating func value(for parameter: EffectParameter) -> Float {
            let range = parameter.range
            let value = range.lowerBound + Float(next(0...1_000)) / 1_000 * (range.upperBound - range.lowerBound)
            return parameter.unit == .choice || parameter.unit == .boolean ? value.rounded() : value
        }
    }

    /// One audio track that plays a tone of 220 Hz for two seconds.
    private func tone() throws -> Song {
        var project = Project(tempo: 120)
        let media = MediaFile(name: "Tone", path: "Media/tone.wav", frameCount: 96_000, sampleRate: rate)
        let track = TrackID()
        try Command.addMedia(media).apply(to: &project)
        try Command.addTrack(id: track, name: "Tone", kind: .audio, index: nil).apply(to: &project)
        try Command.placeAudio(track: track, id: RegionID(), media: media.id, start: 0).apply(to: &project)
        let wave = (0..<96_000).map { (index: Int) -> Float in Float(0.25 * sin(2 * Double.pi * 220 * Double(index) / 48_000)) }
        return Song(project: project, track: track, samples: [media.id: try XCTUnwrap(SampleBuffer(samples: wave, sampleRate: rate))])
    }

    /// The same song with a pad and a bass beside it, and on the tone or on the bass an insert that
    /// hears the pad and whose level a lane opens and closes on every other sixteenth.
    private func keyed(onBass: Bool) throws -> (song: Song, insert: InsertID) {
        let song = try tone()
        var project = song.project
        let pad = TrackID(), bass = TrackID(), insert = InsertID(), bar = MusicalTime.ticksPerBar(.common)
        for (track, name, pitch) in [(pad, "Pad", 57), (bass, "Bass", 40)] {
            let clip = ClipID()
            try Command.addTrack(id: track, name: name, kind: .instrument, index: nil).apply(to: &project)
            try Command.createClip(track: track, id: clip, name: name, length: bar).apply(to: &project)
            try Command.addNotes(clip, [Note(pitch: pitch, start: 0, length: bar)]).apply(to: &project)
            try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        }
        let keyed = onBass ? bass : song.track
        try Command.addInsert(track: keyed, id: insert, plugin: StandardEffect.compressor.component, index: nil).apply(to: &project)
        try Command.setInsertKeyInput(track: keyed, insert, key: pad).apply(to: &project)
        let level = ParameterAddress(.track(keyed), .plugin(PluginParameter(.insert(insert), address: 1)))
        let points = (0..<16).flatMap { (step: Int) -> [AutomationPoint] in
            let at = Tick(step) * bar / 16, value = step % 2 == 0 ? 1.0 : 0.25
            return [AutomationPoint(tick: at, value: value), AutomationPoint(tick: at + bar / 16 - 1, value: value)]
        }
        try Command.setAutomation(level, points: points).apply(to: &project)
        return (Song(project: project, track: keyed, samples: song.samples), insert)
    }

    /// The left side of `length` frames of the song with the edits published as they come due,
    /// `block()` frames at a time. No plain level among the inserts may play a frame twice.
    private func play(_ song: Song, _ edits: [Edit], length: Int, block: () -> Int = { 128 }) -> [Float] {
        let engine = EngineCore(sampleRate: rate)
        engine.setClickEnabled(false)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: song.project)
        let plan = PlaybackPlan(compiling: song.project)
        var revisions = EventRevisions()                    // as `AudioEngine.send` numbers them: a held note goes on
        var left = [Float](repeating: 0, count: length), right = left
        let levels = edits.flatMap(\.inserts).compactMap { $0 as? LevelInsert }
        var next = 0, start = 0
        while start < length {
            while next < edits.count, edits[next].at <= start {
                engine.publish(EngineSnapshot(plan: plan, project: song.project, slots: slots.slots, sampleRate: rate,
                                              generation: UInt64(next + 1), samples: song.samples,
                                              effects: edits[next].inserts.isEmpty ? [:] : [song.track: edits[next].inserts],
                                              revisions: revisions.update(for: plan)))
                next += 1
            }
            if start == 0 { engine.play() }
            var count = Swift.min(Swift.max(1, block()), length - start)
            if next < edits.count { count = Swift.min(count, edits[next].at - start) }
            let played = levels.map(\.frames)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    engine.render(frameCount: count, left: lp + start, right: rp + start)
                }
            }
            for (insert, before) in zip(levels, played) where insert.frames - before > count {
                XCTFail("an insert plays \(insert.frames - before) of the \(count) frames from \(start) on")
            }
            start += count
        }
        return left
    }

    /// What `dry`, the song without inserts, becomes through `chain`: the inserts come before the
    /// track's pan, which leaves each side √½ of a mono recording.
    private func through(_ chain: [LevelInsert], _ dry: Float) -> Float {
        let centre = Float(0.5).squareRoot()
        return chain.reduce(dry / centre) { $1.played($0) } * centre
    }

    private func steepest(_ samples: [Float], _ range: Range<Int>) -> Float {
        samples.withUnsafeBufferPointer { samples in
            var worst: Float = 0
            for index in range.clamped(to: 1..<samples.count) { worst = Swift.max(worst, abs(samples[index] - samples[index - 1])) }
            return worst
        }
    }

    private func peak(_ samples: [Float], _ range: Range<Int>) -> Float {
        samples[range].map { abs($0) }.max() ?? 0
    }

    /// Each of Echoel's effects at random settings while a tone plays: added, replaced by the same one
    /// anew and taken off; moved past another one, bypassed and brought back. An effect may be louder
    /// for a moment before it has settled; the sound is then as much steeper, and no more. A step is
    /// many times steeper.
    func testNoEffectStepsWhenItComesOrGoesWhileTheSongPlays() throws {
        let song = try tone()
        let dry = play(song, [Edit(at: 0, inserts: [])], length: 9_600)
        let plain = (step: steepest(dry, 4_800..<9_600), peak: peak(dry, 4_800..<9_600))
        var found: [String] = []
        for effect in StandardEffect.allCases {
            var numbers = Numbers(state: 0x9E37_79B9_7F4A_7C15 ^ UInt64(effect.rawValue.utf8.reduce(0) { $0 &* 31 &+ Int($1) }.magnitude))
            let values = EffectKernel.parameters(for: effect).map { numbers.value(for: $0) }
            let make = { KernelInsert(effect, values: values) }
            let one = make()
            let other = StandardEffect.allCases[numbers.next(0...(StandardEffect.allCases.count - 1))]
            let beside = KernelInsert(other, values: EffectKernel.parameters(for: other).map { numbers.value(for: $0) })
            let runs: [[(name: String, edit: Edit)]] = [
                [("", Edit(at: 0, inserts: [])), ("added", Edit(at: 5_056, inserts: [make()])),
                 ("replaced", Edit(at: 19_072, inserts: [make()])), ("taken off", Edit(at: 33_088, inserts: []))],
                [("", Edit(at: 0, inserts: [one, beside])), ("moved past \(other.rawValue)", Edit(at: 14_464, inserts: [beside, one])),
                 ("bypassed beside \(other.rawValue)", Edit(at: 26_432, inserts: [beside])),
                 ("back beside \(other.rawValue)", Edit(at: 32_448, inserts: [beside, one]))],
            ]
            for run in runs {
                let ends = run.dropFirst().map(\.edit.at) + [42_048]
                let live = play(song, run.map(\.edit), length: 42_048)
                for (index, change) in run.enumerated().dropFirst() {
                    let around = change.edit.at..<ends[index], before = (around.lowerBound - 4_096)..<around.lowerBound
                    let after = (around.upperBound - 4_096)..<around.upperBound
                    // With the effect or without it, whichever is steeper: some make the tone very quiet.
                    let calm = Swift.max(steepest(live, before), steepest(live, after), plain.step)
                    let loud = Swift.max(peak(live, before), peak(live, after), plain.peak)
                    let steeper = steepest(live, around) / calm, louder = Swift.max(1, peak(live, around) / loud)
                    if steeper > 2 * louder {
                        found.append(String(format: "%@ %@: %.1f times as steep, %.2f times as loud", effect.rawValue, change.name, steeper, louder))
                    }
                }
            }
        }
        XCTAssertEqual(found, [])
    }

    /// A new insert plays behind the old sound for a tenth of a second, until it has settled; one
    /// that comes back from bypass is heard at once, one that goes is gone at once. Before and after
    /// the glide the sound is exactly the one and exactly the other, at any block size.
    func testANewInsertIsHeardOnceItHasSettledAndOneThatComesBackAtOnce() throws {
        let song = try tone()
        let change = 14_464, length = 24_000, glide = Crossover.rampFrames
        let dry = play(song, [Edit(at: 0, inserts: [])], length: length)
        for block in [64, 100, 256] {
            func check(_ edits: [Edit], from old: Float, to new: Float, hold: Int, _ what: String, line: UInt = #line) {
                let live = play(song, edits, length: length, block: { block })
                for index in (change - 512)..<length where index <= change + hold || index >= change + hold + glide {
                    let level = index <= change + hold ? old : new
                    guard abs(live[index] - dry[index] * level) > 1e-6 else { continue }
                    return XCTFail("\(what), block \(block): frame \(index - change) plays \(live[index]), not \(dry[index] * level)", line: line)
                }
                XCTAssertLessThan(steepest(live, (change - 512)..<length), 1.1 * steepest(dry, 0..<length), "\(what), block \(block)", line: line)
            }
            let half = LevelInsert(0.5)
            check([Edit(at: 0, inserts: []), Edit(at: change, inserts: [LevelInsert(0.5)])], from: 1, to: 0.5, hold: 4_800, "new")
            check([Edit(at: 0, inserts: [half]), Edit(at: 6_016, inserts: []), Edit(at: change, inserts: [half])],
                  from: 1, to: 0.5, hold: glide, "back")
            check([Edit(at: 0, inserts: [LevelInsert(0.5)]), Edit(at: change, inserts: [])], from: 0.5, to: 1, hold: 0, "gone")
            check([Edit(at: 0, inserts: [LevelInsert(0.5)]), Edit(at: change, inserts: [LevelInsert(0.25)])],
                  from: 0.5, to: 0.25, hold: 4_800, "replaced")
        }
    }

    /// Inserts that change their order play in the old one until the edit and in the new one from the
    /// end of the glide on, sample for sample; the one before them and the one after them stay.
    func testInsertsThatChangeTheirOrderPlayInTheOldOneThenInTheNew() throws {
        let song = try tone()
        let change = 14_464, length = 24_000
        let dry = play(song, [Edit(at: 0, inserts: [])], length: length)
        for block in [64, 100, 256] {
            let chain = [LevelInsert(0.9), LevelInsert(2, ceiling: 0.3), LevelInsert(0.5, ceiling: 0.2), LevelInsert(1.5), LevelInsert(0.8)]
            let after = [chain[0], chain[2], chain[3], chain[1], chain[4]]
            let live = play(song, [Edit(at: 0, inserts: chain), Edit(at: change, inserts: after)], length: length, block: { block })
            for index in 8_000..<length where index < change || index >= change + Crossover.rampFrames {
                let expected = through(index < change ? chain : after, dry[index])
                guard abs(live[index] - expected) > 1e-6 else { continue }
                return XCTFail("block \(block): frame \(index - change) plays \(live[index]), not \(expected)")
            }
            XCTAssertLessThan(steepest(live, 8_000..<length), 1.5 * steepest(live, 8_000..<change), "block \(block)")
        }
    }

    /// A chain that changes its order while another edit of it still crosses, or together with one, turned
    /// over at once: a step in the middle of the song (audit F21).
    func testAnOrderThatChangesBesideAnotherEditPlaysWithoutAStep() throws {
        let song = try tone()
        let change = 14_464, length = 30_000
        let dry = play(song, [Edit(at: 0, inserts: [])], length: length)
        let a = 0.5, b = 2.0
        for block in [64, 100, 256] {
            for wait in [0, 64, 1_000, 4_000] {
                for edit in ["arrives", "leaves", "moves"] {
                    let first = LevelInsert(Float(a)), clip = LevelInsert(Float(b), ceiling: 0.3), new = LevelInsert(0.8)
                    let before: [LevelInsert] = edit == "leaves" ? [first, clip, new] : edit == "moves" ? [new, first, clip] : [first, clip]
                    let between: [LevelInsert] = edit == "leaves" ? [first, clip] : edit == "moves" ? [first, clip, new] : [first, clip, new]
                    let after: [LevelInsert] = edit == "leaves" ? [clip, first] : [new, clip, first]
                    let edits = [Edit(at: 0, inserts: before)]
                        + (wait > 0 ? [Edit(at: change, inserts: between)] : []) + [Edit(at: change + wait, inserts: after)]
                    let live = play(song, edits, length: length, block: { block })
                    let what = "\(edit), order \(wait) later, block \(block)"
                    let calm = Swift.max(steepest(live, 8_000..<change), steepest(live, (length - 4_000)..<length))
                    XCTAssertLessThan(steepest(live, 8_000..<length), 1.6 * calm, what)
                    for index in 8_000..<length where index < change || index >= length - 4_000 {
                        let expected = through(index < change ? before : after, dry[index])
                        guard abs(live[index] - expected) > 1e-5 else { continue }
                        XCTFail("\(what): frame \(index) plays \(live[index]), not \(expected)")
                        break
                    }
                }
            }
        }
    }

    /// An insert that hears another track and follows a lane does both to the end: replaced by the
    /// same one loaded anew, as by an undo, until that one has come in, and taken off or bypassed
    /// while it fades. Without its key a vocoder would let the voice through, a ducked bass jump up.
    func testAnInsertThatIsReplacedOrLeavesKeepsItsKeyAndItsAutomation() throws {
        let change = 14_464, length = 24_000, hold = 4_800, glide = Crossover.rampFrames
        for (onBass, block) in [(false, 64), (false, 256), (true, 100), (true, 256)] {
            let (song, insert) = try keyed(onBass: onBass), what = "on the \(onBass ? "bass" : "tone"), block \(block)"
            let without = play(song, [Edit(at: 0, inserts: [])], length: length)
            let one = play(song, [Edit(at: 0, inserts: [KeyedInsert(insert, share: 0.8)])], length: length)
            let two = play(song, [Edit(at: 0, inserts: [KeyedInsert(insert, share: 0.4)])], length: length)
            let replaced = play(song, [Edit(at: 0, inserts: [KeyedInsert(insert, share: 0.8)]),
                                       Edit(at: change, inserts: [KeyedInsert(insert, share: 0.4)])], length: length, block: { block })
            for index in 0..<length where index < change + hold || index >= change + hold + glide {
                let expected = index < change + hold ? one[index] : two[index]
                guard abs(replaced[index] - expected) > 1e-6 else { continue }
                XCTFail("replaced \(what): frame \(index - change) plays \(replaced[index]), not \(expected)")
                break
            }
            let left = play(song, [Edit(at: 0, inserts: [KeyedInsert(insert, share: 0.8)]), Edit(at: change, inserts: [])],
                            length: length, block: { block })
            for index in 0..<length where index < change + glide / 2 || index >= change + glide {
                let expected = one[index] + (without[index] - one[index]) * Crossover.gain(index - change)
                guard abs(left[index] - expected) > 1e-6 else { continue }
                XCTFail("taken off \(what): frame \(index - change) plays \(left[index]), not \(expected)")
                break
            }
        }
    }

    /// An echo repeats what it heard, also the moment at which it came into the song, went and came
    /// back: the tone must have risen and fallen in it, or its edge sounds a moment later.
    func testAnEchoRepeatsNoEdgeOfTheMomentItCameOrWent() throws {
        let song = try tone()
        let calm = steepest(play(song, [Edit(at: 0, inserts: [])], length: 9_600), 4_800..<9_600)
        for block in [64, 100, 256] {
            let echo = EchoInsert()
            let live = play(song, [Edit(at: 0, inserts: []), Edit(at: 5_056, inserts: [echo]), Edit(at: 19_072, inserts: []),
                                   Edit(at: 25_088, inserts: [echo])], length: 42_000, block: { block })
            XCTAssertLessThan(steepest(live, 1_000..<42_000), 2 * calm, "block \(block)")
        }
    }

    /// An insert added and taken off again before anyone has heard it leaves the song as it was.
    func testAnInsertTakenOffBeforeItIsHeardChangesNothing() throws {
        let song = try tone()
        let dry = play(song, [Edit(at: 0, inserts: [])], length: 24_000)
        let live = play(song, [Edit(at: 0, inserts: []), Edit(at: 14_464, inserts: [LevelInsert(0.5)]), Edit(at: 16_000, inserts: [])],
                        length: 24_000)
        XCTAssertEqual(zip(live, dry).filter { $0 != $1 }.count, 0)
    }

    /// Any run of edits of a chain — added, taken off, bypassed, back, replaced, moved — also while the
    /// edit before still holds: the sound never steps, no insert plays a frame twice (`play`), and in
    /// the end the chain plays exactly what it holds.
    func testAnyRunOfInsertEditsPlaysWithoutAStep() throws {
        let song = try tone()
        let length = 60_000
        let dry = play(song, [Edit(at: 0, inserts: [])], length: length)
        for round in 0..<40 {
            var numbers = Numbers(state: 0x2545_F491_4F6C_DD1D &* UInt64(round + 1))
            var chain: [(insert: LevelInsert, isOn: Bool)] = []
            func new() -> LevelInsert {
                LevelInsert([0.5, 0.7, 0.8, 1.25, 1.4][numbers.next(0...4)], ceiling: [10, 0.2, 0.1][numbers.next(0...2)])
            }
            for _ in 0..<numbers.next(0...3) { chain.append((new(), true)) }
            var edits = [Edit(at: 0, inserts: chain.map(\.insert))], at = 8_000, told: [String] = []
            while at < length - 8_000 {
                switch numbers.next(0...5) {
                case 0 where chain.count < 5:
                    let place = numbers.next(0...chain.count)
                    chain.insert((new(), true), at: place)
                    told.append("\(at) new at \(place)")
                case 1 where !chain.isEmpty:
                    let place = numbers.next(0...(chain.count - 1))
                    chain.remove(at: place)
                    told.append("\(at) off at \(place)")
                case 2 where !chain.isEmpty:
                    let place = numbers.next(0...(chain.count - 1))
                    chain[place].isOn.toggle()
                    told.append("\(at) \(chain[place].isOn ? "back" : "bypassed") at \(place)")
                case 3 where !chain.isEmpty:
                    let place = numbers.next(0...(chain.count - 1))
                    chain[place] = (new(), true)
                    told.append("\(at) replaced at \(place)")
                case 4 where chain.count > 1:
                    let place = numbers.next(0...(chain.count - 1)), to = numbers.next(0...(chain.count - 1))
                    chain.insert(chain.remove(at: place), at: to)
                    told.append("\(at) moved from \(place) to \(to)")
                case 5 where chain.count > 1:
                    // As an undo of several steps: the order and the inserts at once.
                    chain.append(chain.removeFirst())
                    chain[0] = (new(), true)
                    told.append("\(at) first to the end, the new first replaced")
                default: continue
                }
                edits.append(Edit(at: at, inserts: chain.filter(\.isOn).map(\.insert)))
                // The next edit comes once this one is heard, or before.
                let settled = numbers.next(0...2) > 0
                at += settled ? numbers.next(5_500...9_000) : numbers.next(64...4_000)
            }
            let what = "round \(round): " + told.joined(separator: ", ")
            let live = play(song, edits, length: length, block: { [32, 64, 128, 256][numbers.next(0...3)] })
            // Never louder than every insert that could play together makes it.
            let loudest = edits.map { edit in edit.inserts.reduce(Float(1)) { $0 * Swift.max(1, ($1 as? LevelInsert)?.level ?? 1) } }.max() ?? 1
            XCTAssertLessThan(steepest(live, 8_000..<length), 1.4 * loudest * steepest(dry, 0..<length), what)
            for index in (length - 1_000)..<length {
                let expected = through(chain.filter(\.isOn).map(\.insert), dry[index])
                guard abs(live[index] - expected) > 1e-5 else { continue }
                XCTFail("\(what): in the end the chain does not play what it holds")
                break
            }
        }
    }
}
