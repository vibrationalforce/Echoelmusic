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
