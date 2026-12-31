import Foundation
import XCTest
@testable import EchoelCore

/// A song file comes from outside: AirDrop, Files, another app, a sync service, a damaged disk.
/// Whatever its bytes, opening it either gives a song that passes every rule or a thrown error —
/// never a crash, never a song that breaks a rule, never a path out of its package
/// (team SAFE 2026-11-04).
final class SongFileRobustnessTests: XCTestCase {
    /// SplitMix64: the same mutations on every machine, so a failure is the same failure each run.
    private struct Random {
        var seed: UInt64
        mutating func next() -> UInt64 {
            seed &+= 0x9E37_79B9_7F4A_7C15
            var z = seed
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func below(_ bound: Int) -> Int {
            bound <= 0 ? 0 : Int(next() % UInt64(bound))
        }
    }

    private func song() throws -> Project {
        var project = Project(name: "Robust")
        let track = TrackID(), clip = ClipID(), scene = SceneID()
        let commands: [Command] = [
            .setTempo(bpm: 124),
            .addTrack(id: track, name: "Lead", kind: .instrument, index: nil),
            .createClip(track: track, id: clip, name: "Hook", length: 1_920),
            .addNotes(clip, [Note(pitch: 64, velocity: 90, start: 0, length: 480),
                             Note(pitch: 67, velocity: 80, start: 480, length: 480)]),
            .placeClip(track: track, id: PlacementID(), clip: clip, start: 0),
            .addScene(id: scene, name: "A", index: nil),
            .setSlot(track: track, scene: scene, clip: clip),
            .addMedia(MediaFile(name: "Kick", path: "Media/kick.wav", frameCount: 48_000, sampleRate: 48_000)),
        ]
        for command in commands { try command.apply(to: &project) }
        return project
    }

    /// What every opened file must satisfy: refused, or a song every rule holds for.
    private func assertRefusedOrValid(_ data: Data, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let project = try? ProjectCodec.decode(data) else { return }
        XCTAssertNoThrow(try project.validate(), label, file: file, line: line)
        for media in project.media {
            XCTAssertTrue(MediaFile.isSafePath(media.path), "\(label): \(media.path)", file: file, line: line)
        }
    }

    // MARK: - Damaged bytes

    /// Cut short, bytes flipped, bytes inserted, a stretch deleted — two thousand times.
    func testADamagedDocumentIsRefusedOrStillAValidSong() throws {
        let valid = try ProjectCodec.encode(song())
        var random = Random(seed: 0x5AFE_5AFE)
        for round in 0..<2_000 {
            var bytes = [UInt8](valid)
            switch round % 4 {
            case 0:
                bytes = Array(bytes.prefix(random.below(bytes.count)))
            case 1:
                for _ in 0...random.below(8) where !bytes.isEmpty {
                    bytes[random.below(bytes.count)] = UInt8(truncatingIfNeeded: random.next())
                }
            case 2:
                let garbage: [UInt8] = (0..<(1 + random.below(16))).map { (_: Int) -> UInt8 in
                    UInt8(truncatingIfNeeded: random.next())
                }
                bytes.insert(contentsOf: garbage, at: random.below(bytes.count + 1))
            default:
                let start = random.below(bytes.count)
                let end = Swift.min(bytes.count, start + 1 + random.below(64))
                bytes.removeSubrange(start..<end)
            }
            assertRefusedOrValid(Data(bytes), "round \(round)")
        }
    }

    /// A light patched to a channel no universe has: refused, first or second in the rig, and by the
    /// command too. The sum of address and footprint used to overflow and stop the app.
    func testALightAtAnImpossibleChannelIsRefused() throws {
        var project = try song()
        let first = PatchedFixture(name: "Front", profile: .rgb, universe: 1, address: 1)
        let second = PatchedFixture(name: "Back", profile: .movingHead, universe: 1, address: 100)
        for fixture in [first, second] { try Command.addFixture(fixture).apply(to: &project) }
        let text = try XCTUnwrap(String(data: ProjectCodec.encode(project), encoding: .utf8))
        for place in ["\"address\" : 1,", "\"address\" : 100,"] {
            for wrong in [Int.max, Int.min, 0, 513] {
                XCTAssertTrue(text.contains(place))
                let damaged = text.replacingOccurrences(of: place, with: "\"address\" : \(wrong),")
                XCTAssertThrowsError(try ProjectCodec.decode(Data(damaged.utf8)), "\(place) \(wrong)")
            }
        }
        for wrong in [Int.max, Int.min, 0, 513] {
            let fixture = PatchedFixture(name: "Lost", profile: .movingHead, universe: 1, address: wrong)
            XCTAssertThrowsError(try Command.addFixture(fixture).apply(to: &project))
            XCTAssertNotNil(project.lighting.conflictMessage(for: fixture))
        }
    }

