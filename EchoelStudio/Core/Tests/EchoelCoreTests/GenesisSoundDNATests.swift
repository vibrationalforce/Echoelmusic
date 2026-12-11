import Foundation
import XCTest
@testable import EchoelCore

final class GenesisSoundDNATests: XCTestCase {
    func testIndependentLayerLocksAndMorphEndpoints() throws {
        let a = GenesisSoundDNA(seed: 123)
        let b = GenesisSoundDNA(seed: 456)
        XCTAssertEqual(Genesis.Part.allCases.map(GenesisSoundDNA.layerCount).reduce(0, +), 8)
        let held = a.locking(.chords, layer: 1, true)
        let expected = held.timbre(for: .chords, layer: 1)
        XCTAssertEqual(held.randomized(entropy: 3).timbre(for: .chords, layer: 1), expected)
        XCTAssertEqual(held.evolved().timbre(for: .chords, layer: 1), expected)
        XCTAssertEqual(held.morphing(towards: b, percent: 100).timbre(for: .chords, layer: 1), expected)
        XCTAssertNotEqual(held.randomized(entropy: 3).timbre(for: .chords, layer: 0), held.timbre(for: .chords, layer: 0))
        XCTAssertEqual(a.morphing(towards: b, percent: 0).timbre(for: .bass, layer: 0), a.timbre(for: .bass, layer: 0))
        XCTAssertEqual(a.morphing(towards: b, percent: 100).timbre(for: .bass, layer: 0), b.timbre(for: .bass, layer: 0))
        let x = try XCTUnwrap(a.timbre(for: .bass, layer: 0)), y = try XCTUnwrap(b.timbre(for: .bass, layer: 0))
        let halfway = try XCTUnwrap(a.morphing(towards: b, percent: 50).timbre(for: .bass, layer: 0))
        XCTAssertEqual(halfway.brightness, (x.brightness + y.brightness) / 2, accuracy: 1e-12)
        XCTAssertNil(a.timbre(for: .bass, layer: 1))
        let evolved = (0..<200).reduce(a) { value, _ in value.evolved() }
        XCTAssertEqual(evolved.state(for: .bass, layer: 0)?.evolution, Genesis.maximumEvolution)
    }

    func testReopenedRecipeCanAdjustItsOriginalSoundMorphTarget() throws {
        let base = GenesisSoundDNA(seed: 123).locking(.chords, layer: 1, true)
        let target = GenesisSoundDNA(seed: 456).evolved()
        let request = Genesis.GenerationRequest(dna: GenesisDNA(seed: 9, bars: 2),
            context: MusicalContext(root: 0, scale: .major), meter: TimeSignature(4, 4))
        let original = base.morphing(towards: target, percent: 37)
        let recipe = try GenesisRecipe(request: request, sound: original, parts: [.chords, .bass])
        let data = try recipe.data()
        // Read both the current writer's output and the earlier layered v1 representation.
        var legacyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var legacySound = try XCTUnwrap(legacyJSON["sound"] as? [String: Any])
        legacySound["version"] = 1
        legacyJSON["sound"] = legacySound
        let legacyData = try JSONSerialization.data(withJSONObject: legacyJSON)
        for bytes in [data, legacyData] {
            let sound = try XCTUnwrap(GenesisRecipe.read(bytes).sound)
            XCTAssertTrue(sound.hasMorphTarget)
            XCTAssertEqual(sound.morphPercent, 37)
            for amount in 0...100 {
                let adjusted = sound.withMorphPercent(amount)
                XCTAssertEqual(adjusted, base.morphing(towards: target, percent: amount))
                XCTAssertEqual(adjusted.timbre(for: .chords, layer: 1), base.timbre(for: .chords, layer: 1))
            }
            XCTAssertEqual(sound.withMorphPercent(-1), sound.withMorphPercent(0))
            XCTAssertEqual(sound.withMorphPercent(101), sound.withMorphPercent(100))
            XCTAssertEqual(sound.withMorphPercent(100).timbre(for: .bass, layer: 0), target.timbre(for: .bass, layer: 0))
            let zero = try GenesisRecipe(request: request, sound: sound.withMorphPercent(0), parts: [.chords, .bass])
            let reopened = try XCTUnwrap(GenesisRecipe.read(zero.data()).sound)
            XCTAssertTrue(reopened.hasMorphTarget)
            XCTAssertEqual(reopened.withMorphPercent(37), original)
            XCTAssertFalse(reopened.withoutMorph.hasMorphTarget)
            XCTAssertFalse(reopened.randomized(entropy: 8).hasMorphTarget)
        }
        XCTAssertFalse(base.hasMorphTarget)
        XCTAssertEqual(base.withMorphPercent(100), base)
    }

