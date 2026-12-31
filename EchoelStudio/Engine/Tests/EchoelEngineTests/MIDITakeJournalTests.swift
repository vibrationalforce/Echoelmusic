import EchoelCore
import Foundation
import XCTest
@testable import EchoelEngine

/// The safety copy of a running MIDI take: what an app that ended first leaves behind is the take.
final class MIDITakeJournalTests: XCTestCase {
    private let rate = 48_000.0
    private let quarter: Int64 = 24_000                       // at 120 BPM

    private func song() throws -> (project: Project, track: TrackID) {
        var project = Project(tempo: 120)
        let track = TrackID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        return (project, track)
    }

    private func head(_ track: TrackID, loop: Range<Tick>? = nil, tempo: TempoMap = TempoMap(bpm: 120),
                      meter: MeterMap = MeterMap(signature: .common)) -> MIDITakeJournal.Head {
        .init(track: track, start: .init(sample: 0, played: 0), latency: 480, rest: 0, sampleRate: rate, loop: loop,
              videoPads: false, hostedInstrument: false, builtInSynth: true, tempo: tempo, meter: meter)
    }

    /// One note per quarter with its release an eighth later, a bend by owner, a wheel, a pedal and a controller.
    private func played(_ count: Int) -> [LoopRecording.Event] {
        (0..<count).flatMap { (index: Int) -> [LoopRecording.Event] in
            let at = Int64(index) * quarter + 480
            let on = LoopRecording.Moment(sample: at, played: at, generation: 3)
            let off = LoopRecording.Moment(sample: at + 12_000, played: at + 12_000, generation: 3)
            let pitch = UInt8(48 + index % 24), owner = UInt64(index + 1) << 40
            return [.init(moment: on, status: 0x90, data1: pitch, data2: 100, owner: owner, source: 2),
                    .init(moment: on, status: 0, data1: pitch, data2: 0, owner: owner, noteControl: .bend(0x9000_0000), source: 2),
                    .init(moment: on, status: 0xE0, data1: 5, data2: 70, source: 2),
                    .init(moment: on, status: 0xB0, data1: 64, data2: 127, source: 2),
                    .init(moment: off, status: 0xB0, data1: 64, data2: 0, source: 2),
                    .init(moment: off, status: 0x80, data1: pitch, data2: 0, source: 2)]
        }
    }

    /// A finger's bend stands for semitones of its own zone: read back over another range it is another pitch.
    func testABendComesBackWithTheRangeItWasPlayedOver() async throws {
        let song = try song()
        var events = played(5)
        for (index, range) in [nil, 1, 12, 48, 96].enumerated() {
            events[index * 6 + 1].noteControl = .bend(0x9000_0000 + UInt32(index), range: range)
        }
        let end = 5 * quarter, take = try await readBack(events, head: head(song.track), end: end)
        XCTAssertEqual(take.events, events)
        XCTAssertFalse(take.isTorn)
        var restored = song.project
        for command in take.commands(in: restored, clip: ClipID()) { try command.apply(to: &restored) }
        let ranges = clips(restored, song.track).flatMap(\.notes).sorted { $0.start < $1.start }.map { $0.pitchBends?.first?.range }
        XCTAssertEqual(ranges, [nil, 1, 12, 48, 96])
    }

