import Foundation
import XCTest
@testable import EchoelCore

final class GenesisPhraseToneTests: XCTestCase {
    func testListenAndAddKeepNotesTimingBassAndLocksWithOnlyBoundedCutoffChanges() async throws {
        try await MainActor.run {
            var project = Project()
            project.context = MusicalContext(root: 2, scale: .dorian)
            project.timeSignature = TimeSignature(7, 8)
            let store = ProjectStore(project: project)
            let dna = GenesisDNA(seed: 9, bars: 2).locking(.melody, true)
            let sound = GenesisSoundDNA(seed: 31)
                .locking(.chords, layer: 1, true)
                .morphing(towards: GenesisSoundDNA(seed: 91), percent: 62)
            let parts = Set(Genesis.Part.allCases)
            let pure = try Genesis.preview(in: store, dna: dna, parts: parts, sound: sound)
            let lift = try Genesis.preview(in: store, dna: dna, parts: parts, sound: sound, phraseTone: .lift)
            XCTAssertEqual(pure.score, lift.score)
            XCTAssertEqual(pure.auditionStart, lift.auditionStart)
            XCTAssertEqual(pure.isolatedSong.tempoMap, lift.isolatedSong.tempoMap)
            XCTAssertEqual(pure.isolatedSong.meterMap, lift.isolatedSong.meterMap)
            XCTAssertEqual(pure.isolatedSong.tracks.count, 8)
            XCTAssertEqual(lift.isolatedSong.tracks.count, 8)
            XCTAssertEqual(store.project, project, "audition must not touch the live song")

            let cutoff = SynthParameter.cutoff
            let unchanged = ["Genesis Chords Layer 2", "Genesis Melody", "Genesis Melody Layer 2", "Genesis Bass"]
            for (p, l) in zip(pure.isolatedSong.tracks, lift.isolatedSong.tracks) {
                XCTAssertEqual(p.name, l.name)
                XCTAssertEqual(p.mixer, l.mixer)
                XCTAssertEqual(p.placements.map(\.start), l.placements.map(\.start))
                XCTAssertEqual(p.clips.map(\.length), l.clips.map(\.length))
                XCTAssertEqual(p.clips.flatMap(\.notes).map(note), l.clips.flatMap(\.notes).map(note))
                if unchanged.contains(p.name) {
                    XCTAssertEqual(p.instrument, l.instrument)
                } else {
                    XCTAssertEqual(p.instrument.preset, l.instrument.preset)
                    var expected = p.instrument.values
                    expected[cutoff.key.rawValue] = min(try XCTUnwrap(expected[cutoff.key.rawValue]) * 1.35, cutoff.range.upperBound)
                    XCTAssertNotEqual(p.instrument.values[cutoff.key.rawValue], expected[cutoff.key.rawValue])
                    XCTAssertEqual(l.instrument.values, expected)
                }
            }

            try lift.apply(to: store)
            XCTAssertEqual(store.project.tracks.map(\.instrument), lift.isolatedSong.tracks.map(\.instrument))
            XCTAssertEqual(store.project.tracks.map { $0.clips.flatMap(\.notes).map(note) },
                           lift.isolatedSong.tracks.map { $0.clips.flatMap(\.notes).map(note) })
            let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            XCTAssertEqual(reopened.tracks.map(\.instrument), lift.isolatedSong.tracks.map(\.instrument))
            XCTAssertEqual(store.undoStack.count, 1)
            store.undo()
            XCTAssertEqual(store.project, project)
            XCTAssertThrowsError(try Genesis.preview(in: store, dna: dna, parts: parts, phraseTone: .lift))
        }
    }

    func testCutoffSaturatesAndMalformedParametersAreNotReinterpreted() {
        let p = SynthParameter.cutoff
        let key = p.key.rawValue
        let composition = GenesisDNA(seed: 1), sound = GenesisSoundDNA(seed: 1)
        func lift(_ values: [String: Double]) -> [String: Double] {
            Genesis.PhraseTone.lift.parameters(values, part: .chords, layer: 0, composition: composition, sound: sound)
        }
        XCTAssertEqual(lift([key: 17_000, "unused": 0.45]), [key: p.range.upperBound, "unused": 0.45])
        XCTAssertEqual(lift([:]), [:])
        XCTAssertEqual(lift([key: .infinity]), [key: .infinity])
    }

    func testPureRemainsV1AndLiftRoundTripsWithoutAnIncompatibleSilentFallback() throws {
        let request = Genesis.GenerationRequest(dna: GenesisDNA(seed: 4, bars: 4),
            context: MusicalContext(root: 7, scale: .major), meter: .common)
        let sound = GenesisSoundDNA(seed: 8)
        let pure = try GenesisRecipe(request: request, sound: sound, parts: [.chords])
        let lift = try GenesisRecipe(request: request, sound: sound, parts: [.chords], phraseTone: .lift)
        XCTAssertEqual(pure.version, 1)
        XCTAssertEqual(try GenesisRecipe.read(pure.data()).phraseTone, .pure)
        XCTAssertEqual(lift.version, 2)
        XCTAssertEqual(try GenesisRecipe.read(lift.data()), lift)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: lift.data()) as? [String: Any])
        json["version"] = 1
        XCTAssertThrowsError(try GenesisRecipe.read(JSONSerialization.data(withJSONObject: json)))
        json["version"] = 2
        json["phraseToneName"] = nil
        XCTAssertThrowsError(try GenesisRecipe.read(JSONSerialization.data(withJSONObject: json)))
        XCTAssertThrowsError(try GenesisRecipe(request: request, sound: nil, parts: [.chords], phraseTone: .lift))
    }
}

/// Ignore unique editor IDs; compare the actual MIDI data stored and rendered.
private func note(_ note: Note) -> [Tick] {
    [Tick(note.pitch), Tick(note.velocity), note.start, note.length]
}
