import XCTest
@testable import EchoelCore

/// An audio clip that follows the song's tempo: the command that sets it, what the song stores,
/// and what a stored value the clip cannot use does.
final class ClipWarpTests: XCTestCase {
    private let file = MediaFile(name: "Loop", path: "Media/loop.wav", frameCount: 96_000, sampleRate: 48_000)

    private struct Song {
        var project: Project
        var audio: TrackID
        var loop: ClipID
        var notes: ClipID
    }

    /// An audio clip playing the whole two-second file as a one-bar loop, and a note clip.
    private func song() throws -> Song {
        var project = Project(tempo: 120)
        let audio = TrackID(), keys = TrackID(), loop = ClipID(), notes = ClipID()
        try Command.addTrack(id: audio, name: "Audio", kind: .audio, index: nil).apply(to: &project)
        try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.addMedia(file).apply(to: &project)
        try Command.createAudioClip(track: audio, id: loop, name: "Loop", length: 3_840,
                                    audio: ClipAudio(media: file.id, length: 96_000)).apply(to: &project)
        try Command.createClip(track: keys, id: notes, name: "Keys", length: 3_840).apply(to: &project)
        return Song(project: project, audio: audio, loop: loop, notes: notes)
    }

    func testAClipFollowsTheSongsTempoFromTheTempoItsFileWasPlayedAt() throws {
        var s = try song()
        XCTAssertNil(s.project.clip(s.loop)?.audio?.warpBPM, "a new clip plays its file at the file's speed")
        try Command.setClipWarp(s.loop, nativeBPM: 100, followsTempo: true).apply(to: &s.project)
        var audio = try XCTUnwrap(s.project.clip(s.loop)?.audio)
        XCTAssertEqual(audio.nativeBPM, 100)
        XCTAssertEqual(audio.followsTempo, true)
        XCTAssertEqual(audio.warpBPM, 100)
        XCTAssertEqual(audio.offset, 0, "the part stays where it was")
        XCTAssertEqual(audio.length, 96_000)

        try Command.setClipWarp(s.loop, nativeBPM: 100, followsTempo: false).apply(to: &s.project)
        audio = try XCTUnwrap(s.project.clip(s.loop)?.audio)
        XCTAssertNil(audio.warpBPM, "off, it plays at the file's speed again")
        XCTAssertNil(audio.followsTempo, "off is stored as no key")
        XCTAssertEqual(audio.nativeBPM, 100, "the tempo is kept for switching it back on")

        // Both ends of the range a region's tempo has.
        try Command.setClipWarp(s.loop, nativeBPM: 20, followsTempo: true).apply(to: &s.project)
        XCTAssertEqual(s.project.clip(s.loop)?.audio?.warpBPM, 20)
        try Command.setClipWarp(s.loop, nativeBPM: 999, followsTempo: true).apply(to: &s.project)
        XCTAssertEqual(s.project.clip(s.loop)?.audio?.warpBPM, 999)
    }

    func testATempoOutOfRangeOrANoteClipIsRefusedAndLeavesTheSongAlone() throws {
        var s = try song()
        let before = s.project
        for bpm in [19.99, 999.01, 0, -120, .nan, .infinity, -.infinity] {
            XCTAssertThrowsError(try Command.setClipWarp(s.loop, nativeBPM: bpm, followsTempo: true).apply(to: &s.project), "\(bpm)")
        }
        XCTAssertThrowsError(try Command.setClipWarp(s.notes, nativeBPM: 100, followsTempo: true).apply(to: &s.project),
                             "a note clip plays no file")
        XCTAssertThrowsError(try Command.setClipWarp(ClipID(), nativeBPM: 100, followsTempo: true).apply(to: &s.project))
        XCTAssertEqual(s.project, before)
    }

    func testANewClipCanFollowTheTempoFromTheStartButNotFromATempoOutOfRange() throws {
        var s = try song()
        let heard = ClipID(), wrong = ClipID()
        try Command.createAudioClip(track: s.audio, id: heard, name: "Heard", length: 3_840,
                                    audio: ClipAudio(media: file.id, length: 96_000, nativeBPM: 132, followsTempo: true))
            .apply(to: &s.project)
        XCTAssertEqual(s.project.clip(heard)?.audio?.warpBPM, 132)
        let before = s.project
        XCTAssertThrowsError(try Command.createAudioClip(track: s.audio, id: wrong, name: "Wrong", length: 3_840,
                                                         audio: ClipAudio(media: file.id, length: 96_000, nativeBPM: 5_000,
                                                                          followsTempo: true)).apply(to: &s.project))
        XCTAssertEqual(s.project, before)
    }