    func testRecipeRoundTripAndRejection() throws {
        let request = Genesis.GenerationRequest(dna: GenesisDNA(seed: 8, bars: 2), context: MusicalContext(root: 2, scale: .minor), meter: TimeSignature(3, 4))
        let sound = GenesisSoundDNA(seed: 1).locking(.chords, layer: 1, true).evolved().morphing(towards: GenesisSoundDNA(seed: 2), percent: 75)
        let recipe = try GenesisRecipe(request: request, sound: sound, parts: [.chords, .bass], mapping: .motionXY)
        let data = try recipe.data()
        let decoded = try GenesisRecipe.read(data)
        XCTAssertEqual(decoded, recipe)
        XCTAssertEqual(try decoded.data(), data)
        XCTAssertEqual(Genesis.compose(decoded.dna, context: decoded.context, meter: decoded.meter),
                       Genesis.compose(request.dna, context: request.context, meter: request.meter))
        XCTAssertFalse(decoded.matches(Genesis.GenerationRequest(dna: request.dna, context: request.context, meter: TimeSignature(4, 4))))
        XCTAssertThrowsError(try GenesisRecipe.read(Data(repeating: 0, count: GenesisRecipe.maximumBytes + 1)))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["version"] = 999
        XCTAssertThrowsError(try GenesisRecipe.read(JSONSerialization.data(withJSONObject: json)))
        json["version"] = GenesisRecipe.currentVersion
        json["mappingName"] = "Unknown"
        XCTAssertThrowsError(try GenesisRecipe.read(JSONSerialization.data(withJSONObject: json)))
    }

    func testRecipeRejectsMalformedCompositionMorphTarget() throws {
        let dna = GenesisDNA(seed: 7).morphing(towards: GenesisDNA(seed: 8), amount: 1)
        let request = Genesis.GenerationRequest(dna: dna,
            context: MusicalContext(root: 0, scale: .major), meter: TimeSignature(4, 4))
        let recipe = try GenesisRecipe(request: request, sound: GenesisSoundDNA(seed: 1), parts: [.chords, .melody])
        let data = try recipe.data()
        XCTAssertEqual(try GenesisRecipe.read(data), recipe)
        let base = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        func edited(_ mutate: (inout [String: Any]) -> Void, amount: Double = 1) throws -> Data {
            var root = base
            var composition = try XCTUnwrap(root["dna"] as? [String: Any])
            var morph = try XCTUnwrap(composition["morph"] as? [String: Any])
            var target = try XCTUnwrap(morph["target"] as? [String: Any])
            mutate(&target)
            morph["target"] = target
            morph["amount"] = amount
            composition["morph"] = morph
            root["dna"] = composition
            return try JSONSerialization.data(withJSONObject: root)
        }
        let harmony = ["seed": 4, "evolution": 0]
        XCTAssertThrowsError(try GenesisRecipe.read(edited { $0.removeAll() }))
        XCTAssertThrowsError(try GenesisRecipe.read(edited { $0["melody"] = nil }))
        XCTAssertThrowsError(try GenesisRecipe.read(edited {
            $0["bass"] = ["seed": 1, "evolution": 0, "locked": true]
        }))
        XCTAssertThrowsError(try GenesisRecipe.read(edited {
            $0["melody"] = ["seed": 1, "evolution": 0, "locked": false, "harmony": harmony]
        }))
        XCTAssertThrowsError(try GenesisRecipe.read(edited {
            $0["chords"] = ["seed": 1, "evolution": 0, "locked": true, "harmony": harmony]
        }))
        let locked = try GenesisRecipe.read(edited {
            $0["bass"] = ["seed": 1, "evolution": 0, "locked": true, "harmony": harmony]
        })
        XCTAssertEqual(locked.dna.morph?.target[.bass]?.locked, true)
        XCTAssertEqual(try GenesisRecipe.read(edited {
            $0["choir"] = ["seed": 1, "evolution": 0, "locked": false]
        }), recipe)
        XCTAssertThrowsError(try GenesisRecipe.read(edited {
            $0["melody"] = ["seed": UInt64(UInt32.max) + 1, "evolution": 0, "locked": false]
        }))
        XCTAssertThrowsError(try GenesisRecipe.read(edited({ _ in }, amount: 1.01)))
    }

