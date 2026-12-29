import Foundation
import XCTest
@testable import EchoelCore

/// The exports for other programs (EDL, OTIO, DAWproject) carry what the song plays: a folder of
/// takes as its comp (`Track.playedRegions`), never every take stacked (PRO-W2 after Recovery 4).
final class ExportCompTests: XCTestCase {
    /// Two seconds at 48 kHz: one 4/4 bar at 120 BPM.
    private let first = MediaFile(name: "Take 1", path: "Media/take1.wav", frameCount: 96_000, sampleRate: 48_000)
    private let second = MediaFile(name: "Take 2", path: "Media/take2.wav", frameCount: 96_000, sampleRate: 48_000)

    /// Two takes over bar 1, folded as recording does; `split` comps take 1 for the first half.
    private func song(split: Bool) throws -> Project {
        var p = Project(name: "Comp", tempo: 120)
        let track = TrackID(), a = RegionID(), b = RegionID(), group = TakeGroupID()
        try Command.addTrack(id: track, name: "Vocal", kind: .audio, index: nil).apply(to: &p)
        try Command.addMedia(first).apply(to: &p)
        try Command.addMedia(second).apply(to: &p)
        try Command.placeAudio(track: track, id: a, media: first.id, start: 0).apply(to: &p)
        try Command.placeAudio(track: track, id: b, media: second.id, start: 0).apply(to: &p)
        try Command.foldTake(track: track, take: b.rawValue, group: group).apply(to: &p)
        if split {
            try Command.compTake(track: track, group: group, take: a.rawValue, start: 0, end: 1_920).apply(to: &p)
        }
        return p
    }

    func testAWholeTakeCompExportsOnlyThatTake() throws {
        let p = try song(split: false)
        XCTAssertEqual(ExportMedia.arrangementMedia(of: p), [second.id], "the take that does not sound is not copied")
        let events = EDLExport.events(for: p, rate: .fps25)
        XCTAssertEqual(events.map(\.clipName), ["Take 2"])
        let lanes = OTIOExport.lanes(for: p, rate: .fps25)
        XCTAssertEqual(lanes.map(\.name), ["Vocal"], "no second track of takes")
        XCTAssertEqual(lanes.first?.cuts.map(\.name), ["Take 2"])
        let paths = ExportMedia.names(for: p, using: ExportMedia.arrangementMedia(of: p), folder: "audio")
        let xml = DAWprojectExport.projectXML(for: p, mediaPaths: paths)
        XCTAssertEqual(xml.components(separatedBy: "<Clip ").count - 1, 1)
        XCTAssertFalse(xml.contains("Take_1"))
    }

    func testTrimmingAwayAChoiceRemovesItsMediaUntilTheTakeIsExtendedAgain() throws {
        for delta: Tick in [1_920, 1_925, 1_930] {
            var p = try song(split: true)
            let track = try XCTUnwrap(p.tracks.first)
            let a = try XCTUnwrap(track.regions.first { $0.media == first.id })
            let trim = try XCTUnwrap(Arranging.trimmed(a, edge: .start, byTicks: delta, in: track, project: p, snap: .off))
            for edit in trim { try edit.apply(to: &p) }
            p = try ProjectCodec.decode(ProjectCodec.encode(p))
            let clipped = try XCTUnwrap(p.track(track.id))
            XCTAssertEqual(clipped.takeGroups, track.takeGroups)
            XCTAssertEqual(ExportMedia.arrangementMedia(of: p), [second.id])
            XCTAssertEqual(OTIOExport.lanes(for: p, rate: .fps60).flatMap { $0.cuts.map(\.name) }, ["Take 2"])
            XCTAssertEqual(clipped.playedRegions(in: p).map(\.start), [1_920], "fade from silence inside take 2")
            let remaining = try XCTUnwrap(clipped.regions.first { $0.id == a.id })
            let extend = try XCTUnwrap(Arranging.trimmed(remaining, edge: .start, byTicks: -delta,
                                                        in: clipped, project: p, snap: .off))
            for edit in extend { try edit.apply(to: &p) }
            XCTAssertEqual(p.track(track.id)?.playedRegions(in: p), track.playedRegions(in: p))
        }
    }

