import Foundation
import XCTest
@testable import EchoelCore

/// What Siri and Shortcuts may change in the song (PRO-W1 slice 1): ordinary commands, one undo step.
final class ShortcutCommandsTests: XCTestCase {
    func testATempoRequestIsTheTempoCommandAndAnAbsurdOneIsRefused() throws {
        let project = Project()
        XCTAssertEqual(try ShortcutCommands.setTempo(128, in: project), [.setTempo(bpm: 128)])
        XCTAssertThrowsError(try ShortcutCommands.setTempo(5, in: project))
        XCTAssertThrowsError(try ShortcutCommands.setTempo(.nan, in: project))
    }

    func testANewTrackOfEachKindIsNamedAndAddedAsOneUndoStep() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            for choice in ShortcutCommands.TrackChoice.allCases {
                let commands = try ShortcutCommands.addTrack(choice, in: store.project)
                try store.perform(commands, title: "Add \(choice.baseName) Track")
            }
            let tracks = store.project.tracks
            XCTAssertEqual(tracks.map(\.name), ["Instrument 1", "Drums 1", "Audio 1", "Video 1"])
            XCTAssertEqual(tracks.map(\.kind), [.instrument, .instrument, .audio, .video])
            XCTAssertEqual(tracks[1].instrument.device, .drums)
            XCTAssertEqual(store.undoStack.count, 4, "each request is one step")
            XCTAssertEqual(ShortcutCommands.defaultName(for: .audio, in: store.project), "Audio 2")
            store.undo()
            XCTAssertEqual(store.project.tracks.count, 3)
            let named = try ShortcutCommands.addTrack(.audio, name: "  Vox ", in: store.project)
            try store.perform(named, title: "Add Track")
            XCTAssertEqual(store.project.tracks.last?.name, "Vox")
        }
    }

    func testAFullSongRefusesAnotherTrackOfThatKind() throws {
        var project = Project()
        for _ in 0..<Track.limit(for: .video) {
            for command in try ShortcutCommands.addTrack(.video, in: project) { try command.apply(to: &project) }
        }
        XCTAssertThrowsError(try ShortcutCommands.addTrack(.video, in: project))
    }

    func testAKeyRequestChangesOnlyWhatDiffers() throws {
        var project = Project()
        let commands = try ShortcutCommands.setKey(root: 2, scale: .minor, in: project)
        XCTAssertEqual(commands, [.setKeyRoot(2), .setScale(.minor)])
        for command in commands { try command.apply(to: &project) }
        XCTAssertEqual(try ShortcutCommands.setKey(root: 7, scale: .minor, in: project), [.setKeyRoot(7)])
        XCTAssertThrowsError(try ShortcutCommands.setKey(root: 2, scale: .minor, in: project), "already in D minor")
        XCTAssertThrowsError(try ShortcutCommands.setKey(root: 12, scale: .major, in: project))
    }

    func testMuteGoesThroughTheAssistantsMixActionAndTogglesAsOneStep() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            for name in ["Bass", "Bass", "Master"] {
                try store.perform([.addTrack(id: TrackID(), name: name, kind: .instrument, index: nil)], title: "Add")
            }
            // Two tracks share a name and one is called "Master": by name, the first would be ambiguous
            // and the third would be read as the master bus, which refuses mute. The track number is neither.
            XCTAssertThrowsError(try AgentTools.track("Bass", in: store.project))
            let target = store.project.tracks[1].id
            let steps = store.undoStack.count
            let first = try ShortcutCommands.toggleMute(target, in: store.project)
            XCTAssertTrue(first.muted)
            XCTAssertEqual(first.commands, [.setMute(target, true)])
            try store.perform(first.commands, title: "Mute")
            XCTAssertEqual(store.project.tracks.map(\.mixer.isMuted), [false, true, false])
            XCTAssertEqual(store.undoStack.count, steps + 1, "one request is one undo step")
            XCTAssertEqual(store.undoTitle, "Mute")
            let named = store.project.tracks[2].id
            XCTAssertEqual(try ShortcutCommands.toggleMute(named, in: store.project).commands, [.setMute(named, true)])
            let second = try ShortcutCommands.toggleMute(target, in: store.project)
            XCTAssertFalse(second.muted)
            XCTAssertEqual(second.commands, [.setMute(target, false)])
            XCTAssertThrowsError(try ShortcutCommands.toggleMute(TrackID(), in: store.project)) { error in
                XCTAssertEqual(ShortcutCommands.sentence(for: error), "That track is no longer in the open song.")
            }
        }
    }

    func testEveryRefusalReadsAsASentenceNeverAsTheTypesDump() throws {
        var project = Project()
        XCTAssertThrowsError(try Command.setMute(TrackID(), true).apply(to: &project)) { error in
            let line = ShortcutCommands.sentence(for: error)
            XCTAssertEqual(line, (error as? CommandError)?.sentence)
            XCTAssertFalse(line.contains("unknownTrack"), "Siri must not read a Swift case name: \(line)")
        }
        XCTAssertEqual(ShortcutCommands.sentence(for: AgentError.invalid("Pan goes from -1 (left) to 1 (right).")),
                       "Pan goes from -1 (left) to 1 (right).")
        struct Unknown: Error {}
        XCTAssertEqual(ShortcutCommands.sentence(for: Unknown()), "Not done: the song did not take that.")
    }

    func testATrackRequestIsANumberOrPartOfANameAndNoNumberCrashes() throws {
        var project = Project()
        for name in ["Bass", "Drums", "Bass Synth"] {
            try Command.addTrack(id: TrackID(), name: name, kind: .instrument, index: nil).apply(to: &project)
        }
        XCTAssertEqual(ShortcutCommands.tracks(matching: " 2 ", in: project).map(\.name), ["Drums"])
        XCTAssertEqual(ShortcutCommands.tracks(matching: "bass", in: project).map(\.name), ["Bass", "Bass Synth"])
        XCTAssertEqual(ShortcutCommands.tracks(matching: "", in: project).count, 3)
        // Before this moved here, the query computed `number - 1` unguarded: Int.min trapped.
        for edge in ["-9223372036854775808", "9223372036854775807", "0", "-1", "4"] {
            XCTAssertEqual(ShortcutCommands.tracks(matching: edge, in: project), [], edge)
        }
    }

    func testASceneIsNamedByItsNumber() throws {
        var project = Project()
        let first = SceneID(), second = SceneID()
        try Command.addScene(id: first, name: "Verse", index: nil).apply(to: &project)
        try Command.addScene(id: second, name: "Chorus", index: nil).apply(to: &project)
        XCTAssertEqual(try ShortcutCommands.scene(number: 2, in: project), second)
        XCTAssertThrowsError(try ShortcutCommands.scene(number: 3, in: project)) { error in
            XCTAssertEqual((error as? ShortcutCommands.Failure)?.description, "There is no scene 3; the song has 2.")
        }
        XCTAssertThrowsError(try ShortcutCommands.scene(number: 0, in: project))
    }
}