    private func file() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).miditake")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func write(_ events: [LoopRecording.Event], head: MIDITakeJournal.Head, blocks: Int = 7, wraps: [Int64] = [],
                       end: Int64? = nil) async throws -> URL {
        let url = file()
        let writer = try MIDITakeJournal.Writer(url: url, head: head)
        let size = (events.count + blocks - 1) / blocks
        for start in stride(from: 0, to: events.count, by: size) {
            let part = Array(events[start..<Swift.min(start + size, events.count)])
            let isLast = start + size >= events.count
            let now = isLast ? end.map { LoopRecording.Moment(sample: $0, played: $0, generation: 3) } : nil
            try await writer.append(part, wraps: isLast ? wraps : [], history: nil,
                                    upTo: now ?? part.last?.moment ?? .init(sample: 0, played: 0))
        }
        return url
    }

    private func readBack(_ events: [LoopRecording.Event], head: MIDITakeJournal.Head, blocks: Int = 7, wraps: [Int64] = [],
                          end: Int64? = nil) async throws -> MIDITakeJournal.Take {
        let url = try await write(events, head: head, blocks: blocks, wraps: wraps, end: end)
        return try XCTUnwrap(MIDITakeJournal.read(url))
    }

    private func clips(_ project: Project, _ track: TrackID) -> [Clip] { project.track(track)?.clips ?? [] }

    /// The song gets the very take it would have got from Stop.
    func testWhatIsReadIsTheTakeThatStopWouldHavePlaced() async throws {
        let song = try song()
        let events = played(16), end = 16 * quarter
        let url = try await write(events, head: head(song.track), end: end)
        let take = try XCTUnwrap(MIDITakeJournal.read(url))
        XCTAssertEqual(take.head, head(song.track))
        XCTAssertEqual(take.events, events)
        XCTAssertFalse(take.isTorn)

        let time = TimeConversion(tempoMap: TempoMap(bpm: 120), sampleRate: rate)
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0), to: .init(sample: end, played: end, generation: 3),
                                              wraps: [], loop: nil, latency: 480, time: time, meter: MeterMap(signature: .common),
                                              builtInSynth: true, rest: 0)
        let id = ClipID()
        var stopped = song.project, recovered = song.project
        for command in LoopRecording.midiCommands(passes, track: song.track, in: song.project, firstClip: id) { try command.apply(to: &stopped) }
        for command in take.commands(in: song.project, clip: id) { try command.apply(to: &recovered) }
        let ours = try XCTUnwrap(clips(recovered, song.track).first), theirs = try XCTUnwrap(clips(stopped, song.track).first)
        XCTAssertEqual(ours.id, id)
        XCTAssertEqual(ours.notes.map { [$0.pitch, $0.velocity, Int($0.start), Int($0.length)] },
                       theirs.notes.map { [$0.pitch, $0.velocity, Int($0.start), Int($0.length)] })
        XCTAssertEqual(ours.notes.count, 16)
        XCTAssertTrue(ours.notes.allSatisfy { $0.pitchBends?.isEmpty == false })
        XCTAssertEqual(ours.length, theirs.length)
        XCTAssertEqual(ours.controls.count, theirs.controls.count)
        XCTAssertFalse(ours.controls.isEmpty)
        XCTAssertEqual(try Set(recovered.tracks.flatMap(\.placements).map(\.start)), try Set(stopped.tracks.flatMap(\.placements).map(\.start)))
        // A second time, as when the app ended between the save and the file's removal.
        XCTAssertTrue(take.commands(in: recovered, clip: id).isEmpty, "the song holds it already")
    }

    /// Cut off at every byte: never a crash, never a note that was not played, and all whole blocks stay.
    func testATakeTornAnywhereKeepsEveryWholeBlock() async throws {
        let song = try song()
        let events = played(6)
        let whole = try Data(contentsOf: try await write(events, head: head(song.track), blocks: 6))
        var best = 0
        for length in 0..<whole.count {
            guard let take = MIDITakeJournal.read(whole.prefix(length)) else {
                XCTAssertEqual(best, 0, "a longer file reads no less")
                continue
            }
            XCTAssertEqual(take.events, Array(events.prefix(take.events.count)), "byte \(length)")
            XCTAssertGreaterThanOrEqual(take.events.count, best)
            best = take.events.count
            var project = song.project
            for command in take.commands(in: project, clip: ClipID()) { try command.apply(to: &project) }
            try project.validate()
        }
        XCTAssertEqual(best, events.count, "only the last progress is missing")
    }

    /// Any byte altered ends the reading there, or changes nothing; it never crashes and never makes a song that cannot be saved.
    func testAnAlteredFileIsNeverTrusted() async throws {
        let song = try song()
        let events = played(3)
        let whole = try Data(contentsOf: try await write(events, head: head(song.track), blocks: 3))
        for index in whole.indices {
            for mask in [UInt8(0x01), 0x80, 0xFF] {
                var altered = whole
                altered[index] ^= mask
                guard let take = MIDITakeJournal.read(altered) else { continue }
                XCTAssertEqual(take.events, Array(events.prefix(take.events.count)), "byte \(index)")
            }
        }
        XCTAssertNil(MIDITakeJournal.read(Data()))
        XCTAssertNil(MIDITakeJournal.read(file()), "no file")
    }

    /// A file made on purpose, with checksums that hold and numbers no take has.
    func testNumbersNoTakeHasAreRefused() async throws {
        let song = try song()
        let far = LoopRecording.Moment(sample: .max, played: .max, generation: .max)
        let events: [LoopRecording.Event] = [.init(moment: .init(sample: 480, played: 480), status: 0x90, data1: 60, data2: 90),
                                             .init(moment: far, status: 0x80, data1: 60, data2: 0)]
        let take = try await readBack(events, head: head(song.track), blocks: 2)
        XCTAssertTrue(take.isTorn)
        XCTAssertEqual(take.events.count, 1)
        for wrong in [Double.infinity, 0, 1e12] {
            var bad = head(song.track)
            bad.sampleRate = wrong
            let url = file()
            guard (try? MIDITakeJournal.Writer(url: url, head: bad)) != nil else { continue }
            XCTAssertNil(MIDITakeJournal.read(url), "\(wrong) Hz")
        }
    }

    /// Loop record: the passes, the tempo maps and the meter come back as they were.
    func testLoopPassesTempoAndMeterComeBack() async throws {
        let song = try song()
        let bar = MusicalTime.ticksPerBar(.common)
        let tempo = TempoMap(bpm: 120, changes: [TempoChange(tick: 8 * bar, bpm: 97.3), TempoChange(tick: 12 * bar, bpm: 141.7, curve: .linear)])
        let meter = MeterMap(signature: TimeSignature(3, 4), changes: [TimeSignatureChange(tick: 6 * 2_880, signature: TimeSignature(7, 8))])
        let read = try await readBack(played(2), head: head(song.track, loop: 0..<bar, tempo: tempo, meter: meter))
        XCTAssertEqual(read.head.tempo, tempo)
        XCTAssertEqual(read.head.meter, meter)

        let wrap = 8 * quarter              // two bars, the shortest loop a take is cut into passes over
        let events = (0..<16).flatMap { (index: Int) -> [LoopRecording.Event] in
            let at = Int64(index) * quarter + 480
            return [.init(moment: .init(sample: at % wrap, played: at), status: 0x90, data1: UInt8(60 + index), data2: 100),
                    .init(moment: .init(sample: (at + 6_000) % wrap, played: at + 6_000), status: 0x80, data1: UInt8(60 + index), data2: 0)]
        }
        let take = try await readBack(events, head: head(song.track, loop: 0..<(2 * bar)), wraps: [wrap], end: 2 * wrap)
        var project = song.project
        for command in take.commands(in: project, clip: ClipID()) { try command.apply(to: &project) }
        XCTAssertEqual(clips(project, song.track).map { $0.notes.map(\.pitch).sorted() }, [Array(60..<68), Array(68..<76)])
    }

    /// The tempo moves under a running take (a followed clock): each map is written once and read in order.
    func testTempoChangesDuringTheTakeAreWrittenOnce() async throws {
        let song = try song()
        let url = file()
        let writer = try MIDITakeJournal.Writer(url: url, head: head(song.track))
        var entries: [(generation: UInt64, time: TimeConversion)] = []
        for (index, bpm) in [120.0, 121.5, 119.25].enumerated() {
            entries.append((UInt64(index + 3), TimeConversion(tempoMap: TempoMap(bpm: bpm), sampleRate: rate)))
            try await writer.append([], wraps: [], history: .init(entries: entries), upTo: .init(sample: 10, played: Int64(index + 10)))
        }
        let take = try XCTUnwrap(MIDITakeJournal.read(url))
        XCTAssertEqual(take.history.entries.map(\.generation), entries.map(\.generation))
        XCTAssertEqual(take.history.entries.map(\.time), entries.map(\.time))
        XCTAssertEqual(take.end.played, 12)
    }

    func testTheFileIsNamedAfterTheTakesFirstClip() {
        let clip = ClipID()
        XCTAssertEqual(MIDITakeJournal.clip(ofFile: MIDITakeJournal.fileName(for: clip)), clip)
        for other in ["\(clip).caf", "\(clip)", "x.miditake", ".miditake", ""] { XCTAssertNil(MIDITakeJournal.clip(ofFile: other), other) }
    }

    /// The track was deleted meanwhile: the take gets one of its own, as at Stop.
    func testATakeWhoseTrackIsGoneGetsItsOwn() async throws {
        let song = try song()
        let take = try await readBack(played(8), head: head(TrackID()))
        var project = song.project
        for command in take.commands(in: project, clip: ClipID()) { try command.apply(to: &project) }
        XCTAssertEqual(project.tracks.count, 2)
        XCTAssertEqual(project.tracks.last?.clips.first?.notes.count, 8)
    }

    /// A copy that is full ends there and says so: a small part after a large one leaves no hole.
    func testAFullCopyEndsInsteadOfGettingAHole() async throws {
        let (_, track) = try song(), url = file(), events = played(200)
        let writer = try MIDITakeJournal.Writer(url: url, head: head(track), limit: 6_000)
        var kept = 0, refusals = 0
        for size in [60, 600, 6, 6] {
            let part = Array(events[kept..<Swift.min(kept + size, events.count)])
            do {
                try await writer.append(part, wraps: [], history: nil, upTo: .init(sample: 1, played: 1))
                XCTAssertEqual(refusals, 0, "nothing follows what is missing")
                kept += part.count
            } catch { refusals += 1 }
        }
        XCTAssertEqual(refusals, 3)
        let take = try XCTUnwrap(MIDITakeJournal.read(url))
        XCTAssertEqual(take.events, Array(events[..<60]))
        XCTAssertFalse(take.isTorn)
    }
}
