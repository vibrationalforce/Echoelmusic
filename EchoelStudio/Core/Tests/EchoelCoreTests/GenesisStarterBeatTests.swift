import XCTest
@testable import EchoelCore

final class GenesisStarterBeatTests: XCTestCase {
    func testSeededPrefixAndFixedCommonTimeBackbone() throws {
        let one = try XCTUnwrap(Genesis.starterBeat(seed: 42, bars: 1, density: .driving, meter: .common))
        let four = try XCTUnwrap(Genesis.starterBeat(seed: 42, bars: 4, density: .driving, meter: .common))
        XCTAssertEqual(four, Genesis.starterBeat(seed: 42, bars: 4, density: .driving, meter: .common))
        XCTAssertEqual(one.events, four.events.filter { $0.start < one.length })

        // One kick on 1, another on 3, a seeded kick fill and the two snare backbeats.
        XCTAssertEqual(one.events.filter { $0.pitch == 36 }.map(\.start), [0, 1_440, 1_920])
        XCTAssertEqual(one.events.filter { $0.pitch == 38 }.map(\.start), [960, 2_880])
        XCTAssertEqual(one.events.filter { $0.pitch == 42 }.map(\.start), [0, 480, 1_440, 1_920, 2_400, 3_360])
        let seeds = try (0..<8).map { seed in
            try XCTUnwrap(Genesis.starterBeat(seed: UInt64(seed), bars: 4, density: .driving, meter: .common)).events
        }
        XCTAssertGreaterThan(Set(seeds).count, 1)
    }

    func testExistingChordsAlreadyOfferEditableStacksOfTheActualHarmony() {
        let meter = TimeSignature(7, 8)
        let barTicks = MusicalTime.ticksPerBar(meter)
        let context = MusicalContext(root: 2, scale: .dorian)
        for density in Genesis.Density.allCases {
            let dna = GenesisDNA(seed: 377, bars: 4, density: density)
            let score = Genesis.compose(dna, context: context, meter: meter)
            XCTAssertEqual(score.chords.count, 4)
            let stacks = Dictionary(grouping: score.events(.chords), by: \.start)
            XCTAssertGreaterThanOrEqual(stacks.count, score.chords.count)
            for (start, notes) in stacks {
                let chord = score.chords[Int(start / barTicks)]
                XCTAssertEqual(Set(notes.map { ChordSuggest.pitchClass($0.pitch) }), Set(chord.pitchClasses))
                XCTAssertEqual(Set(notes.map(\.length)).count, 1)
            }
        }
    }

    func testEveryAllowedMeterStaysInBoundedUniqueEditableSteps() throws {
        for denominator in TimeSignature.allowedDenominators.sorted() {
            for numerator in 1...32 {
                for density in Genesis.Density.allCases {
                    let meter = TimeSignature(numerator, denominator)
                    let beat = try XCTUnwrap(Genesis.starterBeat(seed: UInt64.max, bars: Genesis.maximumBars,
                                                                density: density, meter: meter))
                    let stepTicks = MusicalTime.ticksPerBeat(meter) / 2
                    let barTicks = MusicalTime.ticksPerBar(meter)
                    XCTAssertEqual(beat.length, Tick(Genesis.maximumBars) * barTicks)
                    XCTAssertEqual(beat.events.filter { $0.pitch == 36 && $0.start % barTicks == 0 }.count,
                                   Genesis.maximumBars)
                    XCTAssertEqual(Set(beat.events.map { [$0.start, Tick($0.pitch)] }).count, beat.events.count)
                    XCTAssertTrue(beat.events.allSatisfy {
                        [36, 38, 42].contains($0.pitch) && Note.velocityRange.contains($0.velocity)
                            && $0.start >= 0 && $0.start % stepTicks == 0 && $0.length == stepTicks
                            && $0.start + $0.length <= beat.length
                    })
                }
            }
        }
        XCTAssertNil(Genesis.starterBeat(seed: 0, bars: 0, density: .sparse, meter: .common))
        XCTAssertNil(Genesis.starterBeat(seed: 0, bars: Int.max, density: .sparse, meter: .common))
        XCTAssertNil(Genesis.starterBeat(seed: 0, bars: 1, density: .sparse, meter: TimeSignature(4, 0)))
        XCTAssertNil(Genesis.starterBeat(seed: 0, bars: 1, density: .sparse, meter: TimeSignature(33, 4)))
    }