    func testEightLayersUseCanonicalParametersRoutingCodecAndUndo() async throws {
        try await MainActor.run {
            var song = Project()
            song.context = MusicalContext(root: 0, scale: .major)
            let store = ProjectStore(project: song)
            let dna = GenesisDNA(seed: 9, bars: 2)
            let sound = GenesisSoundDNA(seed: 31)
            let proposal = try Genesis.preview(in: store, dna: dna, parts: Set(Genesis.Part.allCases), sound: sound, mapping: .motionXY)
            XCTAssertEqual(store.project, song)
            XCTAssertEqual(proposal.layerCount, 8)
            XCTAssertEqual(proposal.isolatedSong.tracks.count, 8)
            XCTAssertTrue(proposal.isolatedSong.modRoutes.isEmpty, "isolated audition never starts sensors")
            try proposal.apply(to: store)
            let result = store.project
            XCTAssertEqual(result.tracks.count, 8)
            XCTAssertEqual(result.modRoutes.count, 10)
            XCTAssertEqual(Set(result.tracks.flatMap(\.placements).map(\.start)), [0])
            for track in result.tracks {
                XCTAssertEqual(track.instrument.device, .synth)
                XCTAssertFalse(track.clips.first?.notes.isEmpty ?? true)
                XCTAssertFalse(track.instrument.values.isEmpty)
            }
            let reopened = try ProjectCodec.decode(ProjectCodec.encode(result))
            XCTAssertEqual(reopened, result)
            let midi = try MIDIFileImport.read(MIDIFile.data(for: reopened))
            XCTAssertEqual(midi.tracks.count, 8)
            XCTAssertTrue(midi.tracks.allSatisfy { !$0.notes.isEmpty })
            XCTAssertEqual(store.undoStack.count, 1)
            store.undo()
            XCTAssertEqual(store.project, song)
        }
    }

