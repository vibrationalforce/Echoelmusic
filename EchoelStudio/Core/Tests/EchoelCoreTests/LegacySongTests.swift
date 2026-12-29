import Foundation
import XCTest
@testable import EchoelCore

/// The two files of the earlier app, in the shape its encoder writes (keys as declared, UUIDs
/// as strings, 480 ticks to the quarter, an empty clip slot as null).
final class LegacySongTests: XCTestCase {
    private let keys = "A1B2C3D4-0000-4000-8000-000000000001"
    private let vox = "A1B2C3D4-0000-4000-8000-000000000002"
    private let bio = "A1B2C3D4-0000-4000-8000-000000000003"
    private let part = "C0000000-0000-4000-8000-000000000001"

    private var timeline: Data {
        Data("""
        {"automation":[],"schemaVersion":1,
         "lanes":[
          {"builtinInstrument":"polySynth","detuneCents":0,"id":"\(keys)","isArmed":false,"isBio":false,"isMuted":false,
           "isSoloed":true,"kind":"midi","level":0.5,"name":"Keys","octaveDouble":0,"pan":-0.25,"transposeSemitones":2},
          {"detuneCents":0,"id":"\(vox)","isArmed":false,"isBio":false,"isMuted":true,"isSoloed":false,"kind":"audio",
           "level":1,"name":"  ","octaveDouble":0,"pan":0,"transposeSemitones":0},
          {"id":"\(bio)","kind":"visual","name":"Light"},
          {"kind":"midi"}
         ],
         "regions":[
          {"clipID":"\(part)","contentOffsetSeconds":0,"contentOffsetTicks":0,"fadeInTicks":0,"fadeOutTicks":0,"gain":1,
           "id":"R0000000-0000-4000-8000-000000000001","laneID":"\(keys)","lengthTicks":1920,"startTick":3840,
           "stretchMode":"clean","transposeSemitones":0,"warpEnabled":false},
          {"clipID":"\(part)","contentOffsetSeconds":0,"contentOffsetTicks":480,"gain":1,
           "id":"R0000000-0000-4000-8000-000000000002","laneID":"\(keys)","lengthTicks":960,"startTick":0,
           "transposeSemitones":-12,"warpEnabled":false},
          {"clipID":"\(part)","id":"R0000000-0000-4000-8000-000000000003","laneID":"\(keys)","lengthTicks":1920,"startTick":7680,
           "contentOffsetTicks":0,"transposeSemitones":0},
          {"broken":true}
         ]}
        """.utf8)
    }

    private var clips: Data {
        Data("""
        [{"automation":[],"colorIndex":0,"composerOwned":false,"id":"\(part)","kind":"midi","name":"Verse",
          "melody":{"notes":[
            {"id":"N1","lengthSteps":4,"lengthTicks":480,"pitch":60,"role":"lead","startStep":0,"startTick":0,"velocity":0.5},
            {"id":"N2","lengthSteps":4,"pitch":64,"role":"lead","startStep":8,"velocity":1},
            {"id":"N3","lengthTicks":240,"pitch":127,"role":"lead","startTick":600,"velocity":0.8},
            {"pitch":"not a number"}]},
          "nativeBPM":0,"schemaVersion":1},
         null,null,null,null,null,null,null]
        """.utf8)
    }

    func testTheSongKeepsItsLanesNotesAndMix() throws {
        let project = try LegacySong.project(timeline: timeline, clips: clips, tempo: 93, name: "Night")
        XCTAssertEqual(project.name, "Night")
        XCTAssertEqual(project.tempo, 93)
        XCTAssertEqual(project.tracks.map(\.name), ["Keys", "Track 2", "Track 4"], "a visual lane is left behind")
        XCTAssertEqual(project.tracks.map(\.kind), [.instrument, .audio, .instrument])
        let keys = project.tracks[0]
        XCTAssertEqual(keys.mixer.volumeDB, 20 * Foundation.log10(0.5), accuracy: 1e-9)
        XCTAssertEqual(keys.mixer.pan, -0.25)
        XCTAssertTrue(keys.mixer.isSoloed)
        XCTAssertTrue(project.tracks[1].mixer.isMuted)
        XCTAssertNoThrow(try project.validate())
    }