    /// Whatever a command accepts at the very end of the longest song, the song opens again.
    func testCutsAndTakesPastTheLongestSongStillOpen() throws {
        let end = MusicalTime.maximumTick
        var project = try song()
        let lead = try XCTUnwrap(project.tracks.first), clip = try XCTUnwrap(lead.clips.first)
        let late = PlacementID()
        try Command.placeClip(track: lead.id, id: late, clip: clip.id, start: end - 480).apply(to: &project)
        XCTAssertThrowsError(try Command.splitPlacement(track: lead.id, late, at: end + 240, head: ClipID(), tail: ClipID(),
                                                        placement: PlacementID()).apply(to: &project))
        let audio = TrackID(), region = RegionID(), media = try XCTUnwrap(project.media.first)
        try Command.addTrack(id: audio, name: "Audio", kind: .audio, index: nil).apply(to: &project)
        try Command.placeAudio(track: audio, id: region, media: media.id, start: end - 480).apply(to: &project)
        XCTAssertThrowsError(try Command.splitRegion(track: audio, region, at: end + 240, newID: RegionID()).apply(to: &project))
        try Command.splitRegion(track: audio, region, at: end - 240, newID: RegionID()).apply(to: &project)

        // Two takes over each other, then the clip both play grows past the end of the longest song.
        let other = PlacementID()
        try Command.placeClip(track: lead.id, id: other, clip: clip.id, start: 9_600).apply(to: &project)
        let over = PlacementID()
        try Command.placeClip(track: lead.id, id: over, clip: clip.id, start: 9_840).apply(to: &project)
        try Command.foldTake(track: lead.id, take: over.rawValue, group: TakeGroupID()).apply(to: &project)
        try Command.setClipLength(clip.id, length: end).apply(to: &project)
        XCTAssertNoThrow(try project.validate())
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(project)), project)
    }

    /// A recorded take that ends on the last tick a song can hold, its start one bar earlier
    /// (VoiceOver's action, and the drag): the end stays, the song opens, undo and redo are exact.
    @MainActor func testATakeAtTheLastTickGrowsAtItsStart() throws {
        let end = MusicalTime.maximumTick, bar: Tick = 3_840
        for sharedClip in [false, true] {
            var project = Project(name: "End")
            let lead = TrackID(), first = ClipID(), second = ClipID(), under = PlacementID(), take = PlacementID()
            var commands: [Command] = [
                .addTrack(id: lead, name: "Lead", kind: .instrument, index: nil),
                .createClip(track: lead, id: first, name: "Take 1", length: bar),
                .createClip(track: lead, id: second, name: "Take 2", length: bar),
                .addNotes(second, [Note(pitch: 60, velocity: 90, start: 0, length: 240)]),
                .placeClip(track: lead, id: under, clip: first, start: end - bar - 960),
                .placeClip(track: lead, id: take, clip: second, start: end - bar),
                .foldTake(track: lead, take: take.rawValue, group: TakeGroupID()),
            ]
            if sharedClip { commands.append(.placeClip(track: lead, id: PlacementID(), clip: second, start: 0)) }
            for command in commands { try command.apply(to: &project) }
            let track = try XCTUnwrap(project.track(lead))
            let placement = try XCTUnwrap(track.placements.first { $0.id == take })
            let edit = try XCTUnwrap(Arranging.trimmed(placement, edge: .start, byTicks: -bar, in: track, project: project, snap: .bar))
            let store = ProjectStore(project: project)
            try store.perform(edit, title: "Trim")
            let after = store.project, lane = try XCTUnwrap(after.track(lead))
            let moved = try XCTUnwrap(lane.placements.first { $0.id == take })
            XCTAssertEqual(Arranging.end(of: moved, in: lane), end, "the right edge stays")
            XCTAssertLessThan(moved.start, end - bar)
            XCTAssertTrue(lane.takeGroups.flatMap(\.comp).allSatisfy { $0.end <= end })
            XCTAssertNoThrow(try after.validate())
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(after)), after, "the main document itself opens")
            store.undo()
            XCTAssertEqual(store.project, project)
            store.redo()
            XCTAssertEqual(store.project, after)
        }
    }

    /// A take moved to a start no song has is refused, not a stopped app.
    func testATakeMovedOutsideEveryNumberIsRefused() throws {
        var project = try song()
        let track = TrackID(), one = RegionID(), two = RegionID(), media = try XCTUnwrap(project.media.first)
        try Command.addTrack(id: track, name: "Audio", kind: .audio, index: nil).apply(to: &project)
        try Command.placeAudio(track: track, id: one, media: media.id, start: 0).apply(to: &project)
        try Command.placeAudio(track: track, id: two, media: media.id, start: 1).apply(to: &project)
        try Command.foldTake(track: track, take: two.rawValue, group: TakeGroupID()).apply(to: &project)
        let before = project
        for start in [Tick.max, Tick.min, -1, MusicalTime.maximumTick + 1] {
            XCTAssertThrowsError(try Command.moveRegion(track: track, two, start: start).apply(to: &project))
            XCTAssertEqual(project, before)
        }
    }

    /// A comp holds 4,096 stretches. Joining a take that is not heard with a free part that is adds one:
    /// at the limit that is refused before anything changes, one below it is done and opens again.
    func testConsolidateNeverOverfillsAComp() throws {
        for count in [TakeGroup.maximumSegments - 1, TakeGroup.maximumSegments] {
            var project = Project(name: "Comp")
            let track = TrackID(), a = RegionID(), b = RegionID(), c = RegionID()
            let media = MediaFile(name: "A", path: "Media/a.wav", frameCount: 48_000 * 600, sampleRate: 48_000)
            let other = MediaFile(name: "B", path: "Media/b.wav", frameCount: 48_000 * 600, sampleRate: 48_000)
            let half = 48_000 * 300
            for command: Command in [
                .addTrack(id: track, name: "Audio", kind: .audio, index: nil), .addMedia(media), .addMedia(other),
                .placeAudio(track: track, id: a, media: media.id, start: 0),
                .trimRegion(track: track, a, offset: 0, length: half),
                .placeAudio(track: track, id: b, media: other.id, start: 0),
                .trimRegion(track: track, b, offset: 0, length: half),
                .foldTake(track: track, take: b.rawValue, group: TakeGroupID()),
            ] { try command.apply(to: &project) }
            let t = try XCTUnwrap(project.trackIndex(track))
            let seam = try XCTUnwrap(project.tracks[t].regions.first { $0.id == a }.flatMap { Arranging.end(of: $0, in: project) })
            try Command.placeAudio(track: track, id: c, media: media.id, start: seam).apply(to: &project)
            try Command.trimRegion(track: track, c, offset: half, length: 48_000).apply(to: &project)
            project.tracks[t].takeGroups[0].comp = (0..<count).map {
                CompSegment(start: Tick($0) * 100, end: Tick($0) * 100 + 50, take: b.rawValue)
            }
            XCTAssertNoThrow(try project.validate())
            let before = project
            let join = Command.consolidateRegions(track: track, [a, c])
            if count < TakeGroup.maximumSegments {
                try join.apply(to: &project)
                XCTAssertEqual(project.tracks[t].takeGroups[0].comp.count, count + 1)
            } else {
                XCTAssertThrowsError(try join.apply(to: &project))
                XCTAssertEqual(project, before)
            }
            XCTAssertNoThrow(try project.validate())
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(project)), project)
        }
    }

    /// Not a song at all, or a song in the wrong shape: thrown, every one.
    func testMalformedJSONIsRefused() {
        let samples: [String] = [
            "", " ", "{", "}", "[]", "null", "true", "\"song\"", "42",
            "\u{FEFF}{", "{\"formatVersion\": }",
            "{\"formatVersion\": \"2\"}",
            "{\"formatVersion\": 2}",
            "{\"formatVersion\": 2.5}",
            "{\"formatVersion\": 99999999999999999999999999}",
            "{\"formatVersion\": -1}",
            "{\"formatVersion\": 2, \"name\": \"x\", \"tempo\": 1e999}",
            "{\"formatVersion\": 2, \"name\": \"x\", \"tempo\": NaN}",
            "{\"formatVersion\": 2, \"tracks\": {}}",
            "{\"formatVersion\": 2, \"tracks\": [null]}",
        ]
        for sample in samples {
            XCTAssertThrowsError(try ProjectCodec.decode(Data(sample.utf8)), sample)
        }
        let binary = Data((0..<4_096).map { (index: Int) -> UInt8 in UInt8(truncatingIfNeeded: index &* 31 &+ 7) })
        XCTAssertThrowsError(try ProjectCodec.decode(binary))
    }

    /// Nesting two thousand deep where a name belongs: refused by the parser, not by the stack.
    func testDeeplyNestedJSONIsRefused() {
        let depth = 2_000
        let nested = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
        let document = "{\"formatVersion\": 2, \"name\": \(nested)}"
        XCTAssertThrowsError(try ProjectCodec.decode(Data(document.utf8)))
    }

    // MARK: - Huge

    /// Larger than a song document can be: refused by its size, before a byte of it is parsed.
    func testADocumentOverTheSizeLimitIsRefusedBeforeItIsParsed() throws {
        var data = try ProjectCodec.encode(song())
        data.append(Data(repeating: 0x20, count: ProjectCodec.maximumDocumentBytes + 1 - data.count))
        XCTAssertEqual(data.count, ProjectCodec.maximumDocumentBytes + 1)
        XCTAssertThrowsError(try ProjectCodec.decode(data)) { error in
            XCTAssertEqual(error as? ProjectCodec.DecodeError, .tooLarge(bytes: ProjectCodec.maximumDocumentBytes + 1))
        }
        data.removeLast()
        XCTAssertNoThrow(try ProjectCodec.decode(data), "at the limit, trailing white space, still the song")
    }

    /// On disk, the size is read from the file system: a document claiming gigabytes is refused
    /// without reading it, and the copy one save back is held to the same limit.
    func testAPackageWithAHugeDocumentIsRefusedWithoutReadingIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("robust-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = ProjectLibrary(directory: directory)
        let url = library.newURL(for: "Huge")
        try library.write(song(), to: url)
        let document = url.appendingPathComponent(ProjectLibrary.documentName)
        let handle = try FileHandle(forWritingTo: document)
        // Sparse: the file system reports the size, the disk holds almost nothing.
        try handle.truncate(atOffset: UInt64(ProjectCodec.maximumDocumentBytes) * 32)
        try handle.close()
        XCTAssertThrowsError(try library.read(url)) { error in
            guard case .tooLarge = error as? ProjectCodec.DecodeError else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try library.readRecovering(url), "no previous copy to fall back on")
    }

    /// The same limit holds for a save: a song whose document would pass it is not written, so a
    /// save never leaves a song that is refused when it is opened again. The song on disk stays as
    /// it was, no copy is moved aside, and a shared copy is not left half made. At the limit itself
    /// the document is written.
    func testASongTooLargeToOpenAgainIsNeverWritten() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("robust-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = ProjectLibrary(directory: directory)
        let url = library.newURL(for: "Long")
        try library.write(song(), to: url)
        let document = url.appendingPathComponent(ProjectLibrary.documentName)
        let written = try Data(contentsOf: document)

        // Its name fills the document to the limit, then one byte past it.
        var long = try song()
        let rest = try ProjectCodec.encode(long).count - long.name.utf8.count
        long.name = String(repeating: "x", count: ProjectCodec.maximumDocumentBytes - rest)
        XCTAssertEqual(try ProjectCodec.encode(long).count, ProjectCodec.maximumDocumentBytes)
        long.name += "x"
        XCTAssertThrowsError(try library.write(long, to: url)) { error in
            XCTAssertEqual(error as? ProjectCodec.EncodeError, .tooLarge(bytes: ProjectCodec.maximumDocumentBytes + 1))
        }
        XCTAssertEqual(try Data(contentsOf: document), written, "the song on disk stays as it was")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathComponent(ProjectLibrary.previousDocumentName).path),
                       "and nothing was moved aside for it")
        let shared = directory.appendingPathComponent("Shared.echoel")
        XCTAssertThrowsError(try ProjectLibrary.shareableCopy(of: long, mediaIn: url, at: shared))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.path), "a copy to share is not left half made")
    }

    /// Fifty thousand scenes that share one id: refused by the rule against duplicates, whole.
    func testAHugeArrayOfDuplicatesIsRefused() throws {
        var project = try song()
        let scene = try XCTUnwrap(project.scenes.first)
        project.scenes = Array(repeating: scene, count: 50_000)
        let data = try ProjectCodec.encode(project)
        XCTAssertLessThan(data.count, ProjectCodec.maximumDocumentBytes)
        XCTAssertThrowsError(try ProjectCodec.decode(data)) { error in
            guard case .invalidContent = error as? ProjectCodec.DecodeError else { return XCTFail("\(error)") }
        }
    }

    // MARK: - Paths out of the package

    /// Every spelling of a way out of `Media/`, written into the document by hand: refused at
    /// open, and never resolved to a file.
    func testAMediaPathThatLeavesThePackageIsRefused() throws {
        let package = URL(fileURLWithPath: "/songs/Song.echoel", isDirectory: true)
        let escapes = [
            "../../etc/passwd", "/etc/passwd", "Media/../../x.wav", "Media/../project.json", "Media/./x.wav",
            "Media//x.wav", "Media/", "Media", "media/x.wav", "Other/x.wav", "Media\\..\\..\\x.wav", "./Media/x.wav",
            "Media/x\u{0}.wav", "Media/x\n.wav", "Media/\u{7F}.wav", "~/x.wav",
        ]
        for path in escapes {
            var project = try song()
            project.media[0].path = path
            let data = try ProjectCodec.encode(project)
            XCTAssertThrowsError(try ProjectCodec.decode(data), path) { error in
                guard case .invalidContent = error as? ProjectCodec.DecodeError else { return XCTFail("\(path): \(error)") }
            }
            XCTAssertNil(project.media[0].url(in: package), path)
        }
        XCTAssertNotNil(MediaFile(name: "x", path: "Media/%2e%2e/x.wav", frameCount: 1, sampleRate: 48_000).url(in: package),
                        "percent signs are a file name here, not an escape: it stays inside")
    }

    /// A crafted package may hold a link under `Media/` pointing out of it — the path reads as
    /// inside, the file is elsewhere. Neither a linked file nor a linked folder resolves.
    func testALinkInsideThePackageDoesNotResolve() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("links-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: root) }
        let outside = root.appendingPathComponent("outside.wav")
        let package = root.appendingPathComponent("Song.echoel", isDirectory: true)
        let media = package.appendingPathComponent(MediaFile.directory, isDirectory: true)
        try fileManager.createDirectory(at: media, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside)
        try Data("sound".utf8).write(to: media.appendingPathComponent("real.wav"))
        try fileManager.createSymbolicLink(at: media.appendingPathComponent("link.wav"), withDestinationURL: outside)
        try fileManager.createSymbolicLink(at: media.appendingPathComponent("folder"), withDestinationURL: root)

        func file(_ path: String) -> MediaFile { MediaFile(name: "x", path: path, frameCount: 1, sampleRate: 48_000) }
        XCTAssertEqual(file("Media/real.wav").url(in: package)?.lastPathComponent, "real.wav")
        XCTAssertNotNil(file("Media/new.wav").url(in: package), "a file about to be imported resolves")
        XCTAssertNil(file("Media/link.wav").url(in: package), "a linked file")
        XCTAssertNil(file("Media/folder/outside.wav").url(in: package), "a file under a linked folder")

        let linkedMedia = root.appendingPathComponent("Linked.echoel", isDirectory: true)
        try fileManager.createDirectory(at: linkedMedia, withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: linkedMedia.appendingPathComponent(MediaFile.directory), withDestinationURL: root)
        XCTAssertNil(file("Media/outside.wav").url(in: linkedMedia), "the Media folder itself a link")
    }
}
