import XCTest
@testable import EchoelCore

/// Echoel Layers (`Layers.swift`): the draw is reproducible, pins hold, nothing reaches the song
/// before Add to Arrangement, and Add is one undo step that is all or nothing and survives a save.
final class LayersTests: XCTestCase {
    private let bar = MusicalTime.ticksPerBar(.common)

    /// A song with something on it already: a four-bar clip on a keys track, and one audio file.
    private func song() throws -> (project: Project, file: MediaFile) {
        let file = MediaFile(name: "Rain Loop", path: "Media/rain.wav", frameCount: 96_000, sampleRate: 48_000)
        var project = Project(media: [file])
        let keys = TrackID(), clip = ClipID()
        for command: Command in [
            .addTrack(id: keys, name: "Keys", kind: .instrument, index: nil),
            .createClip(track: keys, id: clip, name: "Chords", length: 4 * bar),
            .addNotes(clip, [Note(pitch: 60, start: 0, length: bar)]),
            .placeClip(track: keys, id: PlacementID(), clip: clip, start: 0),
        ] {
            try command.apply(to: &project)
        }
        return (project, file)
    }

    private func ideaIDs(_ set: LayerSet) -> [String] { set.slots.map(\.idea.id) }

    // MARK: The draw

    func testTheSameSeedAndTheSameStateDrawTheSameIdeas() throws {
        let project = try song().project
        var first = LayerSet(in: project, seed: 42), second = LayerSet(in: project, seed: 42)
        first.setPinned(.motif, true)
        second.setPinned(.motif, true)
        for _ in 0..<12 {
            XCTAssertTrue(first.recombine(in: project))
            XCTAssertTrue(second.recombine(in: project))
            XCTAssertEqual(first, second)
        }
        // The seed is what chooses: across several seeds, the first draw is not always the same.
        let draws = Set((0..<8).map { (seed: UInt64) -> [String] in
            var set = LayerSet(in: project, seed: seed)
            set.recombine(in: project)
            return ideaIDs(set)
        })
        XCTAssertGreaterThan(draws.count, 1)
    }

    func testRecombineMovesTheSeedOnSoTheNextDrawIsANewOne() throws {
        let project = try song().project
        var set = LayerSet(in: project, seed: 7)
        let before = set.seed
        set.recombine(in: project)
        XCTAssertNotEqual(set.seed, before)
    }

    func testPinnedRolesKeepTheirIdeasWhileTheRestIsRecombined() throws {
        let project = try song().project
        var set = LayerSet(in: project, seed: 3)
        set.recombine(in: project)
        set.setPinned(.pulse, true)
        set.setPinned(.motif, true)
        let pulse = set.slot(.pulse)?.idea, motif = set.slot(.motif)?.idea
        for _ in 0..<20 {
            let texture = set.slot(.texture)?.idea
            XCTAssertTrue(set.recombine(in: project))
            XCTAssertEqual(set.slot(.pulse)?.idea, pulse)
            XCTAssertEqual(set.slot(.motif)?.idea, motif)
            // The role that is not pinned gets another idea every time: it offers more than one.
            XCTAssertNotEqual(set.slot(.texture)?.idea, texture)
        }
    }

    func testRecombiningWithEveryRolePinnedChangesNothing() throws {
        let project = try song().project
        var set = LayerSet(in: project, seed: 99)
        set.recombine(in: project)
        for role in LayerRole.allCases { set.setPinned(role, true) }
        let before = set
        XCTAssertFalse(set.recombine(in: project))
        XCTAssertEqual(set, before)
    }

    func testMutingARoleNeverChangesWhatRecombineDraws() throws {
        let project = try song().project
        var heard = LayerSet(in: project, seed: 5), muted = LayerSet(in: project, seed: 5)
        muted.setMuted(.texture, true)
        heard.recombine(in: project)
        muted.recombine(in: project)
        XCTAssertEqual(ideaIDs(heard), ideaIDs(muted))
        XCTAssertEqual(heard.seed, muted.seed)
    }

    func testTheCandidatesKeepOneOrderAndTheSongsFilesJoinTexture() throws {
        let (project, file) = try song()
        for role in LayerRole.allCases {
            let candidates = LayerCatalog.candidates(for: role, in: project)
            XCTAssertEqual(candidates, LayerCatalog.candidates(for: role, in: project))
            let own = candidates.filter { !$0.id.hasPrefix("file.") }
            XCTAssertGreaterThanOrEqual(own.count, 3, role.name)
            XCTAssertEqual(own.map(\.id), own.map(\.id).sorted(), role.name)
            XCTAssertTrue(candidates.allSatisfy { $0.role == role })
        }
        XCTAssertEqual(LayerCatalog.candidates(for: .texture, in: project).last?.source, .audio(file.id))
        XCTAssertFalse(LayerCatalog.candidates(for: .pulse, in: project).contains { $0.source == .audio(file.id) })
        XCTAssertEqual(Set(LayerCatalog.ideas.map(\.id)).count, LayerCatalog.ideas.count)
    }