    func testRegionsBecomePlacementsAndEachStretchOneClip() throws {
        let keys = try LegacySong.project(timeline: timeline, clips: clips, tempo: 120, name: "N").tracks[0]
        XCTAssertEqual(keys.clips.count, 2, "two regions play the same whole clip; one plays a trimmed stretch")
        XCTAssertEqual(keys.placements.map(\.start).sorted(), [0, 7_680, 15_360], "480 ticks to the quarter become 960")
        let whole = try XCTUnwrap(keys.clips.first { $0.length == 3_840 })
        XCTAssertEqual(whole.name, "Verse")
        // Lane transpose +2; 127 + 2 leaves the keyboard and is dropped; steps stand in for missing ticks.
        XCTAssertEqual(whole.notes.map { "\($0.pitch)@\($0.start)+\($0.length) v\($0.velocity)" },
                       ["62@0+960 v64", "66@1920+960 v127"])
        let trimmed = try XCTUnwrap(keys.clips.first { $0.length == 1_920 })
        XCTAssertEqual(trimmed.notes.map { "\($0.pitch)@\($0.start)" }, ["117@240", "54@960"],
                       "offset 480 old ticks, so the first note falls before it; region −12 and lane +2")
    }

    func testExtremeNumbersInADamagedFileAreLeftOutInsteadOfTrapping() throws {
        let big = Int64.max, small = Int64.min
        let timeline = Data("""
        {"lanes":[{"id":"\(keys)","kind":"midi","name":"Keys","transposeSemitones":\(Int.max)}],
         "regions":[
          {"clipID":"\(part)","laneID":"\(keys)","lengthTicks":\(big),"startTick":0},
          {"clipID":"\(part)","laneID":"\(keys)","lengthTicks":1920,"startTick":\(big)},
          {"clipID":"\(part)","laneID":"\(keys)","lengthTicks":1920,"startTick":0,"contentOffsetTicks":\(big)},
          {"clipID":"\(part)","laneID":"\(keys)","lengthTicks":1920,"startTick":0,"transposeSemitones":\(Int.min)}
         ]}
        """.utf8)
        let clips = Data("""
        [{"id":"\(part)","kind":"midi","name":"Verse","melody":{"notes":[
          {"pitch":60,"startStep":\(big)},
          {"pitch":60,"startTick":\(small)},
          {"pitch":\(Int.max),"startTick":0},
          {"pitch":200,"startTick":0,"lengthTicks":\(big)},
          {"pitch":64,"startTick":0,"lengthSteps":\(big)}]}}]
        """.utf8)
        let project = try LegacySong.project(timeline: timeline, clips: clips, tempo: 120, name: "N")
        let keys = try XCTUnwrap(project.tracks.first)
        XCTAssertEqual(keys.placements.count, 1, "only the region whose numbers fit a song is placed")
        XCTAssertNoThrow(try project.validate())
    }