    /// The two keys are a region's, inside the clip's `audio`, and only there when set: a song
    /// whose clips do not follow the tempo is stored as before.
    func testTheSongStoresTheTempoOnlyWhereItIsSet() throws {
        var s = try song()
        let plain = try XCTUnwrap(String(data: try ProjectCodec.encode(s.project), encoding: .utf8))
        XCTAssertFalse(plain.contains("nativeBPM"))
        XCTAssertFalse(plain.contains("followsTempo"))

        try Command.setClipWarp(s.loop, nativeBPM: 100, followsTempo: true).apply(to: &s.project)
        let data = try ProjectCodec.encode(s.project)
        XCTAssertEqual(try ProjectCodec.decode(data).clip(s.loop), s.project.clip(s.loop))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("nativeBPM"))
        XCTAssertTrue(text.contains("followsTempo"))
    }

    /// A song whose clip holds a native tempo out of range is refused when it opens, whether the
    /// clip follows it or not, as one whose region does; one in range opens and keeps it.
    func testASongHoldingAClipTempoOutOfRangeIsRefused() throws {
        var s = try song()
        try Command.setClipWarp(s.loop, nativeBPM: 90, followsTempo: true).apply(to: &s.project)
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(s.project)), s.project, "in range: it opens")
        let t = try XCTUnwrap(s.project.tracks.firstIndex { $0.id == s.audio })
        let c = try XCTUnwrap(s.project.tracks[t].clips.firstIndex { $0.id == s.loop })
        for (bpm, follows) in [(5_000.0, true), (5, true), (-90, true), (5_000, false)] {
            var damaged = s.project
            damaged.tracks[t].clips[c].audio?.nativeBPM = bpm
            damaged.tracks[t].clips[c].audio?.followsTempo = follows
            XCTAssertThrowsError(try damaged.validate(), "\(bpm) BPM, following \(follows)")
            let file = try ProjectCodec.encode(damaged)
            XCTAssertThrowsError(try ProjectCodec.decode(file), "the reader refuses \(bpm) BPM")
        }
        for bpm in [Double.nan, .infinity] {
            var damaged = s.project
            damaged.tracks[t].clips[c].audio?.nativeBPM = bpm
            XCTAssertThrowsError(try damaged.validate(), "\(bpm)")
        }
    }

    /// A clip's audio as a song stores it, read back on its own: without the keys (every song
    /// before them), with them, and with a tempo no clip may follow, which the clip alone ignores.
    /// A song that holds one is refused when it opens (the previous test).
    func testAStoredClipReadsItsTempoAndIgnoresOneItCannotUse() throws {
        let media = file.id.description
        func read(_ extra: String) throws -> ClipAudio {
            let json = "{\"media\": \"\(media)\", \"offset\": 0, \"length\": 96000\(extra)}"
            return try JSONDecoder().decode(ClipAudio.self, from: Data(json.utf8))
        }
        let old = try read("")
        XCTAssertNil(old.nativeBPM)
        XCTAssertNil(old.followsTempo)
        XCTAssertNil(old.warpBPM)
        XCTAssertEqual(try read(", \"nativeBPM\": 90, \"followsTempo\": true").warpBPM, 90)
        XCTAssertNil(try read(", \"nativeBPM\": 90").warpBPM, "a tempo alone does not follow")
        XCTAssertNil(try read(", \"nativeBPM\": 90, \"followsTempo\": false").warpBPM)
        XCTAssertNil(try read(", \"nativeBPM\": 5000, \"followsTempo\": true").warpBPM, "out of range: the file's own speed")
        XCTAssertNil(try read(", \"followsTempo\": true").warpBPM, "following with no tempo: the file's own speed")
    }

    func testTheCommandIsInTheCatalog() throws {
        let spec = try XCTUnwrap(CommandCatalog.all.first { $0.name == "clip.warp" })
        XCTAssertEqual(spec.title, "Set Clip Warp")
        XCTAssertEqual(spec.parameters.map(\.name), ["clip", "nativeBPM", "followsTempo"])
    }
}