    func testEveryCatalogIdeaIsTwoBarsOfNotesOnEchoelsOwnSounds() throws {
        let kit = Set(DrumLane.standardKit.map(\.pitch))
        for idea in LayerCatalog.ideas {
            guard case let .notes(device, preset, length, notes) = idea.source else {
                return XCTFail("\(idea.id) is not notes")
            }
            XCTAssertEqual(length, 2 * bar, idea.id)
            XCTAssertFalse(notes.isEmpty, idea.id)
            XCTAssertTrue(InstrumentDevice.builtIn.contains(device), idea.id)
            if let preset { XCTAssertNotNil(InstrumentPreset.named(preset), idea.id) }
            for note in notes {
                XCTAssertTrue((0..<length).contains(note.start), idea.id)
                XCTAssertGreaterThan(note.length, 0, idea.id)
                XCTAssertTrue(Note.pitchRange.contains(note.pitch), idea.id)
                XCTAssertTrue(Note.velocityRange.contains(note.velocity), idea.id)
                if device == .drums { XCTAssertTrue(kit.contains(note.pitch), "\(idea.id) \(note.pitch)") }
            }
        }
    }

    // MARK: Add to Arrangement

    func testAddToArrangementIsOneUndoStepAndOneUndoRestoresTheSong() async throws {
        let (project, file) = try song()
        try await MainActor.run {
            let store = ProjectStore(project: project)
            var set = LayerSet(in: project, seed: 11)
            set.recombine(in: project)
            let commands = try set.commands(in: store.project, atBar: 5, readable: [file.id])
            try store.perform(commands, title: "Add Layers")
            XCTAssertEqual(store.undoStack.count, 1)
            XCTAssertEqual(store.undoTitle, "Add Layers")
            XCTAssertEqual(store.project.tracks.map(\.name), ["Keys", "Pulse", "Motif", "Texture"])
            store.undo()
            XCTAssertEqual(store.project, project)
            XCTAssertFalse(store.canUndo)
        }
    }

    func testTheLayersLandOnTheChosenBarAsTheIdeasNotes() throws {
        var project = try song().project
        let set = LayerSet(in: project, seed: 1)
        for command in try set.commands(in: project, atBar: 5, readable: []) { try command.apply(to: &project) }
        for slot in set.slots {
            let track = try XCTUnwrap(project.tracks.first { $0.name == slot.role.name })
            guard case let .notes(device, preset, length, notes) = slot.idea.source else { return XCTFail("notes") }
            XCTAssertEqual(track.kind, .instrument)
            XCTAssertEqual(track.instrument.device, device)
            if let preset { XCTAssertEqual(track.instrument.preset, preset) }
            XCTAssertEqual(track.placements.map(\.start), [4 * bar])
            let clip = try XCTUnwrap(track.clips.first)
            XCTAssertEqual(clip.name, slot.idea.name)
            XCTAssertEqual(clip.length, length)
            XCTAssertEqual(clip.notes.map { [$0.pitch, $0.velocity, Int($0.start), Int($0.length)] }.sorted { $0.lexicographicallyPrecedes($1) },
                           notes.map { [$0.pitch, $0.velocity, Int($0.start), Int($0.length)] }.sorted { $0.lexicographicallyPrecedes($1) })
        }
    }

    func testMIDIStaysMIDIAndAnAudioFileStaysAnAudioRegion() throws {
        let made = try song()
        var project = made.project
        let file = made.file
        var set = LayerSet(in: project, seed: 1)
        let rain = try XCTUnwrap(LayerCatalog.candidates(for: .texture, in: project).first { $0.source == .audio(file.id) })
        set.choose(rain)
        for command in try set.commands(in: project, atBar: 3, readable: [file.id]) { try command.apply(to: &project) }
        let texture = try XCTUnwrap(project.tracks.first { $0.name == "Texture" })
        XCTAssertEqual(texture.kind, .audio)
        XCTAssertEqual(texture.regions.map(\.media), [file.id])
        XCTAssertEqual(texture.regions.map(\.start), [2 * bar])
        XCTAssertTrue(texture.clips.isEmpty)
        let pulse = try XCTUnwrap(project.tracks.first { $0.name == "Pulse" })
        XCTAssertEqual(pulse.kind, .instrument)
        XCTAssertFalse(pulse.clips.first?.notes.isEmpty ?? true)
    }