    func testLayeredVersionOneRecipeMigrationPreservesSoundAndSong() async throws {
        try await MainActor.run {
            let keys: [(Genesis.Part, Int)] = [
                (.chords, 0), (.chords, 1), (.bass, 0), (.melody, 0),
                (.melody, 1), (.arpeggio, 0), (.texture, 0), (.texture, 1)
            ]
            // Independent v1 fixture, not produced by the current encoder.
            var states: [String: [String: Any]] = [:]
            var target: [String: [String: Any]] = [:]
            for (i, layer) in keys.enumerated() {
                let key = "\(layer.0.rawValue).\(layer.1)"
                states[key] = ["seed": i == 7 ? UInt64(UInt32.max) : UInt64(i * 7919),
                               "evolution": i * 9, "locked": i % 2 == 0]
                target[key] = ["seed": UInt64(UInt32.max) - UInt64(i * 1619),
                               "evolution": 64 - i, "locked": false]
            }
            let fixture: [String: Any] = ["version": 1, "states": states,
                                          "target": target, "morphPercent": 75]
            var song = Project()
            song.context = MusicalContext(root: 0, scale: .major)
            let store = ProjectStore(project: song)
            let request = Genesis.request(in: song, dna: GenesisDNA(seed: 9, bars: 2))
            let parts = Set(Genesis.Part.allCases)
            let plain = try GenesisRecipe(request: request, sound: nil, parts: parts, mapping: .motionXY)
            let plainData = try plain.data()
            XCTAssertNil(try GenesisRecipe.read(plainData).sound)
            var outer = try XCTUnwrap(JSONSerialization.jsonObject(with: plainData) as? [String: Any])
            func read(_ sound: [String: Any]) throws -> GenesisRecipe {
                var document = outer
                document["sound"] = sound
                return try GenesisRecipe.read(JSONSerialization.data(withJSONObject: document))
            }
            let legacy = try read(fixture)
            let sound = try XCTUnwrap(legacy.sound)
            // Reference values from the original v1 implementation, in fixture key order.
            let expected: [(UInt64, UInt64, UInt64, UInt64)] = [
                (4603108965045339959, 4604977664430189258, 4602756888943150849, 9325),
                (4606606798263022714, 4601608793708311249, 4601494815871060776, 5716),
                (4600511330755562670, 4590786338199289818, 4604012685386104101, 2593),
                (4603164013072333128, 4601083182294127814, 4603420490932593292, 5704),
                (4596564186155861702, 4595905467776495532, 4605813894319645526, 2188),
                (4602948654515418474, 4604703872329396678, 4604240407798582338, 8915),
                (4599715522053241062, 4574638097880080669, 4604016668347515076, 8297),
                (4598854078793148779, 4604172531322932870, 4598912268725558871, 2000)
            ]
            for (i, layer) in keys.enumerated() {
                let actual = try XCTUnwrap(sound.timbre(for: layer.0, layer: layer.1))
                XCTAssertEqual(actual.brightness.bitPattern, expected[i].0)
                XCTAssertEqual(actual.character.bitPattern, expected[i].1)
                XCTAssertEqual(actual.resonance.bitPattern, expected[i].2)
                XCTAssertEqual(actual.textureSeed, expected[i].3)
            }
            let data = try legacy.data()
            outer = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let nested = try XCTUnwrap(outer["sound"] as? [String: Any])
            XCTAssertEqual(outer["version"] as? Int, 1)
            XCTAssertEqual(nested["version"] as? Int, 2)
            let reopened = try GenesisRecipe.read(data)
            XCTAssertEqual(reopened, legacy)

            var mixed = fixture
            mixed["tones"] = [String: Any]()
            XCTAssertThrowsError(try read(mixed)) {
                XCTAssertEqual($0 as? GenesisSoundDNA.FormatFailure, .mixed)
            }
            XCTAssertThrowsError(try read(["version": 1, "tones": [String: Any]()])) {
                XCTAssertEqual($0 as? GenesisSoundDNA.FormatFailure, .legacyTones)
            }
            var unknown = fixture
            unknown["version"] = 3
            XCTAssertThrowsError(try read(unknown)) {
                XCTAssertEqual($0 as? GenesisSoundDNA.FormatFailure, .unsupported)
            }
            XCTAssertEqual(store.project, song)

            let before = try Genesis.preview(in: store, dna: legacy.dna, parts: Set(legacy.parts),
                                             sound: legacy.sound, mapping: legacy.mapping)
            let after = try Genesis.preview(in: store, dna: reopened.dna, parts: Set(reopened.parts),
                                            sound: reopened.sound, mapping: reopened.mapping)
            XCTAssertEqual(before.score, after.score)
            XCTAssertEqual(before.isolatedSong.tracks.count, 8)
            XCTAssertEqual(after.isolatedSong.tracks.count, 8)
            for (a, b) in zip(before.isolatedSong.tracks, after.isolatedSong.tracks) {
                XCTAssertEqual(a.name, b.name)
                XCTAssertEqual(a.instrument.values, b.instrument.values)
                XCTAssertEqual(a.placements.map(\.start), b.placements.map(\.start))
            }
            try after.apply(to: store)
            XCTAssertEqual(store.project.tracks.count, 8)
            XCTAssertEqual(store.project.modRoutes.count, 10)
            XCTAssertEqual(store.project.tracks.map { $0.instrument.values },
                           after.isolatedSong.tracks.map { $0.instrument.values })
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(store.project)), store.project)
            XCTAssertEqual(store.undoStack.count, 1)
            store.undo()
            XCTAssertEqual(store.project, song)
        }
    }

    func testLayerCapacityIsRefusedWithoutPartialEdit() async throws {
        try await MainActor.run {
            var song = Project()
            song.context = MusicalContext(root: 0, scale: .major)
            for i in 0..<(Track.limit(for: .instrument) - 7) {
                try Command.addTrack(id: TrackID(), name: "Existing \(i)", kind: .instrument, index: nil).apply(to: &song)
            }
            let store = ProjectStore(project: song)
            XCTAssertThrowsError(try Genesis.preview(in: store, dna: GenesisDNA(seed: 1), parts: Set(Genesis.Part.allCases), sound: GenesisSoundDNA(seed: 2)))
            XCTAssertEqual(store.project, song)
            XCTAssertTrue(store.undoStack.isEmpty)
        }
    }
}