    func testASplitCompExportsItsPiecesWithTheCrossfade() throws {
        let p = try song(split: true)
        XCTAssertEqual(ExportMedia.arrangementMedia(of: p), [first.id, second.id])

        // EDL: take 1 from its start, then take 2 from one second into it — not two whole takes.
        let events = EDLExport.events(for: p, rate: .fps25)
        XCTAssertEqual(events.map(\.clipName), ["Take 1", "Take 2"])
        XCTAssertEqual(events[0].sourceIn, 0)
        XCTAssertEqual(events[1].sourceIn, events[1].recordIn - EDLExport.defaultRecordStart(.fps25))
        XCTAssertEqual(events[1].recordIn - EDLExport.defaultRecordStart(.fps25), 25, "the cut at one second")
        XCTAssertEqual(events[1].recordOut - EDLExport.defaultRecordStart(.fps25), 50)

        // OTIO: one track, the cut at one second. The 10 ms crossfade is less than a frame at every
        // rate, so the pieces meet end to end.
        for rate in [OTIOExport.FrameRate.fps25, .fps60] {
            let lanes = OTIOExport.lanes(for: p, rate: rate)
            XCTAssertEqual(lanes.map(\.name), ["Vocal"], "\(rate)")
            let cuts = try XCTUnwrap(lanes.first?.cuts)
            XCTAssertEqual(cuts.map(\.name), ["Take 1", "Take 2"])
            XCTAssertEqual(cuts[0].recordOut, cuts[1].recordIn, "end to end on one track")
            XCTAssertEqual(Double(cuts[1].recordIn), (1 * rate.actual).rounded(), accuracy: 1)
            XCTAssertEqual(cuts[1].sourceIn, cuts[1].recordIn, "take 2 plays from where it lies in the song")
        }
        let json = OTIOExport.json(for: p, title: "Comp", rate: .fps60)
        XCTAssertEqual(json.components(separatedBy: "\"Track.1\"").count - 1, 1)

        // DAWproject: two clips meeting at beat 2, the outgoing falling and the incoming rising.
        let paths = ExportMedia.names(for: p, using: ExportMedia.arrangementMedia(of: p), folder: "audio")
        let xml = DAWprojectExport.projectXML(for: p, mediaPaths: paths)
        let clips = xml.components(separatedBy: "<Clip ").dropFirst().map { String($0.prefix { $0 != ">" }) }
        XCTAssertEqual(clips.count, 2)
        XCTAssertTrue(clips[0].contains("time=\"0.0\""))
        XCTAssertGreaterThan(attribute("fadeOutTime", clips[0]) ?? 0, 0, "the outgoing take falls: \(clips[0])")
        XCTAssertGreaterThan(attribute("fadeInTime", clips[1]) ?? 0, 0, "the incoming take rises: \(clips[1])")
        XCTAssertEqual(attribute("time", clips[1]) ?? 0, 2, accuracy: 0.05, "the cut at beat 2, less half the crossfade")
        XCTAssertTrue(clips[1].contains("name=\"Take 2\""))
    }

    /// MIDI takes of a loop recording fold into a folder as audio takes do. The DAWproject carries
    /// the notes the song plays (`PlaybackPlan.noteIntervals`): of each take only the stretches its
    /// comp chooses, a note ended where its stretch ends — never every take stacked on the same bars.
    func testAFolderOfMIDITakesExportsTheNotesItsCompPlays() throws {
        var p = Project(name: "Comp", tempo: 120)
        let track = TrackID(), old = ClipID(), new = ClipID(), first = PlacementID(), second = PlacementID()
        let group = TakeGroupID(), bar: Tick = 4 * MusicalTime.ticksPerQuarter
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &p)
        for (clip, take, name, pitch) in [(old, first, "Take 1", 60), (new, second, "Take 2", 72)] {
            try Command.createClip(track: track, id: clip, name: name, length: bar).apply(to: &p)
            // Beat 1, a note held from beat 2 across the middle of the bar, and beat 4.
            try Command.addNotes(clip, [Note(pitch: pitch, start: 0, length: 480),
                                        Note(pitch: pitch + 4, start: 960, length: 1_920),
                                        Note(pitch: pitch + 7, start: 2_880, length: 480)]).apply(to: &p)
            try Command.placeClip(track: track, id: take, clip: clip, start: 0).apply(to: &p)
        }
        try Command.foldTake(track: track, take: second.rawValue, group: group).apply(to: &p)

        // The newest take is chosen for the whole bar: its three notes and none of take 1.
        var xml = DAWprojectExport.projectXML(for: p, mediaPaths: [:])
        XCTAssertEqual(try notes(in: xml), try played(p), "what the song plays")
        XCTAssertEqual(try notes(in: xml).map(\.key), [72, 76, 79])
        XCTAssertFalse(xml.contains("name=\"Take 1\""), "the take that does not sound is not written")

        // Take 1 for the first half of the bar. Its held note ends at the cut; take 2's held note
        // began before the cut and stays silent, as it does in the song.
        try Command.compTake(track: track, group: group, take: first.rawValue, start: 0, end: bar / 2).apply(to: &p)
        xml = DAWprojectExport.projectXML(for: p, mediaPaths: [:])
        XCTAssertEqual(try notes(in: xml), try played(p), "what the song plays")
        XCTAssertEqual(try notes(in: xml), [ExportedNote(start: 0, length: 480, key: 60),
                                            ExportedNote(start: 960, length: 960, key: 64),
                                            ExportedNote(start: 2_880, length: 480, key: 79)])
        let clips = xml.components(separatedBy: "<Clip ").dropFirst().map { String($0.prefix { $0 != ">" }) }
        XCTAssertEqual(clips.map { attribute("time", $0) }, [0, 2], "one clip per chosen stretch")
        XCTAssertEqual(clips.map { attribute("duration", $0) }, [2, 2])