    func testAMutedLayerIsNotAddedAndAllMutedIsRefused() throws {
        let project = try song().project
        var set = LayerSet(in: project, seed: 1)
        set.setMuted(.motif, true)
        var added = project
        for command in try set.commands(in: project, atBar: 1, readable: []) { try command.apply(to: &added) }
        XCTAssertEqual(added.tracks.map(\.name), ["Keys", "Pulse", "Texture"])
        set.setMuted(.pulse, true)
        set.setMuted(.texture, true)
        XCTAssertThrowsError(try set.commands(in: project, atBar: 1, readable: [])) { error in
            XCTAssertEqual(error as? LayerRefusal, .nothingAudible)
        }
    }

    func testAMissingAudioFileLeavesTheSongUntouched() async throws {
        let (project, file) = try song()
        var set = LayerSet(in: project, seed: 1)
        let rain = try XCTUnwrap(LayerCatalog.candidates(for: .texture, in: project).first { $0.source == .audio(file.id) })
        set.choose(rain)
        // A file the app could not read is refused before any command exists.
        XCTAssertThrowsError(try set.commands(in: project, atBar: 1, readable: [])) { error in
            XCTAssertEqual(error as? LayerRefusal, .missingMedia("Rain Loop"))
        }
        // A file the song no longer holds as well.
        var without = project
        without.media = []
        XCTAssertThrowsError(try set.commands(in: without, atBar: 1, readable: [file.id]))
        // And if it goes missing between building the commands and performing them, the song
        // refuses the whole step: the Pulse and Motif tracks before it are not left behind.
        let commands = try set.commands(in: project, atBar: 1, readable: [file.id])
        try await MainActor.run {
            let store = ProjectStore(project: without)
            XCTAssertThrowsError(try store.perform(commands, title: "Add Layers"))
            XCTAssertEqual(store.project, without)
            XCTAssertFalse(store.canUndo)
        }
    }

    func testAnAdditionTheSongCannotHoldChangesNothing() async throws {
        var full = Project()
        for index in 0..<Track.limit(for: .instrument) {
            try Command.addTrack(id: TrackID(), name: "Track \(index)", kind: .instrument, index: nil).apply(to: &full)
        }
        // Room for none: the first new track is refused, and with it everything after.
        let set = LayerSet(in: full, seed: 1)
        let commands = try set.commands(in: full, atBar: 1, readable: [])
        try await MainActor.run {
            let store = ProjectStore(project: full)
            XCTAssertThrowsError(try store.perform(commands, title: "Add Layers"))
            XCTAssertEqual(store.project, full)
            XCTAssertFalse(store.canUndo)
        }
    }

    func testABarThatIsNotFourQuartersIsRefusedBeforeAnythingChanges() throws {
        let file = MediaFile(name: "Rain Loop", path: "Media/rain.wav", frameCount: 96_000, sampleRate: 48_000)
        let waltz = Project(timeSignature: TimeSignature(3, 4), media: [file])
        var set = LayerSet(in: waltz, seed: 1)
        XCTAssertThrowsError(try set.commands(in: waltz, atBar: 1, readable: [])) { error in
            XCTAssertEqual(error as? LayerRefusal, .meter(TimeSignature(3, 4)))
        }
        // An audio file has no bars to cross: alone, it goes in.
        set.setMuted(.pulse, true)
        set.setMuted(.motif, true)
        let rain = try XCTUnwrap(LayerCatalog.candidates(for: .texture, in: waltz).last)
        set.choose(rain)
        XCTAssertEqual(try set.commands(in: waltz, atBar: 2, readable: [file.id]).count, 2)
        XCTAssertThrowsError(try set.commands(in: waltz, atBar: 0, readable: [file.id])) { error in
            XCTAssertEqual(error as? LayerRefusal, .barOutOfRange)
        }
    }

    func testAddedLayersComeBackIdenticalAfterSaveAndReopen() async throws {
        let (project, file) = try song()
        try await MainActor.run {
            let store = ProjectStore(project: project)
            var set = LayerSet(in: project, seed: 2024)
            set.recombine(in: project)
            set.setPinned(.pulse, true)
            set.recombine(in: project)
            try store.perform(try set.commands(in: store.project, atBar: 9, readable: [file.id]), title: "Add Layers")
            let reopened = try ProjectCodec.decode(try ProjectCodec.encode(store.project))
            XCTAssertEqual(reopened, store.project)
            // The ideas are the notes now: nothing draws again when the song opens.
            for slot in set.slots {
                guard case let .notes(_, _, _, notes) = slot.idea.source else { continue }
                let track = try XCTUnwrap(reopened.tracks.first { $0.name == slot.role.name })
                XCTAssertEqual(track.clips.first?.notes.count, notes.count, slot.role.name)
            }
        }
    }