    func testAppendCreatesOrdinaryNotesAndOneUndoWithoutReplacingExistingClip() async throws {
        try await MainActor.run {
            var project = Project()
            let track = TrackID(), keys = TrackID(), existing = ClipID()
            let bar = MusicalTime.ticksPerBar(.common)
            for command in [
                Command.addTrack(id: track, name: "Drums", kind: .instrument, index: nil),
                .setInstrumentDevice(track, .drums),
                .addTrack(id: keys, name: "Keys", kind: .instrument, index: nil),
                .createClip(track: track, id: existing, name: "Genesis Beat", length: bar / 2),
                .placeClip(track: track, id: PlacementID(), clip: existing, start: 0),
            ] {
                try command.apply(to: &project)
            }
            let beat = try XCTUnwrap(Genesis.starterBeat(seed: 91, bars: 2, density: .balanced, meter: .common))
            XCTAssertTrue(Genesis.commands(placing: beat, on: keys, in: project).isEmpty)
            let store = ProjectStore(project: project)
            let edit = Genesis.commands(placing: beat, on: track, in: store.project)
            XCTAssertEqual(edit.count, 3)
            try store.perform(edit, title: "Genesis Beat")
            let drums = try XCTUnwrap(store.project.track(track))
            XCTAssertEqual(drums.placements.map(\.start), [0, bar])
            XCTAssertEqual(drums.clips.first, project.track(track)?.clips.first)
            let clip = try XCTUnwrap(drums.clips.last)
            XCTAssertEqual(clip.length, 2 * bar)
            XCTAssertEqual(clip.name, "Genesis Beat 2")
            XCTAssertEqual(clip.notes.count, beat.events.count)
            let stepTicks = MusicalTime.ticksPerBeat(.common) / 2
            let kick = try XCTUnwrap(StepEditing.hit(in: clip, pitch: 36, step: 0, step: stepTicks))
            XCTAssertEqual(kick.velocity, 110)
            let saved = store.project
            try store.perform([try XCTUnwrap(StepEditing.toggle(in: clip, pitch: 36, step: 0, step: stepTicks))], title: "Edit kick")
            XCTAssertNil(StepEditing.hit(in: try XCTUnwrap(store.project.clip(clip.id)), pitch: 36, step: 0, step: stepTicks))
            store.undo()
            XCTAssertEqual(store.project, saved)
            XCTAssertEqual(store.undoStack.count, 1)
            store.undo()
            XCTAssertEqual(store.project, project)
        }
    }

    func testAppendChecksActualMeterAndRefusesCrossingMeterChange() throws {
        var project = Project()
        let track = TrackID()
        let existing = ClipID()
        let first = MusicalTime.ticksPerBar(.common)
        let secondMeter = TimeSignature(7, 8)
        let second = MusicalTime.ticksPerBar(secondMeter)
        for command in [
            Command.addTrack(id: track, name: "Drums", kind: .instrument, index: nil),
            .setInstrumentDevice(track, .drums),
            .setTimeSignatureChange(at: first, secondMeter),
            .setTimeSignatureChange(at: first + second, .common),
        ] {
            try command.apply(to: &project)
        }
        let beforeChange = try XCTUnwrap(Genesis.starterBeat(seed: 0, bars: 1, density: .sparse, meter: .common))
        XCTAssertFalse(Genesis.commands(placing: beforeChange, on: track, in: project).isEmpty, "ending on a change is allowed")
        let crossing = try XCTUnwrap(Genesis.starterBeat(seed: 0, bars: 2, density: .sparse, meter: .common))
        XCTAssertTrue(Genesis.commands(placing: crossing, on: track, in: project).isEmpty)

        try Command.createClip(track: track, id: existing, name: "Intro", length: first / 2).apply(to: &project)
        try Command.placeClip(track: track, id: PlacementID(), clip: existing, start: 0).apply(to: &project)
        XCTAssertTrue(Genesis.commands(placing: beforeChange, on: track, in: project).isEmpty)
        let odd = try XCTUnwrap(Genesis.starterBeat(seed: 1, bars: 1, density: .driving, meter: secondMeter))
        for command in Genesis.commands(placing: odd, on: track, in: project) {
            try command.apply(to: &project)
        }
        XCTAssertEqual(project.track(track)?.placements.last?.start, first)
        XCTAssertEqual(project.track(track)?.clips.last?.length, second)
    }
}
