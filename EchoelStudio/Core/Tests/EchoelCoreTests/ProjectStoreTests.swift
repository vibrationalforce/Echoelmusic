import XCTest
@testable import EchoelCore

final class ProjectStoreTests: XCTestCase {
    func testEveryCommandIsOneUndoStepWithItsTitle() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            try store.perform(.setTempo(bpm: 140))
            try store.perform(.renameProject(name: "Night Drive"))
            XCTAssertEqual(store.undoTitle, "Rename Song")
            store.undo()
            XCTAssertEqual(store.project.name, "Untitled")
            XCTAssertEqual(store.project.tempo, 140)
            XCTAssertEqual(store.redoTitle, "Rename Song")
            store.undo()
            XCTAssertEqual(store.project.tempo, Tempo.defaultBPM)
            XCTAssertFalse(store.canUndo)
            store.redo()
            store.redo()
            XCTAssertEqual(store.project.name, "Night Drive")
            XCTAssertFalse(store.canRedo)
        }
    }

    /// A plugin knob goes A → B → A after a take. The button says "Undo Plugin Settings", the unit is
    /// read and nothing changed: Undo took the take away instead.
    func testAnUndoThatNamesNothingNewLeavesTheStepBefore() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            store.undoLimit = 2
            try store.perform(.setTempo(bpm: 140))
            try store.perform(.renameProject(name: "Take 1"))
            XCTAssertFalse(store.undo(promisingNewStep: true) {})
            XCTAssertEqual(store.project.name, "Take 1")
            XCTAssertEqual(store.undoTitle, "Rename Song")
            XCTAssertFalse(store.canRedo)

            // The knob did move: its step goes, also where the full stack stays as long as it was.
            XCTAssertTrue(store.undo(promisingNewStep: true) { try? store.perform(.setTempo(bpm: 90)) })
            XCTAssertEqual(store.project.tempo, 140)
            XCTAssertEqual(store.project.name, "Take 1")
            store.redo()
            XCTAssertEqual(store.project.tempo, 90)

            // Nothing promised: the plain Undo.
            XCTAssertTrue(store.undo(promisingNewStep: false) {})
            XCTAssertEqual(store.project.tempo, 140)
        }
    }

    // `async throws` although nothing is thrown at runtime: the closure passed to the
    // rethrowing `MainActor.run` is INFERRED throwing because `XCTAssertThrowsError(try …)`
    // holds a `try` syntactically inside its body (Linux run #4, Swift 6.2.4, 2026-10-19).
    func testAFailedCommandInAGroupChangesNothing() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let track = TrackID()
            XCTAssertThrowsError(try store.perform([
                .addTrack(id: track, name: "Drums", kind: .instrument, index: nil),
                .setTempo(bpm: 5),
            ], title: "Setup"))
            XCTAssertTrue(store.project.tracks.isEmpty)
            XCTAssertFalse(store.canUndo)
        }
    }

    func testAGroupUndoesInOneStep() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let track = TrackID(), clip = ClipID()
            try store.perform([
                .addTrack(id: track, name: "Drums", kind: .instrument, index: nil),
                .createClip(track: track, id: clip, name: "Beat", length: 3_840),
                .placeClip(track: track, id: PlacementID(), clip: clip, start: 0),
            ], title: "New Drum Track")
            XCTAssertEqual(store.undoStack.count, 1)
            store.undo()
            XCTAssertEqual(store.project, Project())
        }
    }

    func testSavingAnInsertAfterAGroupedEditKeepsItsEarlierSettingsForUndo() async throws {
        try await MainActor.run {
            let store = ProjectStore(), track = TrackID(), a = InsertID(), b = InsertID()
            let component = StandardEffect.harmonizer.component
            try store.perform(.addTrack(id: track, name: "Voice", kind: .audio, index: nil))
            try store.perform(.addInsert(track: track, id: a, plugin: component, index: nil))
            try store.perform(.addMasterInsert(id: b, plugin: component, index: nil))
            func settings(_ byte: UInt8) -> [Command] {
                [.setInsertState(track: track, a, Data([byte])), .setMasterInsertState(b, Data([byte]))]
            }
            try store.absorb(settings(1))
            let before = store.project
            try store.perform(settings(2), title: "Use Song Key")
            let count = store.undoStack.count
            try store.absorb(settings(3))
            XCTAssertEqual(store.undoStack.count, count)
            store.undo()
            XCTAssertEqual(store.project, before)
            store.redo()
            XCTAssertEqual(store.project.track(track)?.inserts.first?.state, Data([3]))
            XCTAssertEqual(store.project.masterInserts.first?.state, Data([3]))
        }
    }

    func testCapturingAnInstrumentAfterAnEditPreservesItsUndoAndRedo() async throws {
        try await MainActor.run {
            let store = ProjectStore(), track = TrackID()
            let component = PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("Mini"),
                                            manufacturer: PluginComponent.code("Acme"), name: "Mini", manufacturerName: "Acme")
            try store.perform(.addTrack(id: track, name: "Keys", kind: .instrument, index: nil))
            try store.perform(.setInstrumentPlugin(track, component))
            try store.absorb([.setPluginState(track, Data([1]))])
            try store.perform([.setPluginState(track, Data([2]))], title: "Instrument Preset")
            let count = store.undoStack.count
            try store.absorb([.setPluginState(track, Data([3]))])
            XCTAssertEqual(store.undoStack.count, count)
            store.undo()
            XCTAssertEqual(store.project.track(track)?.instrument.pluginState, Data([1]))
            try store.absorb([.setPluginState(track, Data([4]))])
            store.redo()
            XCTAssertEqual(store.project.track(track)?.instrument.pluginState, Data([3]))
            store.undo()
            XCTAssertEqual(store.project.track(track)?.instrument.pluginState, Data([4]))
        }
    }


    func testAbsorbedStateIsNoStepKeepsRedoAndSurvivesUndo() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let track = TrackID()
            try store.perform(.addTrack(id: track, name: "Keys", kind: .instrument, index: nil))
            try store.perform(.setTempo(bpm: 140))
            try store.perform(.renameProject(name: "Night"))
            store.undo()
            try store.absorb([.setTrackColor(track, colorIndex: 3)])
            XCTAssertEqual(store.undoStack.count, 2, "no step of its own")
            XCTAssertEqual(store.redoTitle, "Rename Song", "and redo is kept")
            store.redo()
            XCTAssertEqual(store.project.name, "Night")
            XCTAssertEqual(store.project.tracks.first?.colorIndex, 3, "redo keeps the absorbed state")
            store.undo()
            store.undo()
            XCTAssertEqual(store.project.tracks.first?.colorIndex, 3, "so does undo")
            store.undo()
            XCTAssertTrue(store.project.tracks.isEmpty, "a step before the track existed stays as it was")
            XCTAssertThrowsError(try store.absorb([.setTrackColor(TrackID(), colorIndex: 1)]))
        }
    }

    /// A plugin's settings belong to the plugin they were captured from: absorbing them never
    /// writes them into a step where the track held another plugin — Choose Plugin's before on
    /// undo, its after on redo (review 2026-10-23).
    func testAbsorbedPluginSettingsStayWithTheirPlugin() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let track = TrackID()
            let first = PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("Mini"),
                                        manufacturer: PluginComponent.code("Acme"), name: "Mini", manufacturerName: "Acme")
            let second = PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("Maxi"),
                                         manufacturer: PluginComponent.code("Acme"), name: "Maxi", manufacturerName: "Acme")
            let firstSettings = Data([1])
            let secondSettings = Data([2])
            let laterFirstSettings = Data([3])
            try store.perform(.addTrack(id: track, name: "Keys", kind: .instrument, index: nil))
            try store.perform(.setInstrumentPlugin(track, first))
            try store.absorb([.setPluginState(track, firstSettings)])
            try store.perform(.setInstrumentPlugin(track, second))
            try store.absorb([.setPluginState(track, secondSettings)])
            XCTAssertEqual(store.project.tracks.first?.instrument.pluginState, secondSettings)
            store.undo()
            XCTAssertEqual(store.project.tracks.first?.instrument.plugin, first)
            XCTAssertEqual(store.project.tracks.first?.instrument.pluginState, firstSettings,
                           "the first plugin comes back with its own settings")
            try store.absorb([.setPluginState(track, laterFirstSettings)])
            store.redo()
            XCTAssertEqual(store.project.tracks.first?.instrument.plugin, second)
            XCTAssertEqual(store.project.tracks.first?.instrument.pluginState, secondSettings,
                           "and the second with its own on redo")
            store.undo()
            XCTAssertEqual(store.project.tracks.first?.instrument.pluginState, laterFirstSettings)
        }
    }

    func testACommandThatChangesNothingAddsNoStep() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            try store.perform(.setTempo(bpm: Tempo.defaultBPM))
            XCTAssertFalse(store.canUndo)
        }
    }

    func testAFaderDragUndoesInOneStepAndTheNextDragIsItsOwn() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            for db in stride(from: -1.0, through: -12.0, by: -1.0) {
                try store.perform(.setVolume(.master, db: db), coalescingKey: "master.volume")
            }
            store.endGesture()
            try store.perform(.setVolume(.master, db: -3), coalescingKey: "master.volume")
            XCTAssertEqual(store.undoStack.count, 2)
            store.undo()
            XCTAssertEqual(store.project.master.volumeDB, -12)
            store.undo()
            XCTAssertEqual(store.project.master.volumeDB, 0)
        }
    }

    func testANewEditClearsRedo() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            try store.perform(.setTempo(bpm: 100))
            store.undo()
            try store.perform(.setTempo(bpm: 90))
            XCTAssertFalse(store.canRedo)
        }
    }

    func testUndoKeepsAtMostTheLimit() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            store.undoLimit = 3
            for bpm in [100.0, 101, 102, 103, 104] {
                try store.perform(.setTempo(bpm: bpm))
            }
            XCTAssertEqual(store.undoStack.count, 3)
            store.undo(); store.undo(); store.undo()
            XCTAssertEqual(store.project.tempo, 101)
        }
    }

    func testOpeningAProjectClearsHistory() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            try store.perform(.setTempo(bpm: 100))
            let before = store.documentGeneration
            store.open(Project(name: "Other"))
            XCTAssertFalse(store.canUndo)
            XCTAssertEqual(store.project.name, "Other")
            XCTAssertEqual(store.documentGeneration, before + 1, "work started on the old song can tell")
        }
    }

    /// A take is not in the song before it lands. Undo pressed meanwhile took back the good take before
    /// it, and the landing emptied Redo: no step held that one any more.
    func testUndoDuringATakeLeavesTheTakeBeforeIt() async throws {
        try await MainActor.run {
            let store = ProjectStore(), take = MediaID()
            try store.perform(.renameProject(name: "Good take"))
            store.takeBegan(take)
            XCTAssertFalse(store.canUndo)
            XCTAssertNil(store.undoTitle)
            store.undo()
            XCTAssertEqual(store.project.name, "Good take")
            XCTAssertFalse(store.canRedo)
            // An edit made while the take runs is undone as ever, and Undo stops there.
            try store.perform(.setTempo(bpm: 140))
            XCTAssertEqual(store.undoTitle, "Change Tempo")
            store.undo()
            store.undo()
            XCTAssertEqual(store.project.tempo, Tempo.defaultBPM)
            XCTAssertEqual(store.project.name, "Good take")
            // It lands, and from now on Undo reaches it and what was there before.
            try store.perform(.renameProject(name: "Second take"))
            store.takeEnded(take)
            store.undo()
            XCTAssertEqual(store.project.name, "Good take")
            store.undo()
            XCTAssertEqual(store.project.name, "Untitled")
        }
    }

    /// More edits during a take than the history holds: Undo ends where the history does.
    func testUndoOfALongTakeStopsAtTheOldestStepHeld() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            store.undoLimit = 3
            store.takeBegan(MediaID())
            for bpm in 100..<105 { try store.perform(.setTempo(bpm: Double(bpm))) }
            for _ in 0..<3 { store.undo() }
            XCTAssertEqual(store.project.tempo, 101)
            XCTAssertFalse(store.canUndo)
        }
    }

    /// A drag that goes on over Record stays one gesture for the hand, but not one step: what it did
    /// before the take is not undone with what it does during it.
    func testAGestureOpenAtRecordDoesNotReachBehindTheTake() async throws {
        try await MainActor.run {
            let store = ProjectStore(), take = MediaID()
            try store.perform(.setTempo(bpm: 130), coalescingKey: "tempo")
            store.takeBegan(take)
            try store.perform(.setTempo(bpm: 140), coalescingKey: "tempo")
            store.undo()
            XCTAssertEqual(store.project.tempo, 130)
            store.undo()
            XCTAssertEqual(store.project.tempo, 130)
        }
    }

    /// A film and a MIDI take run together. The notes land first and are as safe from the film's
    /// landing as what was in the song before.
    func testATakeThatLandedIsKeptFromTheLandingOfTheNext() async throws {
        try await MainActor.run {
            let store = ProjectStore(), film = MediaID(), notes = MediaID()
            store.takeBegan(film)
            store.takeBegan(notes)
            try store.perform(.renameProject(name: "Notes"))
            store.takeEnded(notes)
            XCTAssertFalse(store.canUndo)
            try store.perform(.setTempo(bpm: 140))
            store.takeEnded(film)
            store.undo()
            store.undo()
            XCTAssertEqual(store.project, Project())
            XCTAssertFalse(store.canUndo)
        }
    }

    /// The oldest steps fall away beyond the limit, and another song brings a history of its own.
    func testTheTakesPlaceInTheHistoryMovesWithIt() async throws {
        try await MainActor.run {
            let store = ProjectStore(), take = MediaID()
            store.undoLimit = 3
            for bpm in [101.0, 102, 103] { try store.perform(.setTempo(bpm: bpm)) }
            store.takeBegan(take)
            for bpm in [104.0, 105] { try store.perform(.setTempo(bpm: bpm)) }
            for _ in 0..<5 { store.undo() }
            XCTAssertEqual(store.project.tempo, 103)
            for bpm in [104.0, 105, 106, 107, 108] { try store.perform(.setTempo(bpm: bpm)) }
            for _ in 0..<9 { store.undo() }
            XCTAssertEqual(store.project.tempo, 105)
            store.open(Project())
            try store.perform(.setTempo(bpm: 90))
            XCTAssertTrue(store.canUndo)
            store.takeEnded(take)
            XCTAssertTrue(store.canUndo)
        }
    }

    /// A song tool removes a track, a sample takes an instrument's place, an effect goes: whoever does it,
    /// what the plugins play goes into the song before them, and Undo brings it back.
    @MainActor
    func testWhatAPluginPlaysIsInTheSongBeforeItLeaves() throws {
        let unit = PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("tone"),
                                   manufacturer: PluginComponent.code("Test"), name: "Tone", manufacturerName: "Test")
        let effect = PluginComponent(type: PluginComponent.code("aufx"), subtype: PluginComponent.code("dely"),
                                     manufacturer: PluginComponent.code("Test"), name: "Echo", manufacturerName: "Test")
        let track = TrackID(), other = TrackID(), insert = InsertID(), onMaster = InsertID()
        let edits: [([Command], ProjectStore.LeavingPlugins)] = [
            ([.removeTrack(track)], .init(instruments: [track], inserts: [insert])),
            ([.setTempo(bpm: 90), .setInstrumentDevice(track, .sampler)], .init(instruments: [track], inserts: [])),
            ([.removeInsert(track: track, insert)], .init(instruments: [], inserts: [insert])),
            ([.removeMasterInsert(onMaster)], .init(instruments: [], inserts: [onMaster])),
        ]
        for (edit, expected) in edits {
            let store = ProjectStore()
            try store.perform([.addTrack(id: track, name: "A", kind: .instrument, index: nil),
                               .addTrack(id: other, name: "B", kind: .instrument, index: nil),
                               .setInstrumentPlugin(track, unit),
                               .addInsert(track: track, id: insert, plugin: effect, index: nil),
                               .addMasterInsert(id: onMaster, plugin: effect, index: nil)], title: "Set up")
            var told: [ProjectStore.LeavingPlugins] = []
            store.beforePluginsLeave = { [unowned store] leaving in
                told.append(leaving)
                let settings: [Command] = [.setPluginState(track, Data([1, 2, 3])), .setInsertState(track: track, insert, Data([4]))]
                do { try store.perform(settings, title: "Plugin Settings") } catch { XCTFail("\(error)") }
            }
            try store.perform(.setTempo(bpm: 100))
            try store.perform(.setInstrumentDevice(other, .drums))
            XCTAssertThrowsError(try store.perform(edit + [.removeTrack(TrackID())], title: "Refused"))
            XCTAssertEqual(told, [], "no plugin left")

            try store.perform(edit, title: "Edit")
            XCTAssertEqual(told, [expected])
            store.undo()
            XCTAssertEqual(store.project.track(track)?.instrument.pluginState, Data([1, 2, 3]))
            XCTAssertEqual(store.project.track(track)?.inserts.first?.state, Data([4]))
            store.undo()
            XCTAssertNil(store.project.track(track)?.instrument.pluginState, "the edit is one step, the settings the one before")
        }
    }
}
