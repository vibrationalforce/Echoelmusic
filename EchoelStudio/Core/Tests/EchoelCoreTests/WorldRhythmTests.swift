import XCTest
@testable import EchoelCore

final class WorldRhythmTests: XCTestCase {
    // IDs belong to an insertion and must be fresh. Only the performance should repeat.
    private func performance(_ clip: Clip) -> [[Tick]] {
        clip.notes.map { [$0.start, $0.length, Tick($0.pitch), Tick($0.velocity)] }
    }

    private func rhythm(_ id: String) throws -> WorldRhythm {
        try XCTUnwrap(WorldRhythm.library.first { $0.id == id })
    }

    func testBreakBeatKeepsBackbeatsAndGhostNotesOnAnEightBarClock() throws {
        let item = try rhythm("break-beat")
        XCTAssertEqual(item, WorldRhythm.breakBeat)
        XCTAssertEqual(item.signature, .common)
        let phrase = item.clip(part: .phrase, seed: 33)
        let time = TimeConversion(bpm: 150, sampleRate: WorldKit.sampleRate)
        XCTAssertEqual(time.sample(at: phrase.length), 614_400)
        XCTAssertEqual(performance(phrase), performance(item.clip(part: .phrase, seed: 33)))
        XCTAssertNotEqual(performance(phrase), performance(item.clip(part: .phrase, seed: 34)))
        let straight = item.clip(strength: 0)
        XCTAssertEqual(straight.notes.filter { $0.pitch == 64 }.map(\.start), [0, 1_680, 2_400])
        XCTAssertTrue(straight.notes.allSatisfy { $0.start.isMultiple(of: 240) })
        for seed in UInt64(0)..<16 {
            let groove = item.clip(seed: seed, strength: 1)
            let slap = groove.notes.filter { $0.pitch == 62 }
            XCTAssertEqual(slap.filter { $0.velocity > 80 }.map(\.start), [960, 2_880])
            XCTAssertEqual(slap.filter { $0.velocity < 70 }.count, 3)
            let pickup = try XCTUnwrap(groove.notes.first { $0.pitch == 64 && $0.start > 0 })
            XCTAssertEqual(pickup.start, 1_704)
            for part in [WorldRhythm.Part.variation, .phrase] {
                let clip = item.clip(part: part, seed: seed, strength: 1)
                var ends = [Int: Tick]()
                for note in clip.notes {
                    XCTAssertGreaterThanOrEqual(note.start, ends[note.pitch] ?? 0)
                    ends[note.pitch] = note.start + note.length
                    XCTAssertLessThanOrEqual(note.start + note.length, clip.length)
                }
            }
        }
    }

    func testEveryPartFitsItsCycleAndUsesOnlyTheEightSamplerPads() throws {
        let rhythms = WorldRhythm.library
        XCTAssertEqual(Set(rhythms.map(\.id)).count, rhythms.count)
        XCTAssertEqual(rhythms.first, WorldRhythm.defaultRhythm)
        var pitches = Set<Int>()
        for item in rhythms {
            XCTAssertTrue(item.signature.isValid)
            XCTAssertTrue(item.groups.allSatisfy { $0 > 0 })
            XCTAssertEqual(item.groups.reduce(0, +), item.signature.numerator)
            XCTAssertEqual(item.length, MusicalTime.ticksPerBar(item.signature))
            for part in WorldRhythm.Part.allCases {
                let clip = item.clip(part: part, seed: .max, strength: 1)
                XCTAssertEqual(clip.length, part == .phrase ? 8 * item.length : item.length)
                XCTAssertFalse(clip.notes.isEmpty, item.name)
                XCTAssertEqual(clip.notes.sorted(by: Command.noteOrder), clip.notes)
                XCTAssertEqual(Set(clip.notes.map(\.id)).count, clip.notes.count)
                var ends = [Int: Tick]()
                for note in clip.notes {
                    try Command.validate(note, in: clip)
                    XCTAssertGreaterThanOrEqual(note.start, ends[note.pitch] ?? 0)
                    XCTAssertLessThanOrEqual(note.start + note.length, clip.length)
                    ends[note.pitch] = note.start + note.length
                    pitches.insert(note.pitch)
                }
            }
        }
        XCTAssertEqual(pitches, Set(60...67))
    }

