import XCTest
@testable import EchoelCore

final class TakeRecoveryTests: XCTestCase {
    func testNoticesKeepBothReplacementDestinationsAndIgnoreOtherCommands() {
        let first = Command.addTrack(id: TrackID(), name: "Take L", kind: .audio, index: nil)
        let second = Command.addTrack(id: TrackID(), name: "Take R", kind: .audio, index: 1, midiFileChannel: nil)
        let other = Command.renameProject(name: "New")
        XCTAssertEqual(TakeRecovery.replacementTrackNames(in: [first, other, second]), ["Take L", "Take R"])
        XCTAssertTrue(TakeRecovery.replacementTrackNames(in: [other]).isEmpty)
    }

    private let saved = Date(timeIntervalSince1970: 1_000_000)

    private func later(_ seconds: Double) -> Date { saved.addingTimeInterval(seconds) }

    /// Only `<UUID>.caf` files written after the document, that the song does not hold, are lost
    /// takes — oldest first. An older file was let go on purpose (an Undo, a deleted region), an
    /// import keeps its own name, and a take the song names is not lost.
    func testALostTakeIsATakeFileNewerThanTheSongThatTheSongDoesNotName() throws {
        let kept = MediaID()
        var project = Project()
        try Command.addMedia(MediaFile(id: kept, name: "Take 1", path: "Media/\(kept).caf",
                                       frameCount: 48_000, sampleRate: 48_000)).apply(to: &project)
        let first = MediaID()
        let second = MediaID()
        let undone = MediaID()
        let files = [
            TakeRecovery.FolderFile(name: "\(second).caf", modified: later(9)),
            TakeRecovery.FolderFile(name: "\(kept).caf", modified: later(5)),
            TakeRecovery.FolderFile(name: "\(undone).caf", modified: later(-60)),
            TakeRecovery.FolderFile(name: "\(first).caf", modified: later(3)),
            TakeRecovery.FolderFile(name: "drums.wav", modified: later(4)),
            TakeRecovery.FolderFile(name: "not-a-uuid.caf", modified: later(4)),
        ]
        let found = TakeRecovery.orphans(in: project, files: files, documentModified: saved)
        XCTAssertEqual(found.map(\.id), [first, second])
        XCTAssertEqual(found.map(\.path), ["Media/\(first).caf", "Media/\(second).caf"])
        XCTAssertEqual(TakeRecovery.orphans(in: project, files: files, documentModified: nil).map(\.id),
                       [undone, first, second], "without a document date every lost-looking take counts")
    }

    /// The takes come back on one new audio track, back to back from the start, as one list of
    /// commands the door accepts; a take without a usable length is left out.
    func testLostTakesComeBackOnOneNewTrackBackToBack() throws {
        var project = Project()
        try Command.setTempo(bpm: 120).apply(to: &project)
        let first = TakeRecovery.Take(id: MediaID(), path: "Media/a.caf", frameCount: 96_000, sampleRate: 48_000)
        let empty = TakeRecovery.Take(id: MediaID(), path: "Media/b.caf", frameCount: 0, sampleRate: 48_000)
        let second = TakeRecovery.Take(id: MediaID(), path: "Media/c.caf", frameCount: 44_100, sampleRate: 44_100)
        let track = TrackID()
        let commands = try XCTUnwrap(TakeRecovery.commands(for: project, takes: [first, empty, second], track: track))
        for command in commands { try command.apply(to: &project) }

        let recovered = try XCTUnwrap(project.tracks.first { $0.id == track })
        XCTAssertEqual(recovered.kind, .audio)
        XCTAssertEqual(recovered.name, TakeRecovery.trackName)
        XCTAssertEqual(recovered.regions.map(\.media), [first.id, second.id])
        XCTAssertEqual(recovered.regions.first?.start, 0)
        XCTAssertEqual(recovered.regions.last?.start, project.tempoMap.tick(atSeconds: 2), "after two seconds of the first take")
        XCTAssertEqual(project.media.map(\.name), ["Recovered Take 1", "Recovered Take 2"])
        XCTAssertNil(project.mediaFile(empty.id))

        XCTAssertNil(TakeRecovery.commands(for: project, takes: [empty]), "nothing usable, nothing to do")
        XCTAssertNil(TakeRecovery.commands(for: project, takes: [first]), "a take the song holds now is not added twice")
    }

    /// A second recovery goes on a track of a name of its own, "Recovered Takes 2", not beside a
    /// second "Recovered Takes".
    func testASecondRecoveryTakesATrackOfItsOwnName() throws {
        var project = Project()
        try Command.addTrack(id: TrackID(), name: TakeRecovery.trackName, kind: .audio, index: nil).apply(to: &project)
        let take = TakeRecovery.Take(id: MediaID(), path: "Media/a.caf", frameCount: 48_000, sampleRate: 48_000)
        let track = TrackID()
        for command in try XCTUnwrap(TakeRecovery.commands(for: project, takes: [take], track: track)) {
            try command.apply(to: &project)
        }
        XCTAssertEqual(project.track(track)?.name, "Recovered Takes 2")
    }
}

