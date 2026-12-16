import XCTest
@testable import EchoelCore

/// A Genesis proposal changes nothing until it is applied; applying adds one track per chosen part,
/// each with its sound and the part's notes on one shared bar after the song, as one undo step.
final class GenesisPreviewTests: XCTestCase {
    func testPreviewIsUnchangedAndApplyAddsOneTrackPerPartWithOneUndo() async throws {
        try await MainActor.run {
            var song = Project()
            song.context = MusicalContext(root: 2, scale: .minor)
            let store = ProjectStore(project: song)
            let before = store.project
            let dna = GenesisDNA(seed: 12, bars: 4, density: .balanced)
            let proposal = try Genesis.preview(in: store, dna: dna, parts: [.chords, .bass, .arpeggio])
            XCTAssertEqual(store.project, before, "a preview writes nothing")
            XCTAssertEqual(proposal.parts, [.chords, .bass, .arpeggio])
            XCTAssertEqual(proposal.isolatedSong.tracks.count, 3)
            XCTAssertEqual(proposal.score, Genesis.compose(dna, context: song.context, meter: song.timeSignature))

            try proposal.apply(to: store)
            let added = store.project.tracks
            XCTAssertEqual(added.map(\.name), ["Genesis Chords", "Genesis Bass", "Genesis Arpeggio"])
            XCTAssertEqual(added.map(\.instrument.preset), ["Soft Keys", "Sub Bass", "Pluck"])
            for (track, part) in zip(added, proposal.parts) {
                XCTAssertEqual(track.clips.count, 1)
                XCTAssertEqual(track.clips.first?.notes.map(\.pitch), proposal.score.events(part).map(\.pitch))
                XCTAssertEqual(track.placements.map(\.start), [0])
            }
            XCTAssertEqual(store.project.context, before.context, "the key stays the musician's")
            XCTAssertEqual(store.undoTitle, "Genesis")
            store.undo()
            XCTAssertEqual(store.project, before, "one undo takes all of it back")
        }
    }

    func testASecondResultLandsAfterTheFirstAndAStaleProposalIsRefused() async throws {
        try await MainActor.run {
            var song = Project()
            song.context = MusicalContext(root: 0, scale: .major)
            let store = ProjectStore(project: song)
            let first = try Genesis.preview(in: store, dna: GenesisDNA(seed: 1), parts: [.melody])
            let stale = try Genesis.preview(in: store, dna: GenesisDNA(seed: 2), parts: [.texture])
            try first.apply(to: store)
            XCTAssertEqual(store.undoTitle, "Genesis Melody")
            XCTAssertThrowsError(try stale.apply(to: store), "the song changed since that preview")

            let second = try Genesis.preview(in: store, dna: GenesisDNA(seed: 2), parts: [.melody])
            try second.apply(to: store)
            let bar = MusicalTime.ticksPerBar(song.timeSignature)
            XCTAssertEqual(store.project.tracks.map(\.name), ["Genesis Melody", "Genesis Melody 2"])
            XCTAssertEqual(store.project.tracks.last?.placements.map(\.start), [4 * bar])
        }
    }

    func testASongWithoutAKeyUsesTheShownKeyAndKeepsItsOwn() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            XCTAssertEqual(store.project.context.scale, .chromatic)
            let proposal = try Genesis.preview(in: store, dna: GenesisDNA(seed: 5), parts: [.chords], fallback: .minor)
            XCTAssertFalse(proposal.score.isEmpty)
            let minor = MusicalContext(root: store.project.context.root, scale: .minor)
            for event in proposal.score.events(.chords) { XCTAssertTrue(minor.contains(event.pitch)) }
            try proposal.apply(to: store)
            XCTAssertEqual(store.project.context.scale, .chromatic)
        }
    }

    func testNothingChosenOrNoRoomIsSaidPlainly() async throws {
        try await MainActor.run {
            var song = Project()
            song.context = MusicalContext(root: 0, scale: .major)
            let store = ProjectStore(project: song)
            XCTAssertThrowsError(try Genesis.preview(in: store, dna: GenesisDNA(seed: 1), parts: [])) { error in
                XCTAssertEqual(error as? Genesis.Failure, .noParts)
            }
            var full = song
            for index in 0..<Track.limit(for: .instrument) - 2 {
                try Command.addTrack(id: TrackID(), name: "T\(index)", kind: .instrument, index: nil).apply(to: &full)
            }
            let crowded = ProjectStore(project: full)
            XCTAssertNoThrow(try Genesis.preview(in: crowded, dna: GenesisDNA(seed: 1), parts: [.bass, .melody]))
            XCTAssertThrowsError(try Genesis.preview(in: crowded, dna: GenesisDNA(seed: 1), parts: [.bass, .melody, .texture])) { error in
                XCTAssertEqual(error as? Genesis.Failure, .capacity)
            }
        }
    }
}
