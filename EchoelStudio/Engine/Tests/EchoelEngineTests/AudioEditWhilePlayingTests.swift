import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelEngine

/// A recording edited while it plays: another take chosen, a part deleted, moved, trimmed or just
/// recorded, a new tempo, a seek. What sounded crosses over to what sounds now, nothing steps, and
/// from then on the song plays as if it had been opened that way.
final class AudioEditWhilePlayingTests: XCTestCase {
    private let rate = 48_000.0
    private let bar = MusicalTime.ticksPerBar(.common)
    /// One bar at 120 BPM, in frames.
    private let frames = 96_000
    private let centre = Float(0.5).squareRoot()
    /// The files the songs play, each made once: in a debug build that takes longer than playing them.
    private var files: [String: SampleBuffer] = [:]

    /// One audio track of recordings, each a file of its own.
    private struct Song {
        var project = Project(tempo: 120)
        let track = TrackID()
        var takes: [RegionID] = []
        var samples: [MediaID: SampleBuffer] = [:]

        init() throws { try Command.addTrack(id: track, name: "Voice", kind: .audio, index: nil).apply(to: &project) }

        /// A recording placed at `start`.
        @discardableResult
        mutating func place(_ sound: SampleBuffer, at start: Tick) throws -> RegionID {
            let take = RegionID()
            let media = MediaFile(name: "Take", path: "Media/\(take.rawValue).wav", frameCount: sound.frameCount, sampleRate: sound.sampleRate)
            try Command.addMedia(media).apply(to: &project)
            try Command.placeAudio(track: track, id: take, media: media.id, start: start).apply(to: &project)
            samples[media.id] = sound
            takes.append(take)
            return take
        }

        /// A take recorded over what is there, folded as recording folds it.
        mutating func record(_ sound: SampleBuffer, at start: Tick) throws {
            let take = try place(sound, at: start)
            try Command.foldTake(track: track, take: take.rawValue, group: TakeGroupID()).apply(to: &project)
        }

        mutating func choose(_ take: Int, _ range: Range<Tick>) throws {
            let group = try XCTUnwrap(project.track(track)?.takeGroup(holding: takes[take].rawValue)?.id)
            try Command.compTake(track: track, group: group, take: takes[take].rawValue, start: range.lowerBound, end: range.upperBound)
                .apply(to: &project)
        }

        func region(_ take: Int) throws -> AudioRegion {
            try XCTUnwrap(project.track(track)?.regions.first { $0.id == takes[take] })
        }
    }

    /// The engine playing a song that is edited as it plays, and everything it played.
    private final class Player {
        let engine = EngineCore(sampleRate: 48_000)
        var out: [Float] = []
        /// The track that hears its input, which is silent here.
        var monitored: TrackID?
        private var generation: UInt64 = 0

        init(_ song: Song, at sample: Int = 0) {
            engine.setClickEnabled(false)
            publish(song)
            engine.play()
            if sample > 0 { engine.seek(toSample: Int64(sample)) }
        }