    func testSevenOverFourMeetsOnTheEighthBarWithoutAChangeOfTempoOrMeter() throws {
        let seven = try rhythm("aksak-7")
        XCTAssertEqual(seven.groups, [2, 2, 3])
        XCTAssertEqual(seven.meter, "7/8")
        let clip = seven.clip(part: .phrase)
        XCTAssertEqual(clip.length, MusicalTime.ticksPerBar(.common) * 7)
        var project = Project(tempo: 150)
        let id = TrackID(), audio = MediaID()
        let kit = try WorldKit(samples: Array(repeating: [Float(0.125), 0], count: 8))
        let file = MediaFile(id: audio, name: "Kit", path: WorldKit.path(audio: audio),
                             frameCount: kit.samples.count, sampleRate: WorldKit.sampleRate)
        let commands = try WorldKit.commands(file: file, slices: kit.slices, clip: clip, at: 0,
                                             track: id, body: true, spatial: true, expression: true)
        for command in commands { try command.apply(to: &project) }
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(project))
        let track = try XCTUnwrap(reopened.track(id))
        XCTAssertTrue(WorldKit.isExpressive(track: track, in: reopened))
        XCTAssertEqual(track.clips.first, try WorldKit.padClip(clip, expression: true))
        XCTAssertEqual(reopened.tempo, 150)
        XCTAssertEqual(reopened.clipMeter(clip.id).signature(at: 0), .common)
        XCTAssertEqual(try rhythm("aksak-9").length, 4_320)
        XCTAssertEqual(try rhythm("samai-10").length, 4_800)
    }

    func testGrooveKeepsTheDumAndTekLandmarksWhenOrnamentsChange() throws {
        let baladi = try rhythm("baladi")
        let maqsum = try rhythm("maqsum")
        for part in [WorldRhythm.Part.groove, .variation] {
            for seed in UInt64(0)...12 {
                let a = baladi.clip(part: part, seed: seed, strength: 1)
                let b = maqsum.clip(part: part, seed: seed, strength: 1)
                XCTAssertEqual(a.notes.filter { $0.pitch == 64 }.map(\.start), [0, 480, 1_920])
                XCTAssertEqual(a.notes.filter { $0.pitch == 63 }.map(\.start), [1_440, 2_880])
                XCTAssertEqual(b.notes.filter { $0.pitch == 64 }.map(\.start), [0, 1_920])
                XCTAssertEqual(b.notes.filter { $0.pitch == 63 }.map(\.start), [480, 1_440, 2_880])
            }
        }
    }

    func testVariationIsReproducibleAndStrengthHasAFiniteStraightFallback() {
        let item = WorldRhythm.defaultRhythm
        let first = item.clip(part: .variation, seed: .max)
        let second = item.clip(part: .variation, seed: .max)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertTrue(Set(first.notes.map(\.id)).isDisjoint(with: second.notes.map(\.id)))
        XCTAssertEqual(performance(first), performance(second))
        XCTAssertNotEqual(performance(first), performance(item.clip(part: .variation, seed: 1)))
        let dry = item.clip(strength: 0)
        for value in [Double.nan, .infinity, -.infinity, -1, 0] {
            XCTAssertEqual(performance(item.clip(part: .variation, seed: 47, strength: value)), performance(dry))
        }
        XCTAssertEqual(performance(item.clip(strength: 1)), performance(item.clip(strength: 5)))
    }

    func testEveryArrangementHasAPickupAResponseAndARealStop() {
        for item in WorldRhythm.library {
            let groove = item.clip(strength: 0)
            let intro = item.clip(part: .intro, strength: 0)
            let fill = item.clip(part: .fill, strength: 0)
            let breakdown = item.clip(part: .breakdown, strength: 0)
            let ending = item.clip(part: .ending, strength: 0)
            XCTAssertNotEqual(performance(intro), performance(groove), item.name)
            XCTAssertNotEqual(performance(fill), performance(groove), item.name)
            XCTAssertNotEqual(performance(breakdown), performance(groove), item.name)
            XCTAssertLessThan(ending.notes.last?.start ?? item.length, item.length - MusicalTime.ticksPerQuarter / 2)
            let phrase = item.clip(part: .phrase, strength: 0)
            let starts = Set(phrase.notes.map { Int($0.start / item.length) })
            XCTAssertEqual(starts, Set(0..<8), item.name)
        }
    }
}