extension TakeRecoveryTests {
    /// Take A was lost in a crash. While it is read, take B is recorded, lands and is saved: that save
    /// is newer than A's file. A still comes back, once, and not again after an Undo.
    func testATakeRecordedDuringTheScanDoesNotHideTheLostOne() throws {
        let a = MediaID(), b = MediaID(), broken = MediaID()
        func path(_ id: MediaID) -> String { "Media/\(id).caf" }
        func file(_ id: MediaID, _ time: Double) -> TakeRecovery.FolderFile {
            .init(name: "\(id).caf", modified: Date(timeIntervalSince1970: time))
        }
        func take(_ id: MediaID) -> TakeRecovery.Take { .init(id: id, path: path(id), frameCount: 48_000, sampleRate: 48_000) }
        var song = Project()
        var written = [a: 20.0, broken: 21.0]
        func files() -> [TakeRecovery.FolderFile] { written.map { file($0.key, $0.value) } }
        let saved = Date(timeIntervalSince1970: 10)
        var found = TakeRecovery.Found(TakeRecovery.orphans(in: song, files: files(), documentModified: saved).map(\.path))
        XCTAssertEqual(found.paths, [path(a), path(broken)])

        // B is on its way when the scan ends: nothing goes on the song, and nothing is forgotten.
        written[b] = 30
        found.finished([take(a)])
        XCTAssertEqual(found.ready(whileOthersLand: true), [])
        XCTAssertEqual(found.paths, [path(a)], "a file no take can be read from is not waited for")

        // B lands, and the song is written at 40. The save keeps A newer, so even an end of the app
        // right here loses nothing: the next start finds it.
        for command in try XCTUnwrap(TakeRecovery.commands(for: song, takes: [take(b)])) { try command.apply(to: &song) }
        for kept in found.paths { XCTAssertEqual(kept, path(a)); written[a] = 41 }
        let next = TakeRecovery.orphans(in: song, files: files(), documentModified: Date(timeIntervalSince1970: 40))
        XCTAssertEqual(next.map(\.id), [a])

        // Without a restart it goes on the song as soon as B has landed.
        let ready = found.ready(whileOthersLand: false)
        XCTAssertEqual(ready, [take(a)])
        for command in try XCTUnwrap(TakeRecovery.commands(for: song, takes: ready)) { try command.apply(to: &song) }
        found.restored()
        XCTAssertEqual(Set(song.media.map(\.id)), [a, b])
        XCTAssertEqual(found.ready(whileOthersLand: false), [], "never twice")
        XCTAssertEqual(found.paths, [], "let go by Undo now, the next save makes it older, and it stays gone")
        XCTAssertNil(TakeRecovery.commands(for: song, takes: ready))
    }

    func testOffGridRecoveredFilesNeverPlayOverThePreviousTail() async throws {
        let takes = [48_024, 1, 25, 2_000, 1].enumerated().map { index, frames in
            TakeRecovery.Take(id: MediaID(), path: "Media/\(index).caf", frameCount: frames, sampleRate: 48_000)
        }
        try await MainActor.run {
            let empty = Project(tempo: 120)
            let store = ProjectStore(project: empty)
            let commands = try XCTUnwrap(TakeRecovery.commands(for: empty, takes: takes))
            try store.perform(commands, title: "Recover Takes")
            let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            let regions = try XCTUnwrap(reopened.tracks.first?.regions)
            // Tick 1923 renders at sample 48074, one frame short of the third take's end.
            let time = TimeConversion(tempoMap: reopened.tempoMap, sampleRate: 48_000)
            XCTAssertEqual(time.sample(at: 1923), 48_074)
            XCTAssertEqual(regions.map(\.start), [0, 1921, 1922, 1924, 2004])
            XCTAssertEqual(regions.map(\.length), takes.map(\.frameCount))
            XCTAssertEqual(regions.map(\.media), takes.map(\.id))
            store.undo()
            XCTAssertEqual(store.project, empty)
        }
    }

