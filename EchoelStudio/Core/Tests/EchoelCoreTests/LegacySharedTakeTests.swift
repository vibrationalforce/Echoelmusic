import Foundation
import XCTest
@testable import EchoelCore

final class LegacySharedTakeTests: XCTestCase {
    // Byte output of v10.79.515 Project.sharedDocumentData, release 7aa0b1ed878086d24772c2d9bb87f2389ee20217.
    // The original writer was compiled independently with its Note and SynthPatch models.
    private let document = #"""
{
  "a4Hz" : 442,
  "artist" : "Synthetic artist",
  "bpm" : 112.5,
  "drumAccents" : [
    [
      true,
      false,
      false,
      false
    ]
  ],
  "drumSteps" : [
    [
      true,
      false,
      true,
      false
    ]
  ],
  "fxCharacterRaw" : "Auto",
  "id" : "00000000-0000-4000-8000-000000000010",
  "keyRoot" : 2,
  "loopBars" : 2,
  "modeRaw" : "Studio",
  "moodFields" : {
    "energy" : 0.3
  },
  "name" : "Historical reference",
  "notes" : [
    {
      "id" : "00000000-0000-4000-8000-000000000001",
      "lengthSteps" : 3,
      "lengthTicks" : 257,
      "pitch" : 71,
      "role" : "lead",
      "startStep" : 1,
      "startTick" : 123,
      "velocity" : 0.73
    },
    {
      "id" : "00000000-0000-4000-8000-000000000002",
      "lengthSteps" : 5,
      "lengthTicks" : 481,
      "mpe" : {
        "slide" : 0.7
      },
      "pitch" : 42,
      "role" : "bass",
      "startStep" : 16,
      "startTick" : 1921,
      "velocity" : 0.51
    },
    {
      "id" : "00000000-0000-4000-8000-000000000003",
      "lengthSteps" : 4,
      "lengthTicks" : 479,
      "pitch" : 59,
      "role" : "harmony",
      "startStep" : 0,
      "startTick" : 0,
      "velocity" : 1
    },
    {
      "id" : "00000000-0000-4000-8000-000000000004",
      "lengthSteps" : 1,
      "lengthTicks" : 120,
      "pitch" : 74,
      "role" : "lead",
      "startStep" : 4,
      "startTick" : 480,
      "velocity" : 0
    }
  ],
  "patch" : {
    "attack" : 0.5,
    "brightness" : 0.25,
    "decay" : 0.5,
    "envelopeCurve" : "exponential",
    "filterCutoff" : 220,
    "filterLFODepth" : 0.3,
    "filterLFORate" : 0.2,
    "filterResonance" : 0.1,
    "harmonicLevel" : 0.8,
    "harmonicity" : 0.88,
    "id" : "00000000-0000-4000-8000-000000000020",
    "lfoToFilterDepth" : 0.15,
    "name" : "Archive patch",
    "noiseColor" : "pink",
    "noiseLevel" : 0.01,
    "release" : 2,
    "reverbDecay" : 2,
    "reverbMix" : 0.25,
    "schemaVersion" : 1,
    "spectralShape" : "dark",
    "sustain" : 0.8,
    "timbreBlend" : 0,
    "timbreProfile" : "",
    "vibratoDepth" : 0,
    "vibratoRate" : 0,
    "warmthDrive" : 0.22
  },
  "rawTake" : {
    "bars" : [
      [
        {
          "id" : "00000000-0000-4000-8000-000000000003",
          "lengthSteps" : 4,
          "lengthTicks" : 479,
          "pitch" : 59,
          "role" : "harmony",
          "startStep" : 0,
          "startTick" : 0,
          "velocity" : 1
        }
      ]
    ],
    "styleRaw" : "Dub Techno"
  },
  "savedAt" : 600000000,
  "scaleRaw" : "dorian",
  "schemaVersion" : 1,
  "styleRaw" : "Dub Techno",
  "toneSystemID" : "edo12"
}
"""#

    private func modified(_ change: (inout [String: Any]) -> Void) throws -> Data {
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(document.utf8)) as? [String: Any])
        change(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    func testOriginalPortableTakeReopensAsIndependentStudioSongWithReport() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("Historical.echoel.json")
        let original = Data(document.utf8)
        try original.write(to: source)
        let preview = try LegacySharedTake(contentsOf: source)
        let library = ProjectLibrary(directory: root)
        XCTAssertTrue(try library.list().isEmpty)
        let url = try preview.save(in: library)
        let song = try library.read(url)
        XCTAssertEqual(song, preview.project)
        XCTAssertEqual(song.name, "Historical reference")
        XCTAssertEqual(song.tempo, 112.5)
        XCTAssertEqual(song.context.root, 2)
        XCTAssertEqual(song.context.scale, .dorian)
        XCTAssertEqual(song.context.concertPitch, 442)
        XCTAssertEqual(song.context.tuning, "edo12")
        XCTAssertEqual(song.tracks.map(\.name), ["Harmony", "Lead", "Bass"])
        XCTAssertEqual(song.tracks.map { $0.clips.first?.length }, [7680,7680,7680])
        XCTAssertEqual(song.tracks.map { $0.placements.first?.start }, [0,0,0])
        let notes = song.tracks.flatMap { $0.clips.flatMap(\.notes) }
        XCTAssertEqual(notes.map(\.pitch), [59,71,42])
        XCTAssertEqual(notes.map(\.start), [0,246,3842])
        XCTAssertEqual(notes.map(\.length), [958,514,962])
        XCTAssertEqual(notes.map(\.velocity), [127,92,64])
        XCTAssertEqual(notes.map { $0.id.rawValue.uuidString.suffix(1) }, ["3","1","2"])
        XCTAssertEqual(try String(contentsOf: url.appendingPathComponent(LegacySharedTake.reportFilename), encoding: .utf8),preview.report)
        for detail in ["Active steps: 2", "Accent flags: 1", "Silent notes skipped: 1", "omitted MPE overrides: 1", "Archive patch", "rawTake", "Synthetic artist", "moodFields"] {
            XCTAssertTrue(preview.report.contains(detail), detail)
        }
        XCTAssertNotEqual(try preview.save(in: library), url)
        XCTAssertEqual(try library.list().count, 2)
        XCTAssertEqual(try Data(contentsOf: source),original)
    }

    func testOlderAppLibraryEnvelopeFutureSchemaAndInvalidTimingAreRefused() throws {
        let changes: [(inout [String:Any]) -> Void] = [
            { $0["schemaVersion"] = 2 },
            { $0["session"] = "aW50ZXJuYWw=" },
            { $0["loopBars"] = Int.max },
            { $0["notes"] = [] },
            { $0["notes"] = ["broken"] },
            { row in guard var notes = row["notes"] as? [[String: Any]] else { return }; notes[0]["startTick"] = Int64.max; row["notes"] = notes },
            { row in guard var notes = row["notes"] as? [[String: Any]] else { return }; notes[1]["id"] = notes[0]["id"]; row["notes"] = notes }
        ]
        for change in changes {
            XCTAssertThrowsError(try LegacySharedTake(data: modified(change)))
        }
        XCTAssertThrowsError(try LegacySharedTake(data: ProjectCodec.encode(Project())))
    }

    func testUnknownSourceFieldsAndUnavailableMusicalChoicesAppearInReport() throws {
        let preview = try LegacySharedTake(data: modified {
            $0["futureControl"] = 17
            $0["scaleRaw"] = "future-scale"
            $0["toneSystemID"] = "unknown-tuning"
            $0["a4Hz"] = 700
        })
        for field in ["futureControl","future-scale","unknown-tuning","700"] { XCTAssertTrue(preview.report.contains(field)) }
    }

    private func event(_ id: Int, _ pitch: Int, role: String = "lead", start: Int = 0, velocity: Double = 0.8) -> [String: Any] {
        ["id": "00000000-0000-4000-8000-0000000000\(40 + id)", "pitch": pitch, "role": role, "startTick": start,
         "lengthTicks": 480, "startStep": start / 120, "lengthSteps": 4, "velocity": velocity]
    }

    private func arranged(_ bars: [[[String: Any]]], sounding: [[String: Any]], loopBars: Int) throws -> LegacySharedTake {
        let arrangement: [String: Any] = ["styleRaw": "Dub Techno", "bars": bars]
        return try LegacySharedTake(data: modified {
            $0["loopBars"] = loopBars
            $0["notes"] = sounding
            $0["rawTake"] = arrangement
        })
    }

    func testATakeOfTwoBarsKeepsTheNotesOfItsSecondBar() throws {
        // 10.79 saves the one sounding bar in `notes` and the whole arrangement, bar by bar, in `rawTake.bars`.
        let take = try arranged([[event(1, 60)], [event(2, 67)]], sounding: [event(1, 60)], loopBars: 2)
        let notes = take.project.tracks.flatMap { $0.clips.flatMap(\.notes) }.sorted { $0.start < $1.start }
        XCTAssertEqual(notes.map(\.pitch), [60, 67])
        XCTAssertEqual(notes.map(\.start), [0, 3_840])
        XCTAssertEqual(take.project.tracks.first?.clips.first?.length, 7_680)
        XCTAssertTrue(take.report.contains("Imported 2 notes on 1 role tracks."), take.report)
        XCTAssertTrue(take.report.contains("The 2 composed bars follow one another"), take.report)
    }

    func testComposedBarsKeepTheLevelTheMixerGaveEachRole() throws {
        // The bars are kept from before the mixer: here it halved the bass and left the lead alone.
        let first = [event(1, 60, velocity: 0.8), event(2, 36, role: "bass", velocity: 0.8)]
        let second = [event(3, 64, velocity: 0.4), event(4, 38, role: "bass", velocity: 1)]
        let sounding = [event(3, 64, velocity: 0.4), event(4, 38, role: "bass", velocity: 0.5)]
        let take = try arranged([first, second], sounding: sounding, loopBars: 2)
        let velocities = Dictionary(uniqueKeysWithValues: take.project.tracks.flatMap { track in
            track.clips.flatMap(\.notes).map { ($0.pitch, $0.velocity) }
        })
        XCTAssertEqual(velocities, [60: 101, 64: 50, 36: 50, 38: 63])
    }

    func testABarThatComesBackKeepsItsNotesUnderTheirOwnIdentities() throws {
        // The composer writes a bar that returns with the ids it had: A A B A.
        let a = [event(1, 60)], b = [event(2, 67)]
        let take = try arranged([a, a, b, a], sounding: a, loopBars: 4)
        let notes = try XCTUnwrap(take.project.tracks.first?.clips.first).notes.sorted { $0.start < $1.start }
        XCTAssertEqual(notes.map(\.pitch), [60, 60, 67, 60])
        XCTAssertEqual(notes.map(\.start), [0, 3_840, 7_680, 11_520])
        XCTAssertEqual(Set(notes.map(\.id)).count, 4)
        XCTAssertNoThrow(try take.project.validate())
    }

    func testATakeTheEarlierAppPlayedAsOneBarStaysThatBar() throws {
        // One composed bar, or an empty first one: the earlier app opened the bar that sounded.
        for bars in [[[event(2, 67)]], [[], [event(2, 67)]]] {
            let take = try arranged(bars, sounding: [event(1, 60)], loopBars: 1)
            XCTAssertEqual(take.project.tracks.flatMap { $0.clips.flatMap(\.notes) }.map(\.pitch), [60])
            XCTAssertTrue(take.report.contains("rawTake"), "what is left out is named")
        }
        // Bars that cannot be read leave the bar that sounded.
        let damaged = try LegacySharedTake(data: modified { $0["rawTake"] = ["styleRaw": "Dub Techno", "bars": "none"] })
        let whole = try LegacySharedTake(data: Data(document.utf8))
        XCTAssertEqual(damaged.project.tracks.map { $0.clips.map(\.notes) }, whole.project.tracks.map { $0.clips.map(\.notes) })
    }

    func testTheThreeScalesWithAnotherNameHereComeOver() throws {
        for (earlier, here) in [("pentatonicMajor", Scale.majorPentatonic), ("pentatonicMinor", .minorPentatonic), ("bluesMinor", .blues)] {
            let take = try LegacySharedTake(data: modified { $0["scaleRaw"] = earlier })
            XCTAssertEqual(take.project.context.scale, here)
            XCTAssertFalse(take.report.contains("Unmapped scale"))
        }
    }
}