        // A clip outside every folder is written whole, as before.
        let alone = ClipID()
        try Command.createClip(track: track, id: alone, name: "Alone", length: bar).apply(to: &p)
        try Command.addNotes(alone, [Note(pitch: 48, start: 480, length: 240)]).apply(to: &p)
        try Command.placeClip(track: track, id: PlacementID(), clip: alone, start: bar).apply(to: &p)
        xml = DAWprojectExport.projectXML(for: p, mediaPaths: [:])
        XCTAssertEqual(try notes(in: xml), try played(p), "what the song plays")
        XCTAssertEqual(try notes(in: xml).last, ExportedNote(start: bar + 480, length: 240, key: 48))
    }

    /// Where two parts of a track overlap by a frame — the rounding of a crossfade — OTIO gets one
    /// track with a dissolve, cut at the middle, not a second track.
    func testAFrameOfOverlapIsADissolveOnOneTrack() throws {
        var p = Project(name: "Cut", tempo: 120)
        let track = TrackID(), a = RegionID()
        try Command.addTrack(id: track, name: "Vocal", kind: .audio, index: nil).apply(to: &p)
        try Command.addMedia(first).apply(to: &p)
        try Command.addMedia(second).apply(to: &p)
        try Command.placeAudio(track: track, id: a, media: first.id, start: 0).apply(to: &p)
        // One second and 40 ms (a frame at 25 fps) of take 1; take 2 from one second.
        try Command.trimRegion(track: track, a, offset: 0, length: 49_920).apply(to: &p)
        let b = RegionID(), group = TakeGroupID()
        try Command.placeAudio(track: track, id: b, media: second.id, start: 1_920).apply(to: &p)
        // These are still independent regions. Preserve the full overlap before folding.
        let independent = OTIOExport.lanes(for: p, rate: .fps25)
        XCTAssertEqual(independent.count, 2)
        XCTAssertEqual(independent.flatMap(\.cuts).map(\.recordOut), [26, 75])
        XCTAssertFalse(OTIOExport.json(for: p, title: "Independent", rate: .fps25).contains("\"Transition.1\""))

        // Make an actual comp edit around frame 25.5. Its 10 ms crossfade rounds
        // to an overlap of one frame, from frame 25 to frame 26.
        try Command.foldTake(track: track, take: b.rawValue, group: group).apply(to: &p)
        try Command.compTake(track: track, group: group, take: a.rawValue, start: 1_920, end: 1_958).apply(to: &p)
        let lanes = OTIOExport.lanes(for: p, rate: .fps25)
        XCTAssertEqual(lanes.map(\.name), ["Vocal"])
        let cuts = try XCTUnwrap(lanes.first?.cuts)
        XCTAssertEqual(cuts.map(\.recordIn), [0, 25])
        XCTAssertEqual(cuts.map(\.recordOut), [25, 75])
        let secondCut = try XCTUnwrap(cuts.dropFirst().first)
        XCTAssertEqual([secondCut.dissolveIn, secondCut.dissolveOut], [0, 1])
        let json = OTIOExport.json(for: p, title: "Cut", rate: .fps25)
        XCTAssertTrue(json.contains("\"Transition.1\""))
    }

    /// A note in song ticks, as an export wrote it or as the song plays it.
    private struct ExportedNote: Equatable {
        var start: Tick
        var length: Tick
        var key: Int
    }

    /// Every `Note` of a DAWproject in song ticks: its clip's `time` plus its own, in beats.
    private func notes(in xml: String) throws -> [ExportedNote] {
        var out: [ExportedNote] = []
        let quarter = Double(MusicalTime.ticksPerQuarter)
        for clip in xml.components(separatedBy: "<Clip ").dropFirst() {
            let clipTime = try XCTUnwrap(attribute("time", String(clip.prefix { $0 != ">" })))
            for note in clip.components(separatedBy: "<Note ").dropFirst() {
                let text = String(note.prefix { $0 != ">" })
                let time = try XCTUnwrap(attribute("time", text)), duration = try XCTUnwrap(attribute("duration", text))
                let key = try XCTUnwrap(attribute("key", text))
                out.append(ExportedNote(start: Tick(((clipTime + time) * quarter).rounded()),
                                        length: Tick((duration * quarter).rounded()), key: Int(key)))
            }
        }
        return out.sorted { ($0.start, $0.key) < ($1.start, $1.key) }
    }

    /// What the song plays on its first track, from the plan the engine and the MIDI file read.
    private func played(_ project: Project) throws -> [ExportedNote] {
        PlaybackPlan.noteIntervals(of: try XCTUnwrap(project.tracks.first))
            .map { ExportedNote(start: $0.start, length: $0.end - $0.start, key: $0.pitch) }
            .sorted { ($0.start, $0.key) < ($1.start, $1.key) }
    }

    /// The number in `name="…"` of an element's attribute text.
    private func attribute(_ name: String, _ text: String) -> Double? {
        let spaced = " " + text
        guard let range = spaced.range(of: " \(name)=\"") else { return nil }
        return Double(spaced[range.upperBound...].prefix { $0 != "\"" })
    }
}
