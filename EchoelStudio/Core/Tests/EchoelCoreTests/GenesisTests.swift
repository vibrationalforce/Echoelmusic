import XCTest
@testable import EchoelCore

/// Genesis writes five parts from numbers alone: the same DNA is the same notes, every note lies in
/// the scale and inside its bar, the eight variants differ, a lock keeps a part's notes exactly,
/// evolve moves one bar a step, a morph takes bars from its target in a growing set, a DNA reads
/// back as itself, and accepting is commands the door takes as one step.
final class GenesisTests: XCTestCase {
    private let fourFour = TimeSignature(4, 4)
    private let cMajor = MusicalContext(root: 0, scale: .major)
    private var bar: Tick { MusicalTime.ticksPerBar(fourFour) }

    private func compose(_ dna: GenesisDNA, _ context: MusicalContext? = nil, meter: TimeSignature? = nil) -> Genesis.Score {
        Genesis.compose(dna, context: context ?? cMajor, meter: meter ?? fourFour)
    }

    /// Whether every note of `part` lies on a tone of the chord `chords(bar)` names for its bar.
    private func onTheChord(_ score: Genesis.Score, _ part: Genesis.Part, _ chords: (Int) -> ChordSuggest.Chord?) -> Bool {
        score.events(part).allSatisfy { event in
            guard let chord = chords(Int(event.start / bar)) else { return false }
            return chord.pitchClasses.map(ChordSuggest.pitchClass).contains(ChordSuggest.pitchClass(event.pitch))
        }
    }

    /// The bars of `part` whose notes differ between two scores.
    private func changedBars(_ a: Genesis.Score, _ b: Genesis.Score, _ part: Genesis.Part, bars: Int) -> Set<Int> {
        Set((0..<bars).filter { index in
            let range = Tick(index) * bar..<Tick(index + 1) * bar
            return a.events(part).filter { range.contains($0.start) } != b.events(part).filter { range.contains($0.start) }
        })
    }

    func testTheSameDNAIsTheSameResultAndEveryPartHasNotes() {
        let dna = GenesisDNA(seed: 42, bars: 8)
        let score = compose(dna)
        XCTAssertEqual(score, compose(dna))
        XCTAssertEqual(score.length, 8 * bar)
        XCTAssertEqual(score.chords.count, 8)
        XCTAssertTrue(score.remarks.isEmpty)
        for part in Genesis.Part.allCases { XCTAssertFalse(score.events(part).isEmpty, "\(part)") }
        XCTAssertNotEqual(score.parts, compose(GenesisDNA(seed: 43, bars: 8)).parts, "another seed, another result")
    }

    /// The same numbers on every platform: a checksum of a fixed DNA's notes, measured on the first
    /// run, pins that no change to the generators passes unnoticed.
    func testAFixedDNAKeepsItsNotes() {
        var dna = GenesisDNA(seed: 2026, bars: 4, density: .driving)
        dna = dna.evolved().evolved()
        let score = compose(dna)
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for part in Genesis.Part.allCases {
            for event in score.events(part) {
                for value in [Int64(event.pitch), Int64(event.velocity), event.start, event.length] {
                    hash = (hash ^ UInt64(bitPattern: value)) &* 0x0000_0100_0000_01B3
                }
            }
        }
        let counts = Genesis.Part.allCases.map { score.events($0).count }
        XCTAssertEqual(counts, Self.fixedCounts, "notes per part")
        XCTAssertEqual(hash, Self.fixedHash, "checksum")
    }

    static let fixedCounts = [33, 27, 21, 64, 24]
    static let fixedHash: UInt64 = 14_105_543_211_260_597_417