    // MARK: Before Add

    func testEverythingBeforeAddLeavesTheSongUntouched() async throws {
        let (project, file) = try song()
        try await MainActor.run {
            let store = ProjectStore(project: project)
            var set = LayerSet(in: store.project, seed: 77)
            set.recombine(in: store.project)
            set.setPinned(.pulse, true)
            set.setMuted(.motif, true)
            set.recombine(in: store.project)
            if let rain = LayerCatalog.candidates(for: .texture, in: store.project).last { set.choose(rain) }
            _ = try set.previewProject(LayerRole.allCases, from: store.project, atBar: 5, readable: [file.id])
            _ = try set.commands(in: store.project, atBar: 5, readable: [file.id])
            // Cancel: the page closes here.
            XCTAssertEqual(store.project, project)
            XCTAssertFalse(store.canUndo)
        }
    }

    func testThePreviewIsTheArrangementsLayersAtTheSongsTempo() throws {
        var project = try song().project
        project.tempo = 96
        let set = LayerSet(in: project, seed: 1)
        let preview = try set.previewProject(LayerRole.allCases, from: project, atBar: 5, readable: [])
        XCTAssertEqual(preview.tempo, 96)
        XCTAssertEqual(preview.timeSignature, .common)
        XCTAssertEqual(preview.tracks.map(\.name), ["Pulse", "Motif", "Texture"])
        var added = project
        for command in try set.commands(in: project, atBar: 5, readable: []) { try command.apply(to: &added) }
        for track in preview.tracks {
            let written = try XCTUnwrap(added.tracks.first { $0.name == track.name })
            XCTAssertEqual(track.instrument, written.instrument, track.name)
            XCTAssertEqual(track.clips.first?.notes.map(\.pitch), written.clips.first?.notes.map(\.pitch), track.name)
            // Twice in a row from its first bar.
            XCTAssertEqual(track.placements.map(\.start), [0, 2 * bar], track.name)
        }
        let alone = try set.previewProject([.motif], from: project, atBar: 5, readable: [])
        XCTAssertEqual(alone.tracks.map(\.name), ["Motif"])
    }

    func testAPreviewHoldsALongTextureFileOnlyAsLongAsTheLayersPlay() throws {
        // Ten minutes of a recording at 44.1 kHz: Listen renders and holds what it plays, so it
        // takes as much of the file as the layers' two passes last, not the whole file.
        let long = MediaFile(name: "Field Recording", path: "Media/field.wav", frameCount: 44_100 * 600,
                             sampleRate: 44_100)
        var project = Project(media: [long])
        project.tempo = 96
        var set = LayerSet(in: project, seed: 1)
        set.choose(try XCTUnwrap(LayerCatalog.candidates(for: .texture, in: project).last))
        let preview = try set.previewProject([.texture], from: project, atBar: 1, readable: [long.id])
        // Two passes of two bars at 96 BPM are 10 s: 441,000 of the file's own frames.
        XCTAssertEqual(preview.tracks.first?.regions.map(\.length), [441_000])
        XCTAssertEqual(preview.tracks.first?.regions.map(\.offset), [0])
        // Add to Arrangement still writes the whole file, a region to edit like any other.
        var added = project
        for command in try set.commands(in: project, atBar: 1, readable: [long.id]) { try command.apply(to: &added) }
        XCTAssertEqual(added.tracks.last?.regions.map(\.length), [44_100 * 600])
        // A file shorter than the layers is heard whole.
        let (short, file) = try song()
        var withShort = LayerSet(in: short, seed: 1)
        withShort.choose(try XCTUnwrap(LayerCatalog.candidates(for: .texture, in: short).last))
        let heard = try withShort.previewProject([.texture], from: short, atBar: 1, readable: [file.id])
        XCTAssertEqual(heard.tracks.first?.regions.map(\.length), [file.frameCount])
    }

    func testTheFirstFreeBarComesAfterTheSong() throws {
        XCTAssertEqual(LayerSet.firstFreeBar(in: Project()), 1)
        XCTAssertEqual(LayerSet.firstFreeBar(in: try song().project), 5)
    }
}