        func publish(_ song: Song, without missing: MediaID? = nil) {
            var slots = SlotAssigner(capacity: engine.slotCapacity)
            slots.update(for: song.project)
            generation += 1
            engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: song.project), project: song.project, slots: slots.slots,
                                          sampleRate: 48_000, generation: generation,
                                          samples: song.samples.filter { $0.key != missing },
                                          monitoring: monitored.map { [$0: 0] } ?? [:]))
        }

        func render(_ count: Int, block: Int = 256) {
            let start = out.count
            out += [Float](repeating: 0, count: count)
            var right = [Float](repeating: 0, count: count), at = 0
            while at < count {
                let n = Swift.min(block, count - at)
                out.withUnsafeMutableBufferPointer { l in
                    right.withUnsafeMutableBufferPointer { r in
                        guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                        engine.render(frameCount: n, left: lp + start + at, right: rp + at)
                    }
                }
                at += n
            }
        }
    }

    /// A steady level, and a tone of 0.4: how far a sample lies from the one before says whether
    /// something stepped.
    private func level(_ level: Float, _ length: Int) throws -> SampleBuffer {
        try file("\(level) for \(length)") { [Float](repeating: level, count: length) }
    }

    private func tone(_ hertz: Double, _ length: Int, peak: Double = 0.4) throws -> SampleBuffer {
        try file("\(hertz) Hz at \(peak) for \(length)") {
            (0..<length).map { Float(peak * sin(2 * Double.pi * hertz * Double($0) / 48_000)) }
        }
    }

    private func file(_ name: String, _ samples: () -> [Float]) throws -> SampleBuffer {
        if let made = files[name] { return made }
        let made = try XCTUnwrap(SampleBuffer(samples: samples(), sampleRate: 48_000))
        files[name] = made
        return made
    }

    private func steepest(_ samples: [Float], _ range: Range<Int>? = nil) -> (step: Float, at: Int) {
        let range = (range ?? 0..<samples.count).clamped(to: 1..<samples.count)
        return samples.withUnsafeBufferPointer { samples in
            var worst: (step: Float, at: Int) = (0, 0)
            for index in range {
                let step = abs(samples[index] - samples[index - 1])
                if step > worst.step { worst = (step, index) }
            }
            return worst
        }
    }

    /// How many of the last `count` samples differ.
    private func different(_ one: [Float], _ other: [Float], last count: Int) -> Int {
        one.withUnsafeBufferPointer { one in
            other.withUnsafeBufferPointer { other in
                (1...count).reduce(0) { $0 + (abs(one[one.count - $1] - other[other.count - $1]) > 1e-6 ? 1 : 0) }
            }
        }
    }

    /// Two takes of four bars, take 0 at 0.5 and take 1 at −0.5, take 0 chosen: every way what
    /// sounds at the playhead can be changed under it.
    func testWhateverAnEditChangesUnderThePlayheadCrossesOver() throws {
        let four = 4 * frames
        func song() throws -> Song {
            var s = try Song()
            try s.record(self.level(0.5, four), at: 0)
            try s.record(self.level(-0.5, four), at: 0)
            try s.choose(0, 0..<4 * bar)
            return s
        }
        let cases: [(name: String, after: Float, edit: (inout Song) throws -> Void)] = [
            ("another take", -0.5, { try $0.choose(1, 0..<4 * self.bar) }),
            ("another take from the playhead's bar on", -0.5, { try $0.choose(1, self.bar..<4 * self.bar) }),
            // The folder ends with it, and the take left over plays.
            ("the take deleted", -0.5, { s in try Command.removeRegion(track: s.track, s.takes[0]).apply(to: &s.project) }),
            ("the take moved away", 0, { s in
                try Command.moveRegion(track: s.track, s.takes[0], start: 8 * self.bar).apply(to: &s.project)
            }),
            ("its end drawn in before the playhead", 0, { s in
                let edits = try XCTUnwrap(Arranging.trimmed(try s.region(0), edge: .end, byTicks: -3 * self.bar,
                                                            in: try XCTUnwrap(s.project.track(s.track)), project: s.project))
                for edit in edits { try edit.apply(to: &s.project) }
            }),
            ("its start drawn in past the playhead", 0, { s in
                let edits = try XCTUnwrap(Arranging.trimmed(try s.region(0), edge: .start, byTicks: 2 * self.bar,
                                                            in: try XCTUnwrap(s.project.track(s.track)), project: s.project))
                for edit in edits { try edit.apply(to: &s.project) }
            }),
            // The same place in the same file, at another level.
            ("a fade drawn over the playhead", 0.5 * Float(frames + 30_512) / Float(four), { s in
                try Command.setRegionFades(track: s.track, s.takes[0], fadeIn: four, fadeOut: 0, fadeInCurve: .linear, fadeOutCurve: .linear)
                    .apply(to: &s.project)
            }),
            ("a new take recorded over it", 0.25, { try $0.record(self.level(0.25, 4 * self.frames), at: 0) }),
            ("a part placed beside it", 0.75, { try $0.place(self.level(0.25, 2 * self.frames), at: self.bar) }),
            ("both takes heard", 0, { s in
                let group = try XCTUnwrap(s.project.track(s.track)?.takeGroups.first?.id)
                try Command.removeTakeGroup(track: s.track, group).apply(to: &s.project)
            }),
        ]
        for block in [64, 256, 1_000] {
            for item in cases {
                var s = try song()
                let player = Player(s, at: frames + 26_000)
                player.render(4_000, block: block)
                try item.edit(&s)
                let from = player.out.count
                player.publish(s)
                player.render(10_000, block: block)
                let what = "\(item.name), block \(block)"
                XCTAssertEqual(player.out[from - 1], 0.5 * centre, accuracy: 1e-6, what)
                XCTAssertEqual(player.out[from + 512], item.after * centre, accuracy: 1e-6, what)
                // From one level to the other in 128 frames, no faster.
                let worst = steepest(player.out, (from - 1_000)..<player.out.count)
                XCTAssertLessThan(worst.step, 1.05 * abs(item.after - 0.5) * centre / 128 + 1e-6, "\(what), frame \(worst.at - from)")
            }
        }
    }

    /// A recording moved a little while it plays is heard from another place in its file, the same
    /// file at the same level: it crosses over to there, and plays on as the song opened that way.
    /// So does one that read on across a new tempo until then.
    func testARecordingMovedUnderThePlayheadCrossesOverToItsNewPlace() throws {
        let sound = try tone(100, 6 * frames)
        let calm = Float(0.4 * 2 * Double.pi * 100 / 48_000) * centre
        for bpm in [120, 133.7] {
            for by in [Tick(5), 120, -120, bar / 2] {
                var s = try Song()
                try s.place(sound, at: bar)
                let player = Player(s, at: 2 * frames + 26_000)
                player.render(4_000)
                try Command.setTempo(bpm: bpm).apply(to: &s.project)
                player.publish(s)
                player.render(9_000)
                try Command.moveRegion(track: s.track, s.takes[0], start: bar + by).apply(to: &s.project)
                player.publish(s)
                player.render(1_024)
                let anew = Player(s, at: Int(player.engine.positionSample))
                player.render(20_000)
                anew.render(20_000)
                let what = "\(by) ticks at \(bpm) BPM"
                // Both places at once, one falling and one rising over 128 frames, on top of the tone's own slope.
                XCTAssertLessThan(steepest(player.out, 1_000..<player.out.count).step, calm + 0.8 * centre / 128, what)
                XCTAssertEqual(different(player.out, anew.out, last: 19_000), 0, what)
            }
        }
    }

    /// A file that is not loaded, or no longer: a recording goes and comes without a step.
    func testARecordingWhoseFileComesInWhileItShouldPlayRisesFromSilence() throws {
        var s = try Song()
        try s.place(level(0.5, 4 * frames), at: 0)
        let player = Player(s)
        player.render(60_000)
        player.publish(s, without: s.samples.keys.first)
        player.render(10_000)
        XCTAssertEqual(player.out[60_512], 0, accuracy: 1e-6)
        player.publish(s)
        player.render(10_000)
        XCTAssertEqual(player.out[70_512], 0.5 * centre, accuracy: 1e-6)
        XCTAssertLessThan(steepest(player.out, 1_000..<player.out.count).step, 1.05 * 0.5 * centre / 128)
    }

    /// An edit that changes nothing under the playhead changes no sample until the playhead gets
    /// there: no lane fades for it.
    func testAnEditElsewhereLeavesEverySampleAsItWas() throws {
        var s = try Song()
        try s.record(tone(220, 4 * frames), at: 0)
        try s.record(tone(330, 4 * frames), at: 0)
        try s.choose(0, 0..<2 * bar)
        let edits: [(name: String, edit: (inout Song) throws -> Void)] = [
            ("another take further on", { try $0.choose(0, 3 * self.bar..<4 * self.bar) }),
            ("another take before", { try $0.choose(1, 0..<self.bar / 2) }),
            ("a cut in the recording that plays", { s in
                try Command.splitRegion(track: s.track, s.takes[0], at: self.bar + 1_200, newID: RegionID()).apply(to: &s.project)
            }),
            ("its end drawn in further on", { s in
                let edits = try XCTUnwrap(Arranging.trimmed(try s.region(0), edge: .end, byTicks: -self.bar,
                                                            in: try XCTUnwrap(s.project.track(s.track)), project: s.project))
                for edit in edits { try edit.apply(to: &s.project) }
            }),
            ("a part placed further on", { try $0.place(self.level(0.3, self.frames), at: 6 * self.bar) }),
            ("the other take moved away", { s in
                try Command.moveRegion(track: s.track, s.takes[1], start: 8 * self.bar).apply(to: &s.project)
            }),
            ("another track", { s in
                try Command.addTrack(id: TrackID(), name: "Other", kind: .audio, index: nil).apply(to: &s.project)
            }),
        ]
        let still = Player(s, at: frames + 26_000)
        still.render(60_000)
        for item in edits {
            var edited = s
            let player = Player(edited, at: frames + 26_000)
            player.render(4_000)
            try item.edit(&edited)
            player.publish(edited)
            player.render(56_000)
            XCTAssertEqual(player.out.elementsEqual(still.out), true, item.name)
        }
    }

    /// Anything done to recordings while they play, one edit after the other, also while the one
    /// before still crosses over: no step, and shortly after the last edit the song plays exactly
    /// what it plays when it is opened that way and started there. In every other round the tempo
    /// changes in between too; what read on across it goes to its place with a seek.
    func testAnyRunOfEditsPlaysWithoutAStepAndEndsAsTheSongOpenedThatWay() throws {
        for round in 0..<60 {
            var numbers = SystemNumbers(state: 0x9E37_79B9_7F4A_7C15 &* UInt64(round + 1))
            var s = try Song()
            // Even rounds play levels, where a step shows best, odd ones tones, where the place in the file does.
            let levels: [Float] = [0.5, -0.4, 0.3, -0.25, 0.2], moving = round % 4 >= 2
            func sound(_ take: Int, _ length: Int) throws -> SampleBuffer {
                round % 2 == 0 ? try level(levels[take], length) : try tone(23 + 9 * Double(take), length, peak: Double(abs(levels[take])))
            }
            for take in 0..<3 { try s.record(sound(take, 6 * frames), at: 0) }
            let player = Player(s, at: frames - 4_000)
            player.render(4_000)
            var told: [String] = []
            for _ in 0..<14 {
                player.render(numbers.next(1...6) * 32 + (numbers.next(0...2) == 0 ? 0 : numbers.next(0...9_000)),
                              block: [32, 64, 256, 700][numbers.next(0...3)])
                if moving, numbers.next(0...1) == 0 {
                    let bpm = Double(numbers.next(90...150)) + 0.3
                    try Command.setTempo(bpm: bpm).apply(to: &s.project)
                    told.append("\(bpm) BPM")
                    if numbers.next(0...1) == 0 { player.publish(s); player.render(numbers.next(1...400)) }
                }
                let before = s, take = numbers.next(0...(s.takes.count - 1))
                guard let there = s.project.track(s.track)?.regions.first(where: { $0.id == s.takes[take] }) else { continue }
                let from = Tick(numbers.next(0...20)) * bar / 4, to = from + Tick(numbers.next(1...12)) * bar / 4
                do {
                    switch numbers.next(0...8) {
                    case 0...2 where s.project.track(s.track)?.takeGroup(holding: there.id.rawValue) != nil:
                        try s.choose(take, from..<Swift.min(to, 6 * bar))
                        told.append("choose \(take) \(from)..<\(to)")
                    case 3:
                        try Command.removeRegion(track: s.track, s.takes[take]).apply(to: &s.project)
                        told.append("delete \(take)")
                    case 4:
                        try Command.moveRegion(track: s.track, s.takes[take], start: from).apply(to: &s.project)
                        told.append("move \(take) to \(from)")
                    case 5:
                        let edge: Arranging.Edge = numbers.next(0...1) == 0 ? .start : .end
                        let by = (numbers.next(0...1) == 0 ? -1 : 1) * Tick(numbers.next(1...8)) * bar / 4
                        guard let edits = Arranging.trimmed(there, edge: edge, byTicks: by,
                                                            in: try XCTUnwrap(s.project.track(s.track)), project: s.project) else { break }
                        for edit in edits { try edit.apply(to: &s.project) }
                        told.append("trim \(take) \(edge) \(by)")
                    case 6:
                        try Command.splitRegion(track: s.track, s.takes[take], at: from, newID: RegionID()).apply(to: &s.project)
                        told.append("split \(take) at \(from)")
                    case 7 where s.takes.count < levels.count:
                        try s.record(sound(s.takes.count, 2 * frames), at: from)
                        told.append("record at \(from)")
                    default:
                        try Command.setRegionGain(track: s.track, s.takes[take], gainDB: Double(numbers.next(-12...6))).apply(to: &s.project)
                        told.append("gain \(take)")
                    }
                } catch { s = before }
                player.publish(s)
            }
            let what = "round \(round): " + told.joined(separator: ", ")
            // A piece's own edges rise and fall over 64 frames, a cut between two takes over 480.
            let worst = steepest(player.out, 1_000..<player.out.count)
            XCTAssertLessThan(worst.step, 0.05, "\(what), frame \(worst.at)")
            player.publish(s)
            player.render(4_800)
            if moving {
                player.engine.seek(toSample: player.engine.positionSample)
                player.render(1_024)
            }
            let anew = Player(s, at: Int(player.engine.positionSample))
            player.render(20_000)
            anew.render(20_000)
            XCTAssertEqual(different(player.out, anew.out, last: 19_000), 0, what)
        }
    }

    private struct SystemNumbers {
        var state: UInt64
        mutating func next(_ range: ClosedRange<Int>) -> Int {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return range.lowerBound + Int((state >> 11) % UInt64(range.count))
        }
    }

    // MARK: - A new tempo while a take plays

    /// Two takes of eight bars, take 0 chosen for the first four bars, take 1 from there on.
    private func cutSong(_ first: SampleBuffer, _ second: SampleBuffer) throws -> Song {
        var s = try Song()
        try s.record(first, at: 0)
        try s.record(second, at: 0)
        try s.choose(0, 0..<4 * bar)
        return s
    }

    /// A chosen take reads on in its file across a new tempo, as a recording outside a folder does:
    /// up to its cut it plays, sample for sample, what it plays without the new tempo.
    func testAChosenTakeReadsOnAcrossTempoChanges() throws {
        var s = try cutSong(tone(220, 8 * frames), tone(331, 8 * frames))
        // In bar 5, inside take 1.
        let steady = Player(s, at: 4 * frames + 20_000)
        steady.render(60_000)
        let player = Player(s, at: 4 * frames + 20_000)
        player.render(12_000)
        for bpm in [126.0, 117, 121.5] {
            try Command.setTempo(bpm: bpm).apply(to: &s.project)
            player.publish(s)
            player.render(16_000)
        }
        XCTAssertEqual(different(player.out, steady.out, last: 60_000), 0, "the take jumped in its file")
    }

    /// At a new tempo the cut to the next take stays on its bar: the take before it plays up to
    /// there, neither ending early, with silence before the cut, nor sounding on under the next.
    func testATakeReadOnAcrossATempoChangePlaysUpToItsCut() throws {
        for (bpm, block) in [(126.0, 256), (150, 64), (114, 256), (90, 700), (120.4, 256)] {
            var s = try cutSong(level(0.5, 8 * frames), level(-0.25, 8 * frames))
            // Bar 3 and a half.
            let player = Player(s, at: 3 * frames + frames / 2 - 4_000)
            player.render(4_000, block: block)
            try Command.setTempo(bpm: bpm).apply(to: &s.project)
            player.publish(s)
            let from = player.out.count
            player.render(frames, block: block)
            // Half a bar at the new tempo, and the crossfade: 5 ms either side, up to whole ticks.
            let cut = from + Int((Double(frames) / 2 * 120 / bpm).rounded())
            let half = 240 + Int(25 * 120 / bpm) + 2
            let what = "\(bpm) BPM"
            for index in from..<(cut - half) where abs(player.out[index] - 0.5 * centre) > 1e-6 {
                XCTFail("\(what): \(cut - index) frames before the cut the take plays \(player.out[index])")
                break
            }
            for index in (cut + half)..<player.out.count where abs(player.out[index] + 0.25 * centre) > 1e-6 {
                XCTFail("\(what): \(index - cut) frames after the cut \(player.out[index]) plays")
                break
            }
            XCTAssertLessThan(steepest(player.out, 1_000..<player.out.count).step, 0.005, what)
        }
    }

    /// A take punched in over two bars has nothing past its cut, and still ends there: at the tempo it
    /// comes back to, it lies behind its place, and the take after it is heard alone from the cut on.
    func testAPunchedInTakeEndsWhereTheNextOneBegins() throws {
        var s = try Song()
        try s.record(level(0.5, 8 * frames), at: 0)
        try s.record(level(-0.25, 2 * frames), at: 2 * bar)
        let player = Player(s, at: 2 * frames + 20_000)
        player.render(4_000)
        for bpm in [126.0, 120] {
            try Command.setTempo(bpm: bpm).apply(to: &s.project)
            player.publish(s)
            player.render(frames)
        }
        let from = player.out.count - Int(player.engine.positionSample)
        player.render(2 * frames)
        for index in (from + 4 * frames + 260)..<player.out.count where abs(player.out[index] - 0.5 * centre) > 1e-6 {
            XCTFail("\(index - from - 4 * frames) frames after the cut \(player.out[index]) plays")
            break
        }
        XCTAssertLessThan(steepest(player.out, 1_000..<player.out.count).step, 0.5 * centre / 60)
    }

    /// The next stretch of a take begins with the crossfade before its cut. A tempo that puts the
    /// playhead into that crossfade, a moment earlier than the one before it did, leaves it as it is.
    func testATempoThatBringsTheNextCutUnderThePlayheadStartsItsTake() throws {
        for bpm in [150.0, 170, 200] {
            for before in stride(from: 250, through: 400, by: 25) {
                var s = try Song()
                try s.record(level(0.5, 6 * frames), at: 0)
                try s.record(level(-0.25, 6 * frames), at: 0)
                try s.choose(0, bar..<2 * bar)
                let player = Player(s, at: 2 * frames - 4_000 - before)
                player.render(4_000)
                try Command.setTempo(bpm: bpm).apply(to: &s.project)
                player.publish(s)
                player.render(2_000)
                XCTAssertEqual(player.out[5_500], -0.25 * centre, accuracy: 1e-6, "\(bpm) BPM, \(before) frames before the cut")
            }
        }
    }

    /// A take that has no more sound than its cut needs ends where it ends, softly.
    func testATakeThatEndsBeforeItsCutAtTheNewTempoFallsSilent() throws {
        var s = try cutSong(level(0.5, 4 * frames + 2_000), level(-0.25, 8 * frames))
        let player = Player(s, at: 3 * frames - 4_000)
        player.render(4_000)
        try Command.setTempo(bpm: 90).apply(to: &s.project)
        player.publish(s)
        let from = player.out.count
        player.render(2 * frames)
        // It plays its file to the end, a bar and 2,000 frames; the cut is a bar at 90 BPM away.
        XCTAssertEqual(player.out[from + frames + 1_000], 0.5 * centre, accuracy: 1e-6)
        XCTAssertEqual(player.out[from + frames + 3_000], 0, accuracy: 1e-6)
        XCTAssertEqual(player.out[from + frames * 4 / 3 + 1_000], -0.25 * centre, accuracy: 1e-6)
        XCTAssertLessThan(steepest(player.out, 1_000..<player.out.count).step, 0.5 * centre / 60)
    }

    /// Two recordings that sound at once keep their places to each other at a new tempo: neither
    /// reads on, both cross over to where the song has them now.
    func testTwoRecordingsAtOnceGoToTheirPlacesTogetherAtANewTempo() throws {
        let calm = Float(0.4 * 2 * Double.pi * (100 + 157) / 48_000) * centre
        for bpm in [133.7, 104.2] {
            var s = try Song()
            try s.place(tone(100, 6 * frames), at: 0)
            try s.place(tone(157, 6 * frames), at: bar / 2)
            let player = Player(s, at: 2 * frames + 26_000)
            player.render(4_000)
            try Command.setTempo(bpm: bpm).apply(to: &s.project)
            player.publish(s)
            player.render(1_024)
            let anew = Player(s, at: Int(player.engine.positionSample))
            player.render(20_000)
            anew.render(20_000)
            // Four sounds at once for 128 frames, two falling and two rising.
            XCTAssertLessThan(steepest(player.out, 1_000..<player.out.count).step, calm + 1.6 * centre / 128, "\(bpm) BPM")
            XCTAssertEqual(different(player.out, anew.out, last: 19_000), 0, "\(bpm) BPM")
        }
    }

    /// A recording that reads on at a new tempo goes to its place in the song once a clip of its track
    /// has played: given back, the arrangement plays as if the song had been opened there.
    func testARecordingComesBackAtItsPlaceAfterALaunchedClip() throws {
        var s = try Song()
        try s.place(tone(220, 8 * frames), at: 0)
        let clip = ClipID(), media = try XCTUnwrap(s.project.media.first)
        try Command.createAudioClip(track: s.track, id: clip, name: "Loop", length: bar, audio: ClipAudio(media: media.id, length: frames))
            .apply(to: &s.project)
        let player = Player(s, at: 2 * frames + 26_000)
        player.engine.setLaunchQuantum(0)
        player.render(4_000)
        try Command.setTempo(bpm: 133.7).apply(to: &s.project)
        player.publish(s)
        player.render(4_000)
        var slots = SlotAssigner(capacity: player.engine.slotCapacity)
        slots.update(for: s.project)
        let slot = try XCTUnwrap(slots.slots[s.track])
        player.engine.launch(slot: slot, .launch(clip))
        player.render(12_000)
        player.engine.launch(slot: slot, .backToArrangement)
        player.render(1_024)
        let anew = Player(s, at: Int(player.engine.positionSample))
        player.render(20_000)
        anew.render(20_000)
        XCTAssertEqual(different(player.out, anew.out, last: 19_000), 0)
    }

    /// A clip launched during the count-in waits for the downbeat. A new tempo until then, or an edit
    /// of its loop, lets nothing of it through, also on a track that hears its input.
    func testAClipLaunchedDuringTheCountInWaitsInSilence() throws {
        var s = try Song()
        try s.place(level(0.5, 8 * frames), at: 0)
        let clip = ClipID(), media = try XCTUnwrap(s.project.media.first)
        try Command.createAudioClip(track: s.track, id: clip, name: "Loop", length: bar, audio: ClipAudio(media: media.id, length: frames))
            .apply(to: &s.project)
        let player = Player(s, at: 2 * frames)
        player.monitored = s.track
        player.publish(s)
        player.render(1_000)
        player.engine.stop()
        player.render(1_000)
        player.engine.seek(toSample: Int64(2 * frames))
        let countIn = try XCTUnwrap(CountIn(bars: 1, at: 2 * bar, tempoMap: s.project.tempoMap, meterMap: s.project.meterMap, sampleRate: rate))
        player.engine.startCountIn(countIn)
        var slots = SlotAssigner(capacity: player.engine.slotCapacity)
        slots.update(for: s.project)
        player.engine.launch(slot: try XCTUnwrap(slots.slots[s.track]), .launch(clip))
        // Past the first click.
        player.render(12_000)
        let quiet = player.out.count
        for bpm in [126.0, 133, 120] {
            try Command.setTempo(bpm: bpm).apply(to: &s.project)
            player.publish(s)
            player.render(1_000)
        }
        try Command.setClipAudio(clip, offset: 9_000, length: frames).apply(to: &s.project)
        player.publish(s)
        player.render(1_000)
        XCTAssertEqual(player.out[quiet...].map(abs).max(), 0, "something sounded before the downbeat")
        player.render(96_000)
        XCTAssertEqual(player.out[player.out.count - 5_000], 0.5 * centre, accuracy: 1e-5, "the clip plays from the downbeat on")
    }

    /// The tempo moving a little thirty times a second, as Flow and a followed clock move it, under a
    /// track that changes its take every bar: always one take sounds, never none and never two.
    func testATempoThatKeepsMovingUnderChosenTakesNeverStepsAndNeverGaps() throws {
        for direction in [1.0, -1] {
            var s = try Song()
            for take in [Float(0.5), 0.4] { try s.record(level(take, 8 * frames), at: 0) }
            for pair in 0..<4 { try s.choose(0, Tick(2 * pair) * bar..<Tick(2 * pair + 1) * bar) }
            let player = Player(s)
            player.render(4_800)
            for step in 0..<300 {
                try Command.setTempo(bpm: 120 + direction * Double(step % 100) * 0.4).apply(to: &s.project)
                player.publish(s)
                player.render(1_600)
            }
            let sounding = player.out[1_000...]
            XCTAssertGreaterThan(sounding.min() ?? 0, 0.4 * centre - 1e-4, "\(direction)")
            // Two takes of one sign over an equal-power cut are louder than either, by less than half.
            XCTAssertLessThan(sounding.max() ?? 1, 0.66 * centre, "\(direction)")
            XCTAssertLessThan(steepest(player.out, 1_000..<player.out.count).step, 0.003, "\(direction)")
        }
    }

    /// A seek, the loop's wrap, a nudge, a pause and a stop fade out what was playing, also when it
    /// had read on across a new tempo and so was not at its place.
    func testAMoveAwayFromARecordingThatReadOnDoesNotStep() throws {
        let sound = try tone(100, 6 * frames)
        let calm = Float(0.4 * 2 * Double.pi * 100 / 48_000) * centre
        let moves: [(name: String, move: (EngineCore) -> Void)] = [
            ("a seek", { $0.seek(toSample: 40_000) }),
            ("a jump", { $0.jump(bySamples: 31_000) }),
            ("a nudge", { $0.nudge(bySamples: 200) }),
            ("a pause", { $0.pause() }),
            ("a stop", { $0.stop() }),
        ]
        for item in moves {
            for bpm in [123.3, 133.7, 111.1] {
                var s = try Song()
                try s.place(sound, at: 0)
                let player = Player(s, at: 126_000)
                player.render(4_000)
                try Command.setTempo(bpm: bpm).apply(to: &s.project)
                player.publish(s)
                player.render(10_000)
                item.move(player.engine)
                player.render(10_000)
                // The fade's own slope on top of the tone's: 0.4 over 64 frames, and both sides of it.
                XCTAssertLessThan(steepest(player.out, 1_000..<player.out.count).step, calm + 0.8 * centre / 60, "\(item.name) at \(bpm)")
            }
        }
    }

    /// A recording cut in two reads on over the cut as the whole one does, when the song comes back
    /// to the tempo at which its halves follow on without a break.
    func testACutRecordingReadsOnOverItsCut() throws {
        let sound = try tone(100, 6 * frames)
        var outs: [[Float]] = []
        for cut in [false, true] {
            var s = try Song()
            try s.place(sound, at: 0)
            if cut { try Command.splitRegion(track: s.track, s.takes[0], at: 2 * bar, newID: RegionID()).apply(to: &s.project) }
            let player = Player(s, at: 126_000)
            player.render(4_000)
            for bpm in [127.0, 120] {
                try Command.setTempo(bpm: bpm).apply(to: &s.project)
                player.publish(s)
                player.render(9_000)
            }
            player.render(100_000)
            // Past the cut, a third tempo: the second half goes on from where it is.
            try Command.setTempo(bpm: 133).apply(to: &s.project)
            player.publish(s)
            player.render(20_000)
            outs.append(player.out)
        }
        XCTAssertEqual(different(outs[0], outs[1], last: outs[0].count), 0)
    }

    // MARK: - Edits while a take reads on

    /// On its own a recording is heard once, from its first frame to its last, whatever the tempo does
    /// under it and however often the song is edited elsewhere: nothing of it is left out, and nothing
    /// comes back once it is over.
    func testARecordingIsHeardOnceWhateverTheTempoDoes() throws {
        let from = 90_000, count = 130_000
        var s = try Song()
        try s.place(tone(97, 150_000), at: 0)
        let steady = Player(s, at: from)
        steady.render(count)
        for round in 0..<24 {
            var numbers = SystemNumbers(state: 0x2545_F491_4F6C_DD1D &* UInt64(round + 1)), song = s, told: [String] = []
            let player = Player(song, at: from)
            player.render(1_000)
            while player.out.count < count {
                player.render(Swift.min(numbers.next(1...16_000), count - player.out.count))
                if numbers.next(0...1) == 0 {
                    let bpm = Double(numbers.next(80...170)) + 0.7
                    try Command.setTempo(bpm: bpm).apply(to: &song.project)
                    told.append("\(bpm) BPM at \(player.out.count)")
                } else {
                    told.append("an edit at \(player.out.count)")
                }
                player.publish(song)
            }
            let at = zip(player.out, steady.out).enumerated().first { abs($0.element.0 - $0.element.1) > 1e-6 }?.offset
            XCTAssertNil(at, "round \(round): " + told.joined(separator: ", "))
        }
    }

    /// What is over stays over when the tempo rises, although a faster song has the playhead inside its
    /// place again: the part before a cut, the last take of a folder, a recording by itself.
    func testWhatIsOverStaysOverAtAFasterTempo() throws {
        for bpm in [126.0, 150, 170] {
            // Cut or not, the recording reads on.
            var outs: [[Float]] = []
            for cut in [false, true] {
                var s = try Song()
                try s.place(tone(100, 6 * frames), at: 0)
                if cut {
                    for line in [Tick(1), 2] {
                        let last = try XCTUnwrap(s.project.track(s.track)?.regions.last)
                        try Command.splitRegion(track: s.track, last.id, at: line * bar, newID: RegionID()).apply(to: &s.project)
                    }
                }
                let player = Player(s, at: 2 * frames + 1_000)
                player.render(1_000)
                try Command.setTempo(bpm: bpm).apply(to: &s.project)
                player.publish(s)
                player.render(20_000)
                outs.append(player.out)
            }
            XCTAssertEqual(different(outs[0], outs[1], last: outs[0].count), 0, "a cut recording at \(bpm) BPM")
            for folder in [false, true] {
                var s = try Song()
                if folder { try s.record(level(0.5, 2 * frames), at: 0) }
                try s.record(level(-0.25, 2 * frames), at: 0)
                let player = Player(s, at: 2 * frames + 1_000)
                player.render(1_000)
                try Command.setTempo(bpm: bpm).apply(to: &s.project)
                player.publish(s)
                player.render(2_000)
                player.publish(s)
                player.render(60_000)
                XCTAssertEqual(steepest(player.out).step, 0, "\(folder ? "a take" : "a recording") that was over sounds at \(bpm) BPM")
            }
        }
    }

    /// An edit that changes nothing a track plays – on another track, or a cut in a recording – leaves
    /// every sample as it was, also where a new tempo has taken what plays away from its place.
    func testAnEditElsewhereLeavesATakeThatReadsOnAsItWas() throws {
        for round in 0..<60 {
            var numbers = SystemNumbers(state: 0x9E6C_63D0_876A_3F6B &* UInt64(round + 1)), told: [String] = []
            var s = try Song()
            switch round % 3 {
            case 0:
                // Takes a comp cuts on its beats, each heard in several places.
                for take in 0..<2 { try s.record(tone(61 + 20 * Double(take), 4 * frames), at: 0) }
                for _ in 0..<5 {
                    let beat = Tick(numbers.next(0...14))
                    try s.choose(numbers.next(0...1), beat * bar / 4..<(beat + Tick(numbers.next(1...2))) * bar / 4)
                }
            case 1:
                // One recording with its pauses cut out.
                try s.place(tone(83, 4 * frames), at: 0)
                for beat in stride(from: Tick(2), through: 14, by: 2) {
                    guard let last = s.project.track(s.track)?.regions.last else { continue }
                    try Command.splitRegion(track: s.track, last.id, at: beat * bar / 4, newID: RegionID()).apply(to: &s.project)
                }
                for region in s.project.track(s.track)?.regions.dropFirst() ?? [] where numbers.next(0...2) == 0 {
                    try Command.removeRegion(track: s.track, region.id).apply(to: &s.project)
                }
            default:
                // Two recordings, the second over the end of the first.
                try s.place(tone(71, 2 * frames), at: 0)
                try s.place(tone(109, 2 * frames), at: Tick(numbers.next(5...8)) * bar / 4)
            }
            let from = numbers.next(20_000...150_000)
            let steps: [(after: Int, bpm: Double?)] = (0..<12).map { _ in
                (numbers.next(1...14_000), numbers.next(0...2) == 0 ? Double(numbers.next(80...170)) + 0.7 : nil)
            }
            let cuts = (0..<4).map { _ in Tick(numbers.next(1...31)) * bar / 8 }
            var outs: [[Float]] = []
            for edits in [false, true] {
                var song = s
                let player = Player(song, at: from)
                player.render(1_000)
                for step in steps {
                    player.render(step.after)
                    if let bpm = step.bpm {
                        try Command.setTempo(bpm: bpm).apply(to: &song.project)
                        player.publish(song)
                        if edits { told.append("\(bpm) BPM at \(player.out.count)") }
                    } else if edits {
                        player.publish(song)
                        told.append("an edit at \(player.out.count)")
                    }
                }
                for cut in cuts {
                    // A new tempo and a cut in one snapshot would go to the grid.
                    player.render(400)
                    // Takes are cut as Split cuts them, the one heard at the playhead: one cut past
                    // its stretch of the comp would have less left to read on in.
                    let cut = round % 3 > 0 ? cut : song.project.tempoMap.tick(atSeconds: Double(player.engine.positionSample) / rate)
                    let track = song.project.track(s.track)
                    let heard = track?.takeGroups.first?.comp.first { $0.start < cut && $0.end > cut }?.take
                    if edits, let region = track?.regions.first(where: {
                        $0.start < cut && (Arranging.end(of: $0, in: song.project) ?? 0) > cut && $0.id.rawValue == heard ?? $0.id.rawValue
                    }) {
                        try Command.splitRegion(track: s.track, region.id, at: cut, newID: RegionID()).apply(to: &song.project)
                        player.publish(song)
                        told.append("cut at \(cut) at \(player.out.count)")
                    }
                    player.render(6_000)
                }
                outs.append(player.out)
            }
            // A take cut in two counts its frames from the cut, so its crossfade may be a frame longer.
            let close: Float = round % 3 == 0 ? 1e-3 : 0
            let at = zip(outs[0], outs[1]).enumerated().first { abs($0.element.0 - $0.element.1) > close }?.offset
            XCTAssertNil(at, "round \(round) from \(from): " + told.joined(separator: ", "))
        }
    }

    /// The start of a recording that reads on, drawn in to a line it has passed: nothing it still plays
    /// changes, whatever the rate of its file, although a cut lies on a whole frame of it.
    func testACutBehindThePlayheadLeavesTheRestOfARecordingAlone() throws {
        for rate in [44_100.0, 48_000, 96_000] {
            let made = (0..<Int(4 * rate)).map { Float(0.4 * sin(2 * Double.pi * 90 * Double($0) / rate)) }
            let sound = try XCTUnwrap(SampleBuffer(samples: made, sampleRate: rate))
            for bpm in [113.0, 117, 122, 124, 127, 131] {
                for line in 1...4 {
                    var outs: [[Float]] = []
                    for cut in [false, true] {
                        var s = try Song()
                        try s.place(sound, at: 0)
                        let player = Player(s, at: 123_000)
                        player.render(1_000)
                        try Command.setTempo(bpm: bpm).apply(to: &s.project)
                        player.publish(s)
                        player.render(2_000)
                        if cut {
                            let edits = try XCTUnwrap(Arranging.trimmed(try s.region(0), edge: .start, byTicks: Tick(line) * bar / 4,
                                                                        in: try XCTUnwrap(s.project.track(s.track)), project: s.project))
                            for edit in edits { try edit.apply(to: &s.project) }
                        }
                        player.publish(s)
                        player.render(3_000)
                        outs.append(player.out)
                    }
                    XCTAssertEqual(outs[1].elementsEqual(outs[0]), true, "\(rate) Hz, \(bpm) BPM, the start on beat \(line + 1)")
                }
            }
        }
    }

    /// A recording read on ahead of its place, cut where the playhead has yet to come but the recording
    /// has not, and made quieter from the cut on: it goes on as an uncut one that is made quieter does.
    func testAPartTheRecordingHasReachedBeforeThePlayheadGoesOn() throws {
        var outs: [[Float]] = []
        for cut in [false, true] {
            var s = try Song()
            try s.place(tone(90, 4 * frames), at: 0)
            // Something that begins between the playhead and the cut.
            try s.place(level(0, 100), at: 2 * bar - 200)
            let player = Player(s, at: 150_000)
            player.render(1_000)
            // The playhead stands at 120,800 now, and the recording at 151,000.
            try Command.setTempo(bpm: 150).apply(to: &s.project)
            player.publish(s)
            player.render(16_000)
            var quieter = s.takes[0]
            if cut {
                quieter = RegionID()
                // Bar 3 begins at 153,600; the recording is at frame 167,000.
                try Command.splitRegion(track: s.track, s.takes[0], at: 2 * bar, newID: quieter).apply(to: &s.project)
                player.publish(s)
                player.render(1_000)
            } else {
                player.publish(s)
                player.render(1_000)
            }
            try Command.setRegionGain(track: s.track, quieter, gainDB: -3).apply(to: &s.project)
            player.publish(s)
            player.render(40_000)
            outs.append(player.out)
        }
        XCTAssertEqual(different(outs[0], outs[1], last: outs[0].count), 0)
    }

    /// A level changed again while the last change still glides goes on from the level it has reached.
    func testALevelChangedAgainWhileItGlidesGoesOnFromThere() throws {
        var s = try Song()
        try s.place(level(0.5, 3 * frames), at: 0)
        let player = Player(s, at: frames)
        player.render(2_000)
        for gain in [-24.0, 0, -24, 0, -24] {
            try Command.setRegionGain(track: s.track, s.takes[0], gainDB: gain).apply(to: &s.project)
            player.publish(s)
            player.render(100, block: 50)
        }
        player.render(4_000)
        XCTAssertLessThan(steepest(player.out, 1_000..<player.out.count).step, 0.5 * centre / 100)
    }
}
