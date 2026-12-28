import Foundation
import XCTest
@testable import EchoelCore

final class GenesisRecipeTests: XCTestCase {
    func testSoundLocksAndSeedsAreIndependent() throws {
        let start = GenesisSoundDNA().locking(.bass, true)
        let a = start.randomized(entropy: 42)
        let b = start.randomized(entropy: 43)
        XCTAssertEqual(a, start.randomized(entropy: 42))
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a.tone(for: .bass), start.tone(for: .bass))
        XCTAssertEqual(a.evolved().tone(for: .bass), start.tone(for: .bass))
        XCTAssertEqual(a.morphed(towards: b, amount: 1).tone(for: .bass), start.tone(for: .bass))
        XCTAssertEqual(a.morphed(towards: b, amount: 0), a)
        for part in Genesis.Part.allCases where part != .bass {
            XCTAssertEqual(a.morphed(towards: b, amount: 1).tone(for: part), b.tone(for: part))
            XCTAssertEqual(a.evolved().tone(for: part).preset, a.tone(for: part).preset)
        }
        for tone in Genesis.Part.allCases.map({ a.tone(for: $0) }) {
            for (key, value) in tone.values {
                let parameter = try XCTUnwrap(SynthParameter.builtIn(ParameterKey(rawValue: key)))
                XCTAssertTrue(value.isFinite && parameter.range.contains(value))
            }
        }
    }

    func testRecipeRoundTripAndBounds() throws {
        let dna = GenesisDNA(seed: 2026).locking(.melody, true).evolved()
        let context = MusicalContext(root: 6, scale: .minor)
        let recipe = try GenesisRecipe(dna: dna, sound: GenesisSoundDNA().randomized(entropy: 8),
            context: context, meter: .common, parts: [.chords, .bass, .texture])
        let data = try recipe.encoded()
        let restored = try GenesisRecipe.read(data)
        XCTAssertEqual(restored, recipe)
        XCTAssertEqual(try restored.encoded(), data)
        XCTAssertEqual(Genesis.compose(restored.dna, context: restored.context, meter: restored.meter),
                       Genesis.compose(dna, context: context, meter: .common))
        XCTAssertThrowsError(try GenesisRecipe.read(Data(repeating: 0, count: GenesisRecipe.maximumBytes + 1)))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["version"] = 2
        XCTAssertThrowsError(try GenesisRecipe.read(JSONSerialization.data(withJSONObject: json)))
        json["version"] = 1
        json["parts"] = ["bass", "bass"]
        XCTAssertThrowsError(try GenesisRecipe.read(JSONSerialization.data(withJSONObject: json)))
    }

    func testSoundReachesAuditionAndSavedSongThroughOneUndo() async throws {
        try await MainActor.run {
            let song = Project(context: MusicalContext(root: 6, scale: .minor))
            let store = ProjectStore(project: song)
            let sound = GenesisSoundDNA().randomized(entropy: 11)
            let dna = GenesisDNA(seed: 8, bars: 2)
            let proposal = try Genesis.preview(in: store, dna: dna, parts: [.chords, .bass], sound: sound)
            XCTAssertEqual(store.project, song)
            try proposal.apply(to: store)
            let restored = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            for (index, part) in proposal.parts.enumerated() {
                let tone = sound.tone(for: part)
                XCTAssertEqual(restored.tracks[index].instrument.values, tone.values)
                XCTAssertEqual(restored.tracks[index].instrument.preset, tone.preset)
                XCTAssertEqual(restored.tracks[index].instrument, proposal.isolatedSong.tracks[index].instrument)
                XCTAssertEqual(restored.tracks[index].clips, proposal.isolatedSong.tracks[index].clips)
            }
            store.undo()
            XCTAssertEqual(store.project, song)
        }
    }
}