    func testRecoveryUsesThePlacedStartAcrossRampsAndRateChanges() throws {
        var song = Project(tempo: 93, tempoChanges: [TempoChange(tick: 3840, bpm: 161, curve: .linear),
                                                      TempoChange(tick: 7200, bpm: 125)])
        let rates = [44_100.0, 48_000, 96_000, 44_100, 48_000, 48_000]
        let takes = rates.enumerated().map { index, rate in
            TakeRecovery.Take(id: MediaID(), path: "Media/\(index).caf", frameCount: Int(rate) + 1, sampleRate: rate)
        }
        let commands = try XCTUnwrap(TakeRecovery.commands(for: song, takes: takes))
        for command in commands { try command.apply(to: &song) }
        let regions = try XCTUnwrap(song.tracks.first?.regions)
        XCTAssertEqual(regions.count, takes.count)
        for (index, pair) in zip(regions, regions.dropFirst()).enumerated() {
            let time = TimeConversion(tempoMap: song.tempoMap, sampleRate: rates[index])
            let end = time.sample(at: pair.0.start) + Int64(pair.0.length)
            XCTAssertGreaterThanOrEqual(time.sample(at: pair.1.start), end)
            let seconds = time.seconds(at: pair.0.start) + Double(takes[index].frameCount) / rates[index]
            XCTAssertGreaterThanOrEqual(time.seconds(at: pair.1.start).nextUp, seconds)
            XCTAssertTrue(time.sample(at: pair.1.start - 1) < end || time.seconds(at: pair.1.start - 1).nextUp < seconds)
        }
    }

    func testRecoveryRechecksTheRendererAtAnInexactGridLine() throws {
        var song = Project(tempo: 120)
        let takes = [6_146_050, 54_900, 512].enumerated().map { index, frames in
            TakeRecovery.Take(id: MediaID(), path: "Media/\(index).caf", frameCount: frames, sampleRate: 48_000)
        }
        for command in try XCTUnwrap(TakeRecovery.commands(for: song, takes: takes)) { try command.apply(to: &song) }
        let regions = try XCTUnwrap(song.tracks.first?.regions)
        let time = TimeConversion(tempoMap: song.tempoMap, sampleRate: 48_000)
        XCTAssertEqual(regions.count, 3)
        for (left, right) in zip(regions, regions.dropFirst()) {
            XCTAssertGreaterThanOrEqual(time.sample(at: right.start), time.sample(at: left.start) + Int64(left.length))
        }
    }

    func testRoundingNearSongLimitDoesNotRefuseAPreviouslyRecoverableBatch() throws {
        var song = Project(tempo: 120)
        let frames = Int(MusicalTime.maximumTick) * 25
        let takes = [frames - 1, 1, 512].enumerated().map { index, count in
            TakeRecovery.Take(id: MediaID(), path: "Media/\(index).caf", frameCount: count, sampleRate: 48_000)
        }
        for command in try XCTUnwrap(TakeRecovery.commands(for: song, takes: takes)) { try command.apply(to: &song) }
        XCTAssertEqual(song.tracks.first?.regions.map(\.media), takes.map(\.id))
        XCTAssertEqual(song.tracks.first?.regions.last?.start, MusicalTime.maximumTick)
    }

    func testCaseDistinctFilesWithOneUUIDDoNotBlockTheRestOfRecovery() throws {
        let uuid = "AB12AB12-AB12-4B12-8B12-AB12AB12AB12"
        let names = [uuid, uuid.lowercased(), MediaID().description]
        let listed = names.enumerated().map {
            TakeRecovery.FolderFile(name: "\($0.element).caf", modified: later(Double($0.offset + 1)))
        }
        var project = Project()
        let takes = TakeRecovery.orphans(in: project, files: listed, documentModified: saved).map {
            TakeRecovery.Take(id: $0.id, path: $0.path, frameCount: 48_000, sampleRate: 48_000)
        }
        XCTAssertEqual(takes.count, 3)
        let commands = try XCTUnwrap(TakeRecovery.commands(for: project, takes: takes))
        for command in commands { try command.apply(to: &project) }
        XCTAssertEqual(project.media.map(\.path), names.map { "Media/\($0).caf" })
        XCTAssertEqual(Set(project.media.map(\.id)).count, 3)
        XCTAssertEqual(project.media.first?.id, takes.first?.id)
        XCTAssertEqual(project.tracks.first?.regions.map(\.media), project.media.map(\.id))
        XCTAssertNil(TakeRecovery.commands(for: project, takes: takes))
    }

    func testRechecksPathsAfterScanAndOnlyRecoversEachFileOnce() throws {
        let first = TakeRecovery.Take(id: MediaID(), path: "Media/a.caf", frameCount: 48_000, sampleRate: 48_000)
        let second = TakeRecovery.Take(id: MediaID(), path: "Media/b.caf", frameCount: 48_000, sampleRate: 48_000)
        var project = Project()
        try Command.addMedia(MediaFile(id: MediaID(), name: "Imported", path: first.path,
                                       frameCount: 48_000, sampleRate: 48_000)).apply(to: &project)
        let commands = try XCTUnwrap(TakeRecovery.commands(for: project, takes: [first, second, second]))
        for command in commands { try command.apply(to: &project) }
        XCTAssertEqual(project.media.map(\.path), [first.path, second.path])
        XCTAssertEqual(project.tracks.first?.regions.map(\.media), [second.id])
        XCTAssertEqual(project.media.last?.name, TakeRecovery.takeName)
        XCTAssertNil(TakeRecovery.commands(for: project, takes: [first]))
    }
}