    func testEveryNoteLiesInTheScaleInsideItsBarAndInRange() {
        var results = 0
        for scale in Scale.allCases where scale != .chromatic {
            for root in [0, 3, 7, 10] {
                for density in Genesis.Density.allCases {
                    let context = MusicalContext(root: root, scale: scale)
                    for meter in [fourFour, TimeSignature(3, 4), TimeSignature(7, 8)] {
                        let score = compose(GenesisDNA(seed: UInt64(root * 31 + (Genesis.Density.allCases.firstIndex(of: density) ?? 0)), bars: 4, density: density),
                                            context, meter: meter)
                        guard !score.isEmpty else {
                            XCTAssertEqual(score.remarks, [.tooFewChords], "\(scale) on \(root)")
                            continue
                        }
                        results += 1
                        let barTicks = MusicalTime.ticksPerBar(meter)
                        for part in Genesis.Part.allCases {
                            for event in score.events(part) {
                                XCTAssertTrue(context.contains(event.pitch), "\(scale) \(root) \(part): \(event.pitch)")
                                XCTAssertTrue(Note.pitchRange.contains(event.pitch))
                                XCTAssertTrue(Note.velocityRange.contains(event.velocity))
                                XCTAssertGreaterThan(event.length, 0)
                                let barStart = event.start / barTicks * barTicks
                                XCTAssertLessThanOrEqual(event.start + event.length, barStart + barTicks, "\(part) leaves its bar")
                                XCTAssertLessThan(event.start, score.length)
                            }
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(results, 100)
    }

    func testASongWithoutAKeyGetsNoNotesAndSaysWhy() {
        let score = compose(GenesisDNA(seed: 1), MusicalContext(root: 0, scale: .chromatic))
        XCTAssertTrue(score.isEmpty)
        XCTAssertEqual(score.remarks, [.noKey])
        XCTAssertTrue(Genesis.variants(of: GenesisDNA(seed: 1), context: MusicalContext(root: 0, scale: .chromatic), meter: fourFour).isEmpty)
    }

    /// A meter that is not valid is refused before anything divides by it: no notes, and no stop.
    func testAMeterThatIsNotValidGivesNoNotes() {
        for meter in [TimeSignature(4, 0), TimeSignature(0, 4), TimeSignature(4, 3)] {
            let score = compose(GenesisDNA(seed: 3), meter: meter)
            XCTAssertTrue(score.isEmpty, "\(meter)")
            XCTAssertEqual(score.length, 0, "\(meter)")
        }
    }

    func testEightDistinctVariantsTheFirstIsTheDNAWithoutItsMorph() {
        let dna = GenesisDNA(seed: 5, bars: 4)
        let variants = Genesis.variants(of: dna, context: cMajor, meter: fourFour)
        XCTAssertEqual(variants.count, 8)
        XCTAssertEqual(variants.first?.dna, dna)
        XCTAssertEqual(variants.first?.score, compose(dna))
        XCTAssertEqual(Set(variants.map { $0.score.parts.mapValues { Set($0) } }).count, 8, "all eight differ")
        for variant in variants { XCTAssertEqual(compose(variant.dna), variant.score, "each variant's DNA reproduces it") }
        XCTAssertEqual(Genesis.variants(of: dna, context: cMajor, meter: fourFour), variants)

        let morphed = dna.morphing(towards: GenesisDNA(seed: 6, bars: 4), amount: 0.5)
        XCTAssertEqual(Genesis.variants(of: morphed, context: cMajor, meter: fourFour).first?.dna, dna, "the morph is left out")
    }

    func testALockedPartKeepsItsNotesThroughVariantsRandomizeAndEvolve() {
        let dna = GenesisDNA(seed: 9, bars: 8)
        let lockedBass = dna.locking(.bass, true)
        let bass = compose(dna).events(.bass)
        XCTAssertEqual(compose(lockedBass).events(.bass), bass, "locking changes nothing by itself")

        let variants = Genesis.variants(of: lockedBass, context: cMajor, meter: fourFour)
        XCTAssertEqual(variants.count, 8)
        for variant in variants { XCTAssertEqual(variant.score.events(.bass), bass) }
        XCTAssertGreaterThan(Set(variants.map(\.score.chords).map { $0.map(\.name) }).count, 1, "the chords still vary")

        let randomized = lockedBass.randomized(entropy: 0xFEED)
        XCTAssertEqual(compose(randomized).events(.bass), bass, "the bass keeps the chords it was written against")
        XCTAssertNotEqual(compose(randomized).events(.melody), compose(dna).events(.melody))
        XCTAssertEqual(compose(lockedBass.evolved()).events(.bass), bass)
        XCTAssertEqual(lockedBass.evolved().parts[.bass]?.evolution, 0)

        // Unlocking returns the part to the chords of the moment: its own seed over the new chords.
        let unlocked = randomized.locking(.bass, false)
        XCTAssertNil(unlocked.parts[.bass]?.harmony)
        XCTAssertEqual(unlocked.parts[.bass]?.seed, lockedBass.parts[.bass]?.seed)
        let free = compose(unlocked)
        XCTAssertNotEqual(free.chords.map(\.pitchClasses), compose(dna).chords.map(\.pitchClasses), "the chords did change")
        XCTAssertNotEqual(free.events(.bass), bass, "so the unlocked bass moves with them")
        XCTAssertTrue(onTheChord(free, .bass) { free.chords.indices.contains($0) ? free.chords[$0] : nil }, "on the new chords")

        // Everything locked: one variant, the DNA itself.
        var all = dna
        for part in Genesis.Part.allCases { all = all.locking(part, true) }
        XCTAssertEqual(Genesis.variants(of: all, context: cMajor, meter: fourFour).map(\.dna), [all])
        XCTAssertEqual(all.randomized(entropy: 77), all)
    }

    func testRandomizeIsReproducibleFromItsEntropy() {
        let dna = GenesisDNA(seed: 3)
        XCTAssertEqual(dna.randomized(entropy: 11), dna.randomized(entropy: 11))
        XCTAssertNotEqual(dna.randomized(entropy: 11), dna.randomized(entropy: 12))
        for state in dna.randomized(entropy: .max).parts.values { XCTAssertLessThanOrEqual(state.seed, Genesis.maximumSeed) }
    }

    func testEachEvolveStepChangesAtMostOneBarOfAPart() {
        var dna = GenesisDNA(seed: 21, bars: 8).locking(.chords, true)
        var changed = 0
        for _ in 0..<12 {
            let next = dna.evolved()
            let a = compose(dna), b = compose(next)
            XCTAssertEqual(a.events(.chords), b.events(.chords), "locked chords stay")
            for part in [Genesis.Part.bass, .melody, .arpeggio, .texture] {
                let bars = changedBars(a, b, part, bars: 8)
                XCTAssertLessThanOrEqual(bars.count, 1, "\(part)")
                changed += bars.count
            }
            dna = next
        }
        XCTAssertGreaterThan(changed, 10, "evolving does change bars")
        XCTAssertEqual(dna.parts[.bass]?.evolution, 12)

        // Unlocked chords change one bar's chord a step.
        let free = GenesisDNA(seed: 21, bars: 8)
        var evolved = free
        for _ in 0..<6 {
            let next = evolved.evolved()
            let differing = zip(compose(evolved).chords, compose(next).chords).filter { $0.pitchClasses != $1.pitchClasses }
            XCTAssertLessThanOrEqual(differing.count, 1)
            evolved = next
        }
        var capped = free
        for _ in 0..<(Genesis.maximumEvolution + 5) { capped = capped.evolved() }
        XCTAssertEqual(capped.parts[.melody]?.evolution, Genesis.maximumEvolution)
    }

    /// With nothing locked, one evolve step changes one bar of the whole result: the chord of that
    /// bar and every part's notes over it, the same bar in every part.
    func testWithFreeChordsEachEvolveStepChangesOneBarOfTheWholeResult() {
        var changed = 0
        for (seed, bars) in [(1, 8), (21, 8), (77, 16), (300, 4), (9_999, 16)] {
            var dna = GenesisDNA(seed: UInt64(seed), bars: bars, density: .driving)
            for step in 0..<10 {
                let next = dna.evolved()
                let a = compose(dna), b = compose(next)
                var union: Set<Int> = []
                for part in Genesis.Part.allCases {
                    let moved = changedBars(a, b, part, bars: bars)
                    XCTAssertLessThanOrEqual(moved.count, 1, "seed \(seed) step \(step) \(part)")
                    union.formUnion(moved)
                }
                XCTAssertLessThanOrEqual(union.count, 1, "seed \(seed) step \(step): one bar for all parts")
                changed += union.count
                dna = next
            }
        }
        XCTAssertGreaterThan(changed, 25, "evolving does change bars")
    }

    /// A part unlocked after the others evolved, or after they were randomized, takes up their
    /// evolve count, so each later step still changes one bar of the whole result.
    func testAfterALockEachEvolveStepStillChangesOneBarOfTheWholeResult() {
        var changed = 0
        for (seed, bars) in [(21, 8), (77, 16), (300, 4)] {
            var lockEvolveUnlock = GenesisDNA(seed: UInt64(seed), bars: bars, density: .driving).locking(.bass, true)
            for _ in 0..<3 { lockEvolveUnlock = lockEvolveUnlock.evolved() }
            XCTAssertEqual(lockEvolveUnlock.parts[.bass]?.evolution, 0, "a locked part does not evolve")
            lockEvolveUnlock = lockEvolveUnlock.locking(.bass, false)
            XCTAssertEqual(lockEvolveUnlock.parts[.bass]?.evolution, 3, "seed \(seed): it takes up the others' count")

            let evolveLockRandomizeUnlock = GenesisDNA(seed: UInt64(seed), bars: bars, density: .driving).evolved()
                .locking(.melody, true).randomized(entropy: 99).locking(.melody, false)
            XCTAssertEqual(evolveLockRandomizeUnlock.parts[.melody]?.evolution, 0, "seed \(seed): the others started over")

            for start in [lockEvolveUnlock, evolveLockRandomizeUnlock] {
                var dna = start
                for step in 0..<6 {
                    let next = dna.evolved()
                    let a = compose(dna), b = compose(next)
                    var union: Set<Int> = []
                    for part in Genesis.Part.allCases { union.formUnion(changedBars(a, b, part, bars: bars)) }
                    XCTAssertLessThanOrEqual(union.count, 1, "seed \(seed) step \(step): one bar for all parts")
                    changed += union.count
                    dna = next
                }
            }
        }
        XCTAssertGreaterThan(changed, 12, "evolving does change bars")

        // With every part locked there is no shared count, and unlocking one keeps its own.
        var all = GenesisDNA(seed: 5).evolved().evolved()
        for part in Genesis.Part.allCases { all = all.locking(part, true) }
        XCTAssertEqual(all.locking(.texture, false).parts[.texture]?.evolution, 2)
    }

    func testAMorphTakesAGrowingSetOfBarsFromItsTarget() {
        let a = GenesisDNA(seed: 100, bars: 8).locking(.texture, true)
        let b = GenesisDNA(seed: 200, bars: 8)
        let scoreA = compose(a), scoreB = compose(b)
        XCTAssertEqual(compose(a.morphing(towards: b, amount: 0)).parts, scoreA.parts)
        let full = compose(a.morphing(towards: b, amount: 1))
        for part in [Genesis.Part.chords, .bass, .melody, .arpeggio] {
            XCTAssertEqual(full.events(part), scoreB.events(part), "\(part) at 1 is the target")
        }
        XCTAssertEqual(full.events(.texture), scoreA.events(.texture), "a locked part does not morph")

        var previous: Set<Int> = []
        for step in 0...8 {
            let mixed = compose(a.morphing(towards: b, amount: Double(step) / 8))
            let fromTarget = changedBars(scoreA, mixed, .melody, bars: 8)
            XCTAssertTrue(previous.isSubset(of: fromTarget), "step \(step)")
            XCTAssertLessThanOrEqual(fromTarget.count, step)
            previous = fromTarget
        }
        XCTAssertEqual(a.morphing(towards: b, amount: .nan).morph?.amount, 0)
        XCTAssertEqual(a.morphing(towards: b, amount: 3).morph?.amount, 1)
        XCTAssertNil(a.morphing(towards: b, amount: 0.5).randomized(entropy: 1).morph, "randomize starts from a plain DNA")
    }

    /// Every unlocked part is written against the chords that sound in its bar: the target's where
    /// the chords took the bar, its own elsewhere, and its own everywhere while the chords are locked.
    func testAMorphKeepsEveryPartOnTheChordsThatSound() {
        let target = GenesisDNA(seed: 200, bars: 8)
        let targetChords = compose(target).chords
        let chordTones: [Genesis.Part] = [.bass, .arpeggio, .texture]

        let held = GenesisDNA(seed: 100, bars: 8).locking(.chords, true)
        let own = compose(held)
        for amount in [0.25, 0.5, 1.0] {
            let mixed = compose(held.morphing(towards: target, amount: amount))
            XCTAssertEqual(mixed.events(.chords), own.events(.chords), "locked chords stay at \(amount)")
            XCTAssertNotEqual(mixed.events(.melody), own.events(.melody), "the free parts still morph at \(amount)")
            for part in chordTones {
                XCTAssertTrue(onTheChord(mixed, part) { own.chords.indices.contains($0) ? own.chords[$0] : nil }, "\(part) at \(amount)")
            }
        }

        let free = GenesisDNA(seed: 100, bars: 8)
        let morph = free.morphing(towards: target, amount: 0.5)
        guard let blend = morph.morph else { return XCTFail("a morph") }
        let taken = Set(Genesis.morphOrder(morph, blend, bars: 8).prefix(blend.barCount(of: 8)))
        XCTAssertEqual(taken.count, 4)
        let freeChords = compose(free).chords
        let mixed = compose(morph)
        for part in chordTones {
            XCTAssertTrue(onTheChord(mixed, part) { bar in
                let chords = taken.contains(bar) ? targetChords : freeChords
                return chords.indices.contains(bar) ? chords[bar] : nil
            }, "\(part) on the chords of its bar")
        }
    }

    /// A locked part never morphs, so locking during a morph gives the part its own notes back.
    func testLockingDuringAMorphGivesThePartItsOwnNotes() {
        let a = GenesisDNA(seed: 100, bars: 8), b = GenesisDNA(seed: 200, bars: 8)
        let full = a.morphing(towards: b, amount: 1)
        XCTAssertEqual(compose(full).events(.melody), compose(b).events(.melody))
        XCTAssertEqual(compose(full.locking(.melody, true)).events(.melody), compose(a).events(.melody))
        XCTAssertEqual(compose(full.locking(.chords, true)).events(.chords), compose(a).events(.chords))
    }

    func testValuesOutOfRangeAreBroughtIntoIt() {
        let state = GenesisDNA.PartState(seed: .max, evolution: 999)
        XCTAssertEqual(state.seed, Genesis.maximumSeed)
        XCTAssertEqual(state.evolution, Genesis.maximumEvolution)
        XCTAssertEqual(GenesisDNA.PartState(seed: 1, evolution: -3).evolution, 0)
        let harmony = GenesisDNA.Harmony(seed: .max, evolution: -1)
        XCTAssertEqual(harmony.seed, Genesis.maximumSeed)
        XCTAssertEqual(harmony.evolution, 0)
    }

    func testADNAReadsBackAsItselfAndRefusesWhatItCannotHold() throws {
        let dna = GenesisDNA(seed: 7, bars: 6, density: .sparse).locking(.bass, true).evolved()
            .morphing(towards: GenesisDNA(seed: 8), amount: 0.25)
        let data = try JSONEncoder().encode(dna)
        XCTAssertEqual(try JSONDecoder().decode(GenesisDNA.self, from: data), dna)
        XCTAssertEqual(compose(try JSONDecoder().decode(GenesisDNA.self, from: data)), compose(dna))

        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("\"bass\""), "parts are stored by name")

        func decode(_ edit: (inout [String: Any]) -> Void) -> Bool {
            guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
            edit(&object)
            guard let changed = try? JSONSerialization.data(withJSONObject: object) else { return false }
            return (try? JSONDecoder().decode(GenesisDNA.self, from: changed)) != nil
        }
        XCTAssertFalse(decode { $0["version"] = 2 }, "a newer DNA is refused")
        XCTAssertFalse(decode { $0["bars"] = 17 })
        XCTAssertFalse(decode { o in
            var parts = o["parts"] as? [String: Any] ?? [:]
            parts["melody"] = nil
            o["parts"] = parts
        }, "every part is named")
        XCTAssertFalse(decode { o in
            var parts = o["parts"] as? [String: Any] ?? [:]
            parts["melody"] = ["seed": 5_000_000_000, "evolution": 0, "locked": false]
            o["parts"] = parts
        }, "a seed beyond UInt32 is refused")
        XCTAssertTrue(decode { o in
            var parts = o["parts"] as? [String: Any] ?? [:]
            parts["choir"] = ["seed": 1, "evolution": 0, "locked": false]
            o["parts"] = parts
        }, "a part from a newer build is skipped")
        XCTAssertFalse(decode { o in
            var parts = o["parts"] as? [String: Any] ?? [:]
            parts["bass"] = ["seed": 1, "evolution": 0, "locked": true]
            o["parts"] = parts
        }, "a locked part names the chords it keeps")
        XCTAssertFalse(decode { o in
            var parts = o["parts"] as? [String: Any] ?? [:]
            parts["melody"] = ["seed": 1, "evolution": 0, "locked": false, "harmony": ["seed": 2, "evolution": 0]]
            o["parts"] = parts
        }, "a free part follows the chords and names none")
        XCTAssertFalse(decode { o in
            var parts = o["parts"] as? [String: Any] ?? [:]
            parts["chords"] = ["seed": 1, "evolution": 0, "locked": true, "harmony": ["seed": 2, "evolution": 0]]
            o["parts"] = parts
        }, "the chords part is its own harmony")
        XCTAssertFalse(decode { o in
            var parts = o["parts"] as? [String: Any] ?? [:]
            parts["melody"] = ["seed": 1, "evolution": 3, "locked": false]
            o["parts"] = parts
        }, "the free parts share one evolve count")
        XCTAssertTrue(decode { o in
            var parts = o["parts"] as? [String: Any] ?? [:]
            parts["melody"] = ["seed": 1, "evolution": 1, "locked": false]
            o["parts"] = parts
        }, "a free part at the shared count reads")
    }

    func testAcceptingIsCommandsTheDoorTakesOnOneSharedBar() throws {
        var project = Project()
        let keys = TrackID(), bass = TrackID(), audio = TrackID()
        try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.addTrack(id: bass, name: "Bass", kind: .instrument, index: nil).apply(to: &project)
        try Command.addTrack(id: audio, name: "Voice", kind: .audio, index: nil).apply(to: &project)
        let score = compose(GenesisDNA(seed: 4, bars: 4))
        XCTAssertTrue(Genesis.commands(placing: score, on: [.melody: audio], in: project).isEmpty, "notes belong on instrument tracks")
        XCTAssertTrue(Genesis.commands(placing: compose(GenesisDNA(seed: 1), MusicalContext(root: 0, scale: .chromatic)),
                                       on: [.chords: keys], in: project).isEmpty)

        let tracks: [Genesis.Part: TrackID] = [.chords: keys, .texture: keys, .bass: bass]
        let first = Genesis.commands(placing: score, on: tracks, in: project)
        XCTAssertEqual(first.count, 9)
        for command in first { try command.apply(to: &project) }
        let keysTrack = try XCTUnwrap(project.track(keys))
        XCTAssertEqual(keysTrack.clips.map(\.name), ["Genesis Chords", "Genesis Texture"])
        XCTAssertEqual(keysTrack.clips.first?.notes.count, score.events(.chords).count)
        XCTAssertEqual(try XCTUnwrap(project.track(bass)).clips.first?.notes.count, score.events(.bass).count)
        XCTAssertEqual(Set(keysTrack.placements.map(\.start)), [0])

        let second = Genesis.commands(placing: score, on: [.bass: bass, .melody: keys], in: project)
        for command in second { try command.apply(to: &project) }
        let starts = Set([keys, bass].flatMap { project.track($0)?.placements.map(\.start) ?? [] }.filter { $0 > 0 })
        XCTAssertEqual(starts, [4 * MusicalTime.ticksPerBar(project.timeSignature)], "both land on one bar line after the first")
        XCTAssertEqual(try XCTUnwrap(project.track(bass)).clips.map(\.name), ["Genesis Bass", "Genesis Bass 2"])
    }

    /// After a change of time signature the parts start on a bar line of the song's own meter, not
    /// on the first meter's grid.
    func testAcceptedPartsStartOnABarLineOfTheSongsMeter() throws {
        var project = Project()
        let bass = TrackID()
        try Command.addTrack(id: bass, name: "Bass", kind: .instrument, index: nil).apply(to: &project)
        let four = MusicalTime.ticksPerBar(TimeSignature(4, 4)), three = MusicalTime.ticksPerBar(TimeSignature(3, 4))
        try Command.setTimeSignatureChange(at: four, TimeSignature(3, 4)).apply(to: &project)
        let held = ClipID()
        try Command.createClip(track: bass, id: held, name: "Held", length: four + three + 1).apply(to: &project)
        try Command.placeClip(track: bass, id: PlacementID(), clip: held, start: 0).apply(to: &project)

        let score = compose(GenesisDNA(seed: 4, bars: 2), meter: TimeSignature(3, 4))
        for command in Genesis.commands(placing: score, on: [.bass: bass], in: project) { try command.apply(to: &project) }
        let starts = try XCTUnwrap(project.track(bass)).placements.map(\.start).filter { $0 > 0 }
        XCTAssertEqual(starts, [four + 2 * three], "the first 3/4 bar line after the held clip")
        XCTAssertTrue(project.meterMap.isBarLine(four + 2 * three))
    }

    func testAcceptingThroughTheStoreIsOneUndoStep() async throws {
        try await MainActor.run {
            var start = Project()
            let keys = TrackID(), bass = TrackID()
            try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &start)
            try Command.addTrack(id: bass, name: "Bass", kind: .instrument, index: nil).apply(to: &start)
            let store = ProjectStore(project: start)
            let score = Genesis.compose(GenesisDNA(seed: 4, bars: 4), context: MusicalContext(root: 0, scale: .major),
                                        meter: TimeSignature(4, 4))
            try store.perform(Genesis.commands(placing: score, on: [.chords: keys, .bass: bass], in: store.project), title: "Genesis")
            XCTAssertEqual(store.undoStack.count, 1)
            XCTAssertEqual(store.project.track(keys)?.clips.count, 1)
            XCTAssertEqual(store.project.track(bass)?.clips.count, 1)
            store.undo()
            XCTAssertEqual(store.project, start)
        }
    }
}