    /// A region saved before the tick field existed carries its trim-in only in seconds, and the
    /// earlier app plays it from there, held to its sixteenth grid — the right half of a split
    /// must not replay the left half (review 2026-10-23).
    func testATrimInSavedInSecondsOrOffTheGridPlaysWhereTheEarlierAppPlayedIt() throws {
        func notes(offset: String) throws -> [String] {
            let timeline = Data("""
            {"lanes":[{"id":"\(keys)","kind":"midi","name":"Keys"}],
             "regions":[{"clipID":"\(part)","laneID":"\(keys)","lengthTicks":960,"startTick":0,\(offset)}]}
            """.utf8)
            let clips = Data("""
            [{"id":"\(part)","kind":"midi","name":"Verse","melody":{"notes":[
              {"pitch":60,"startTick":0,"lengthTicks":480},
              {"pitch":62,"startTick":480,"lengthTicks":480},
              {"pitch":64,"startTick":960,"lengthTicks":480}]}}]
            """.utf8)
            let project = try LegacySong.project(timeline: timeline, clips: clips, tempo: 120, name: "N")
            let clip = try XCTUnwrap(project.tracks.first?.clips.first)
            return clip.notes.map { "\($0.pitch)@\($0.start)" }
        }
        XCTAssertEqual(try notes(offset: #""contentOffsetSeconds":1,"contentOffsetTicks":0"#), ["64@0"],
                       "one second at 120 BPM is 960 old ticks")
        XCTAssertEqual(try notes(offset: #""contentOffsetSeconds":1"#), ["64@0"], "and without a tick field")
        XCTAssertEqual(try notes(offset: #""contentOffsetTicks":530"#), ["62@0", "64@960"],
                       "530 old ticks play from the sixteenth at 480")
        XCTAssertEqual(try notes(offset: #""contentOffsetSeconds":"damaged","contentOffsetTicks":0"#), ["60@0", "62@960"],
                       "a damaged seconds value drops only itself")
    }

    func testAVelocityFarOutOfRangeIsHeldToTheKeyboardInsteadOfTrapping() throws {
        let timeline = Data("""
        {"lanes":[{"id":"\(keys)","kind":"midi","name":"Keys"}],
         "regions":[{"clipID":"\(part)","laneID":"\(keys)","lengthTicks":1920,"startTick":0}]}
        """.utf8)
        let clips = Data("""
        [{"id":"\(part)","kind":"midi","name":"Verse","melody":{"notes":[
          {"pitch":60,"startTick":0,"lengthTicks":480,"velocity":1e30},
          {"pitch":62,"startTick":480,"lengthTicks":480,"velocity":-1e30}]}}]
        """.utf8)
        let project = try LegacySong.project(timeline: timeline, clips: clips, tempo: 120, name: "N")
        let clip = try XCTUnwrap(project.tracks.first?.clips.first)
        let velocities = clip.notes.sorted { $0.pitch < $1.pitch }.map(\.velocity)
        XCTAssertEqual(velocities, [EchoelCore.Note.velocityRange.upperBound, EchoelCore.Note.velocityRange.lowerBound])
    }

    func testASongWithoutLanesIsNotImported() {
        XCTAssertThrowsError(try LegacySong.project(timeline: Data(#"{"lanes":[],"regions":[]}"#.utf8), clips: Data("[]".utf8),
                                                    tempo: 120, name: "N"))
        XCTAssertThrowsError(try LegacySong.project(timeline: Data("nonsense".utf8), clips: clips, tempo: 120, name: "N"))
    }

    func testUnreadableClipsLeaveTheLanesAndAnOutOfRangeTempoIsClamped() throws {
        let project = try LegacySong.project(timeline: timeline, clips: Data("{".utf8), tempo: .infinity, name: "")
        XCTAssertEqual(project.name, "Imported Song")
        XCTAssertEqual(project.tempo, Tempo.defaultBPM)
        XCTAssertTrue(project.tracks[0].clips.isEmpty)
        XCTAssertEqual(try LegacySong.project(timeline: timeline, clips: clips, tempo: 5, name: "N").tempo, Tempo.range.lowerBound)
    }

    func testTheLibraryReadsEverySavedSongsEnvelope() throws {
        let timelineObject = try JSONSerialization.jsonObject(with: timeline)
        let clipsObject = try JSONSerialization.jsonObject(with: clips)
        let envelope: [String: Any] = [
            "envelopeVersion": 1, "meta": ["name": "Inner"],
            "timebase": ["ppq": 480, "tempoMap": ["entries": [["atTick": 0, "bpm": 101, "curve": "step"]]]],
            "content": ["timeline": timelineObject, "clipSlots": clipsObject, "playerAutomation": []],
        ]
        let session = try JSONSerialization.data(withJSONObject: envelope).base64EncodedString()
        let rows: [Any] = [["name": "Saved", "bpm": 90, "session": session], ["name": "Broken", "session": "AAAA"], 7]
        let songs = LegacySong.library(try JSONSerialization.data(withJSONObject: rows))
        XCTAssertEqual(songs.map(\.name), ["Saved"])
        XCTAssertEqual(songs.first?.tempo, 101, "the envelope's tempo map wins over the row's copy")
        XCTAssertEqual(songs.first?.tracks.first?.clips.count, 2)
        XCTAssertTrue(LegacySong.library(Data("{}".utf8)).isEmpty)

        // One at a time: every row keeps its place, so an index names the same song on every
        // launch, and an unreadable row is nil instead of shifting the ones after it.
        let library = LegacySong.libraryRows(try JSONSerialization.data(withJSONObject: rows))
        XCTAssertEqual(library.count, 3)
        XCTAssertEqual(library.project(at: 0)?.name, "Saved")
        XCTAssertNil(library.project(at: 1))
        XCTAssertNil(library.project(at: 2))
        XCTAssertNil(library.project(at: 3))
        XCTAssertNil(library.project(at: -1))
        XCTAssertEqual(LegacySong.libraryRows(Data("{}".utf8)).count, 0)
    }

    func testEveryPlaceCountsAndTheLibraryFollowsTheOpenSong() throws {
        // The earlier app left an open song without lanes: the place counts, holds no song, and
        // the import leaves it out by its key.
        let empty = Data(#"{"lanes":[],"regions":[]}"#.utf8)
        let broken = LegacySong.libraryRows(try JSONSerialization.data(withJSONObject: [["name": "Broken", "session": "AAAA"]]))
        let none = LegacySong.Songs(timeline: empty, clips: Data("[]".utf8), tempo: 120, library: broken)
        XCTAssertEqual(none.count, 2, "every place counts, the unreadable ones included")
        XCTAssertNil(none.project(at: 0))
        XCTAssertNil(none.project(at: 1))
        XCTAssertNotNil(none.key(at: 0), "an unreadable song still has a key, so it is left out once")
        XCTAssertNotNil(none.key(at: 1))
        XCTAssertEqual(LegacySong.Songs(timeline: nil, clips: Data("[]".utf8), tempo: 120,
                                        library: LegacySong.libraryRows(Data())).count, 0)

        let open = LegacySong.Songs(timeline: timeline, clips: clips, tempo: 97, library: broken)
        XCTAssertEqual(open.project(at: 0)?.name, "Earlier Song")
        XCTAssertEqual(open.project(at: 0)?.tempo, 97, "the open song is made at the tempo it was played at")
        XCTAssertNil(open.project(at: 1), "the library follows the open song")
        XCTAssertNil(open.project(at: 2))
    }

    func testASongsKeyDoesNotDependOnWhereItSits() throws {
        // The import names a song by its key: the earlier app put a newly saved song first, and
        // a place number then named another song (review 2026-10-22).
        let session = Data("not an envelope".utf8).base64EncodedString()
        let first: [String: Any] = ["name": "First", "bpm": 90, "session": session]
        let second: [String: Any] = ["name": "Second", "session": session]
        let before = LegacySong.libraryRows(try JSONSerialization.data(withJSONObject: [first, second]))
        let after = LegacySong.libraryRows(try JSONSerialization.data(
            withJSONObject: [["name": "Newer", "session": session], first, 7, second]))
        XCTAssertEqual(before.key(at: 0), after.key(at: 1))
        XCTAssertEqual(before.key(at: 1), after.key(at: 3))
        XCTAssertNotEqual(before.key(at: 0), before.key(at: 1))
        XCTAssertNil(after.key(at: 2), "a row that is no song has no key")
        XCTAssertNil(before.key(at: 2))
        XCTAssertNil(before.key(at: -1))

        // With and without the open song before them, the library's songs keep their keys.
        let withOpen = LegacySong.Songs(timeline: timeline, clips: clips, tempo: 97, library: before)
        let withoutOpen = LegacySong.Songs(timeline: nil, clips: Data("[]".utf8), tempo: 97, library: before)
        XCTAssertEqual(withOpen.key(at: 1), withoutOpen.key(at: 0))
        XCTAssertEqual(withOpen.key(at: 2), withoutOpen.key(at: 1))
        XCTAssertNil(withOpen.key(at: 3))
        XCTAssertEqual(withOpen.key(at: 0), LegacySong.Songs(timeline: timeline, clips: clips, tempo: 120, library: after).key(at: 0),
                       "the tempo the earlier app was locked to is not part of the song")
        XCTAssertNotEqual(withOpen.key(at: 0), LegacySong.Songs(timeline: timeline, clips: Data("[]".utf8), tempo: 97,
                                                                library: before).key(at: 0))
        XCTAssertNotEqual(withOpen.key(at: 0), withOpen.key(at: 1))

        // The same bytes give the same key on every launch and platform: a fixed value, not a
        // hash seeded per process.
        let fixed = LegacySong.libraryRows(try JSONSerialization.data(withJSONObject: [["name": "A"], ["name": "A", "bpm": 90]]))
        XCTAssertEqual(fixed.key(at: 0), "rc03ecfe62e1c11df")
        XCTAssertEqual(fixed.key(at: 1), "r1ee69e1fda31ec7c")
    }
}

/// The take a row of the earlier app's library holds beside its song, or without one, and the key,
/// scale and tuning every row was saved with.
final class LegacyLibraryTakeTests: XCTestCase {
    private let midi = "A1B2C3D4-0000-4000-8000-000000000001"
    private let audio = "A1B2C3D4-0000-4000-8000-000000000002"
    private let part = "C0000000-0000-4000-8000-000000000001"

    private func event(_ id: Int, _ pitch: Int, start: Int = 480, role: String = "lead", velocity: Double = 0.73) -> [String: Any] {
        ["id": "00000000-0000-4000-8000-0000000000\(10 + id)", "pitch": pitch, "role": role, "startTick": start,
         "lengthTicks": 240, "startStep": start / 120, "lengthSteps": 2, "velocity": velocity]
    }

    /// A session as the earlier app wrote it: its two default lanes, and with `clip` a part of these notes on the MIDI lane.
    private func session(clip notes: [[String: Any]]? = nil, musical: [String: Any]? = nil) throws -> String {
        let lanes: [[String: Any]] = [["id": midi, "kind": "midi", "name": "MIDI 1"], ["id": audio, "kind": "audio", "name": "Audio 1"]]
        var regions: [[String: Any]] = [], slots: [[String: Any]] = []
        if let notes {
            regions = [["clipID": part, "laneID": midi, "lengthTicks": 1_920, "startTick": 0]]
            slots = [["id": part, "kind": "midi", "name": "Part", "melody": ["notes": notes]]]
        }
        let content: [String: Any] = ["timeline": ["lanes": lanes, "regions": regions], "clipSlots": slots]
        var envelope: [String: Any] = ["envelopeVersion": 1, "content": content]
        if let musical { envelope["musical"] = musical }
        return try JSONSerialization.data(withJSONObject: envelope).base64EncodedString()
    }

    private func row(_ name: String, notes: [[String: Any]], bars: [[[String: Any]]]? = nil, session: String? = nil) -> [String: Any] {
        var row: [String: Any] = [
            "schemaVersion": 1, "name": name, "savedAt": 600_000_000, "artist": "", "styleRaw": "Dub Techno",
            "modeRaw": "Studio", "fxCharacterRaw": "Auto", "keyRoot": 2, "scaleRaw": "dorian", "bpm": 112.5, "loopBars": 1,
            "a4Hz": 440, "toneSystemID": "edo12", "patch": ["name": "Archive patch"], "drumSteps": [[Bool]](),
            "drumAccents": [[Bool]](), "notes": notes,
        ]
        if let bars { row["rawTake"] = ["styleRaw": "Dub Techno", "bars": bars] as [String: Any] }
        if let session { row["session"] = session }
        return row
    }

    private func library(_ rows: [[String: Any]]) throws -> LegacySong.Library {
        LegacySong.libraryRows(try JSONSerialization.data(withJSONObject: rows))
    }

    private func notes(_ song: Project?) -> [String] {
        (song?.tracks ?? []).flatMap(\.clips).flatMap(\.notes).map { "\($0.pitch)@\($0.start)" }
    }

    func testASavedTakeKeepsItsOwnNotesWithOrWithoutASong() throws {
        // "Received" has no Session: a take from a file or a partner, or one saved before Sessions existed. "Saved" is
        // such a take saved again: its Session holds the two default lanes and an empty grid.
        let rows = try library([row("Received", notes: [event(0, 71)]), row("Saved", notes: [event(0, 71)], session: session())])
        for (index, name) in ["Received", "Saved"].enumerated() {
            let song = try XCTUnwrap(rows.project(at: index), "\(name) is left out as unreadable")
            XCTAssertEqual(song.name, name)
            XCTAssertEqual(song.tempo, 112.5)
            XCTAssertEqual(notes(song), ["71@960"], name)
            let lead = try XCTUnwrap(song.tracks.first { $0.name == "Lead" })
            XCTAssertFalse(lead.mixer.isMuted, "the take is what the row sounded like")
            XCTAssertEqual(lead.clips.first?.length, 3_840, "one bar, as the earlier app looped it")
            XCTAssertNoThrow(try song.validate())
        }
        XCTAssertEqual(rows.project(at: 1)?.tracks.map(\.name), ["MIDI 1", "Audio 1", "Lead"])
    }

    func testASavedTakeOfSeveralBarsKeepsThemAll() throws {
        let bars = [[event(0, 60, start: 0)], [event(1, 62, start: 0)], [], [event(2, 65, start: 960)]]
        let rows = try library([row("Four Bars", notes: [event(0, 60, start: 0)], bars: bars)])
        let song = try XCTUnwrap(rows.project(at: 0))
        XCTAssertEqual(notes(song), ["60@0", "62@3840", "65@13440"])
        XCTAssertEqual(song.tracks.first?.clips.first?.length, 15_360)
    }

    func testATakeTheSongAlreadyPlaysIsNotAddedToIt() throws {
        // The earlier app wrote the take into a clip of the song, at the level its mixer had.
        let quieter = event(0, 71, velocity: 0.5)
        let rows = try library([row("In The Song", notes: [event(0, 71)], session: session(clip: [quieter, event(1, 40)]))])
        XCTAssertEqual(rows.project(at: 0)?.tracks.map(\.name), ["MIDI 1", "Audio 1"])
        XCTAssertEqual(notes(rows.project(at: 0)).sorted(), ["40@960", "71@960"])
    }

    func testATakeTheSongLacksComesAlongMuted() throws {
        // Over a part of the musician's own the earlier app did not write its take into the song.
        let rows = try library([row("Beside The Song", notes: [event(0, 71)], session: session(clip: [event(1, 40)]))])
        let song = try XCTUnwrap(rows.project(at: 0))
        XCTAssertEqual(song.tracks.map(\.name), ["MIDI 1", "Audio 1", "Lead"])
        XCTAssertEqual(song.tracks.map(\.mixer.isMuted), [false, false, true], "nothing is lost, nothing sounds that did not")
        XCTAssertEqual(notes(song), ["40@960", "71@960"])
    }

    func testATakeIsNamedByItsNotesAndASongKeepsTheKeyItHad() throws {
        // Two takes the earlier app called the same, at the same tempo, are two songs.
        let rows = try library([row("Piece", notes: [event(0, 71)]), row("Piece", notes: [event(0, 72)]),
                                row("Piece", notes: [event(0, 71)]), row("Piece", notes: [])])
        XCTAssertNotEqual(rows.key(at: 0), rows.key(at: 1))
        XCTAssertEqual(rows.key(at: 0), rows.key(at: 2), "the same take saved twice comes over once")
        XCTAssertNil(rows.project(at: 3), "a row without a note holds no song")
        XCTAssertNotNil(rows.key(at: 3))

        // Builds up to 10107 brought songs over under the digest of name, tempo and session. A song that has notes keeps
        // that key and is not brought over again; one they brought over empty gets another and is.
        func before(_ name: String, _ session: String) throws -> String {
            "r" + LegacySong.digest([Data(name.utf8), Data("112.5".utf8), try XCTUnwrap(Data(base64Encoded: session))])
        }
        let full = try session(clip: [event(1, 40)]), empty = try session()
        let songs = try library([row("Song", notes: [event(0, 71)], session: full), row("Shell", notes: [event(0, 71)], session: empty),
                                 row("Nothing", notes: [], session: empty)])
        XCTAssertEqual(songs.key(at: 0), try before("Song", full))
        XCTAssertNotEqual(songs.key(at: 1), try before("Shell", empty))
        XCTAssertEqual(songs.key(at: 2), try before("Nothing", empty))
        XCTAssertEqual((0..<4).map(songs.hadThisKeyBefore), [true, false, true, false], "and no such row")
        XCTAssertEqual((0..<4).map(rows.hadThisKeyBefore), [false, false, false, true])

        // The song the earlier app had open comes first and has always had its key.
        let timeline = Data("{}".utf8), clips = Data("[]".utf8)
        let withOpen = LegacySong.Songs(timeline: timeline, clips: clips, tempo: 120, library: songs)
        XCTAssertEqual((0..<5).map(withOpen.hadThisKeyBefore), [true, true, false, true, false])
        let withoutOpen = LegacySong.Songs(timeline: nil, clips: clips, tempo: 120, library: songs)
        XCTAssertEqual((0..<4).map(withoutOpen.hadThisKeyBefore), [true, false, true, false])
    }

    func testADamagedTakeDropsOnlyWhatIsDamaged() throws {
        var damaged = row("Damaged", notes: [event(0, 71)])
        damaged["notes"] = [event(0, 71), "no note", ["pitch": 60, "startTick": Int64.max, "lengthTicks": 240], ["pitch": 400]] as [Any]
        damaged["rawTake"] = 7
        damaged["keyRoot"] = "D"
        damaged["a4Hz"] = 9_000
        let song = try XCTUnwrap(library([damaged]).project(at: 0))
        XCTAssertEqual(notes(song), ["71@960"])
        XCTAssertEqual(song.context.scale, .dorian)
        XCTAssertEqual(song.context.concertPitch, Project().context.concertPitch)
        // Damage in the take does not cost the song beside it.
        var beside = row("Beside", notes: [], session: try session(clip: [event(1, 40)]))
        beside["notes"] = 7
        beside["rawTake"] = ["bars": 7]
        XCTAssertEqual(notes(try library([beside]).project(at: 0)), ["40@960"])
    }

    func testASavedSongKeepsItsKeyConcertPitchAndToneSystem() throws {
        // The earlier app wrote them into the session's `musical` part and into the row itself.
        let musical: [String: Any] = ["keyRoot": 2, "scaleRaw": "bluesMinor", "styleRaw": "Dub Techno", "modeRaw": "Studio",
                                      "a4Hz": 442.0, "toneSystemID": "maqam-rast"]
        let inner = row("Rast", notes: [], session: try session(clip: [event(1, 40)], musical: musical))
        var outer = row("Rast Too", notes: [event(0, 71)])
        for (key, value) in musical { outer[key] = value }
        for song in try [library([inner]), library([outer])].map({ try XCTUnwrap($0.project(at: 0)) }) {
            XCTAssertEqual(song.context.concertPitch, 442, song.name)
            XCTAssertEqual(song.context.tuning, "maqam-rast", song.name)
            XCTAssertEqual(song.context.root, 2, song.name)
            XCTAssertEqual(song.context.scale, .blues, song.name)
        }
        // The open song kept none of them itself: the app passes what the earlier app was set to.
        let timeline = Data(#"{"lanes":[{"id":"\#(midi)","kind":"midi","name":"Keys"}],"regions":[]}"#.utf8)
        let open = LegacySong.Songs(timeline: timeline, clips: Data("[]".utf8), tempo: 97,
                                    tonality: .init(keyRoot: 9, scale: "pentatonicMinor", concertPitch: 432, toneSystem: "edo19"),
                                    library: LegacySong.libraryRows(Data()))
        let context = try XCTUnwrap(open.project(at: 0)).context
        XCTAssertEqual(context.root, 9)
        XCTAssertEqual(context.scale, .minorPentatonic)
        XCTAssertEqual(context.concertPitch, 432)
        XCTAssertEqual(context.tuning, "edo19")
    }
}
