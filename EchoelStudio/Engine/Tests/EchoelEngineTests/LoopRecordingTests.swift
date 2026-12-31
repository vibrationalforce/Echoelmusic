import EchoelCore
import EchoelDSP
import Foundation
import Synchronization
import XCTest
@testable import EchoelEngine

/// Loop record: a take that runs through the loop's wraps becomes one take per pass in the track's
/// take folder, the newest sounding. One bar at 120 BPM is two seconds, 96 000 frames at 48 kHz; the
/// loop the musician records over is four bars, 384 000 frames.
final class LoopRecordingTests: XCTestCase {

    func testOneBarHeldNoteEndsAtWrapWithOrWithoutRelease() throws {
        for release in [false, true] {
            var events = [note(60, at: 72_000, sample: 72_000, on: true)]
            if release { events.append(note(60, at: 97_000, sample: 1_000, on: false)) }
            let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
                to: .init(sample: 12_000, played: 108_000), wraps: [96_000], loop: 0..<bar,
                latency: 0, time: time, meter: meter)
            XCTAssertEqual(passes.count, 1)
            let n = try XCTUnwrap(passes.first?.notes.first)
            XCTAssertEqual(n.start, 2_880)
            XCTAssertEqual(n.length, 960)
        }
    }

    func testOneBarOverdubKeepsBothStrikesAcrossSeveralWraps() throws {
        let events = [note(60, at: 72_000, sample: 72_000, on: true),
                      note(60, at: 96_200, sample: 200, on: false),
                      note(60, at: 198_000, sample: 6_000, on: true),
                      note(60, at: 210_000, sample: 18_000, on: false)]
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
            to: .init(sample: 24_000, played: 216_000), wraps: [96_000, 192_000],
            loop: 0..<bar, latency: 600, time: time, meter: meter)
        XCTAssertEqual(passes.count, 1)
        let notes = try XCTUnwrap(passes.first?.notes)
        XCTAssertEqual(notes.map(\.start), [216, 2_856])
        XCTAssertEqual(notes.map(\.length), [480, 968])
    }

    private let rate = 48_000.0
    private let bar: Tick = 3_840
    private let barFrames = 96_000
    private let loopFrames = 384_000
    private var loop: Range<Tick> { 0..<(4 * bar) }
    private var time: TimeConversion { TimeConversion(bpm: 120, sampleRate: rate) }
    private var meter: MeterMap { Project(tempo: 120).meterMap }

    private func audioSong(frameCount: Int) throws -> (project: Project, track: TrackID, media: MediaFile) {
        var project = Project(tempo: 120)
        let track = TrackID()
        try Command.addTrack(id: track, name: "Vocal", kind: .audio, index: nil).apply(to: &project)
        let media = MediaFile(name: "Take 1", path: "Media/take.caf", frameCount: frameCount, sampleRate: rate)
        try Command.addMedia(media).apply(to: &project)
        return (project, track, media)
    }

    private func apply(_ commands: [Command], to project: inout Project) throws {
        for command in commands { try command.apply(to: &project) }
    }

    func testSongGrowthDuringTakeKeepsWrapsNotesAndAudioOnTheOriginalFourBars() throws {
        let captured = LoopRecording.Capture(loop: loop)
        let eightBars = 0..<(8 * bar)
        let playing = try XCTUnwrap(LoopRecording.playedLoop(region: nil, song: eightBars, capture: captured))
        let period = time.sample(at: playing.upperBound)
        // Duplicate the song just after the first wrap, then play two more passes.
        let wrap = Int64(loopFrames)
        let wraps = [wrap, wrap + period, wrap + 2 * period]
        let end = 3 * Int64(loopFrames) + 48_000
        // At bars six and eight after the first wrap, both attacks used to land on its last tick.
        let first = Int64(loopFrames + 5 * barFrames)
        let second = first + 2 * Int64(barFrames)
        let events = [note(60, at: first, sample: (first - wrap) % period, on: true),
                      note(60, at: first + 12_000, sample: (first + 12_000 - wrap) % period, on: false),
                      note(62, at: second, sample: (second - wrap) % period, on: true),
                      note(62, at: second + 12_000, sample: (second + 12_000 - wrap) % period, on: false)]
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
            to: .init(sample: (end - wrap) % period, played: end), wraps: wraps.filter { $0 <= end },
            loop: captured.loop, latency: 0, time: time, meter: meter)
        let starts = passes.flatMap { pass in pass.notes.map { pass.start + $0.start } }
        XCTAssertEqual(starts, [bar, 3 * bar])
        let audio = LoopRecording.audioPasses(frameCount: Int(end), startSample: 0, startPlayed: 0,
            latency: 0, wraps: wraps.filter { $0 <= end }, loop: captured.loop, time: time, meter: meter)
        XCTAssertEqual(audio.map(\.length), [loopFrames, loopFrames, loopFrames, 48_000])
        XCTAssertEqual(playing, loop)
        XCTAssertEqual(LoopRecording.playedLoop(region: nil, song: eightBars, capture: nil), eightBars)
    }

    func testFreeTakeNeverStartsLoopingAndCapturedSpanSurvivesUndo() {
        let short = 0..<bar
        XCTAssertNil(LoopRecording.playedLoop(region: nil, song: loop, capture: .init(loop: nil)))
        XCTAssertEqual(LoopRecording.playedLoop(region: nil, song: short, capture: .init(loop: loop)), loop)
        let drawn = bar..<(3 * bar)
        XCTAssertEqual(LoopRecording.playedLoop(region: drawn, song: loop, capture: nil), drawn)
        XCTAssertEqual(LoopRecording.playedLoop(region: nil, song: loop, capture: .init(loop: drawn)), drawn)
    }

    // MARK: - The render thread reports its wraps

    func testTheCoreReportsEachWrapOnTheClockThatNeverJumps() {
        let core = EngineCore(sampleRate: rate)
        core.setClickEnabled(false)
        let project = Project(tempo: 120)
        var slots = SlotAssigner(capacity: core.slotCapacity)
        slots.update(for: project)
        core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                    sampleRate: rate, generation: 1, samples: [:]))
        core.setLoop(loop)
        core.setReportsLoopWraps(true)
        core.play()
        var left = [Float](repeating: 0, count: 256), right = [Float](repeating: 0, count: 256)
        let blocks = (loopFrames * 7 / 2) / 256
        for _ in 0..<blocks {
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    core.render(frameCount: 256, left: lp, right: rp)
                }
            }
        }
        XCTAssertEqual(core.playedFrames, Int64(blocks * 256), "the played frames run on through every wrap")
        XCTAssertLessThan(core.positionSample, Int64(loopFrames), "the playhead stays inside the loop")
        XCTAssertEqual(core.takeLoopWraps(), [384_000, 768_000, 1_152_000], "each wrap on its exact frame")
        core.setReportsLoopWraps(false)
    }

    // MARK: - Audio

    func testThreePassesAreThreeTakesOfOneFileInOneFolderTheNewestSounding() throws {
        let frames = 3 * loopFrames
        let passes = LoopRecording.audioPasses(frameCount: frames, startSample: 0, startPlayed: 0, latency: 0,
                                               wraps: [384_000, 768_000], loop: loop, time: time, meter: meter)
        XCTAssertEqual(passes.map(\.offset), [0, 384_000, 768_000], "one file, three offsets")
        XCTAssertEqual(passes.map(\.length), [384_000, 384_000, 384_000])
        XCTAssertEqual(passes.map(\.start), [0, 0, 0], "each pass on the loop's start")

        var (project, track, media) = try audioSong(frameCount: frames)
        try apply(LoopRecording.audioCommands(passes, media: media, track: track), to: &project)
        let held = try XCTUnwrap(project.track(track))
        XCTAssertEqual(held.regions.count, 3)
        XCTAssertEqual(Set(held.regions.map(\.media)), [media.id], "no new file")
        XCTAssertEqual(held.takeGroups.count, 1, "one folder")
        let group = try XCTUnwrap(held.takeGroups.first)
        XCTAssertEqual(group.takes.count, 3)
        let newest = try XCTUnwrap(held.regions.first { $0.offset == 768_000 })
        XCTAssertEqual(group.takes.last, newest.id.rawValue, "the newest pass is the bottom lane")
        XCTAssertEqual(group.comp, [CompSegment(start: 0, end: 4 * bar, take: newest.id.rawValue)], "the newest sounds")
    }

    func testANewSongRecordsOneRegionAsBefore() throws {
        // A new song loops one bar (`Arranging.songLoop`); even had it wrapped, the take is one region.
        let fresh = Project(tempo: 120)
        let oneBar = Arranging.songLoop(songEnd: 0, meter: fresh.meterMap)
        XCTAssertEqual(oneBar, 0..<bar)
        XCTAssertFalse(LoopRecording.recordsPasses(over: oneBar, meter: fresh.meterMap))
        let frames = 3 * barFrames
        let passes = LoopRecording.audioPasses(frameCount: frames, startSample: 0, startPlayed: 0, latency: 0,
                                               wraps: [96_000, 192_000], loop: oneBar, time: time, meter: meter)
        XCTAssertEqual(passes, [LoopRecording.AudioPass(start: 0, offset: 0, length: frames)])
        var (project, track, media) = try audioSong(frameCount: frames)
        try apply(LoopRecording.audioCommands(passes, media: media, track: track), to: &project)
        XCTAssertEqual(project.track(track)?.regions.count, 1, "one region")
        XCTAssertEqual(project.track(track)?.takeGroups.count, 0, "no folder")
    }

    func testAMIDITakeOverAOneBarBeatOverdubsIntoOneClip() {
        let events = [note(60, at: 24_000, sample: 24_000, on: true), note(60, at: 30_000, sample: 30_000, on: false),
                      note(62, at: 96_000 + 48_000, sample: 48_000, on: true), note(62, at: 96_000 + 60_000, sample: 60_000, on: false)]
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
                                              to: .init(sample: 90_000, played: 186_000), wraps: [96_000],
                                              loop: 0..<bar, latency: 0, time: time, meter: meter)
        XCTAssertEqual(passes.count, 1, "both passes in one clip, on the same bar")
        XCTAssertEqual(passes.first?.notes.map(\.pitch), [60, 62])
    }

    func testAMIDITakeRunsFreelyOnlyOnASongThatPlaysNothingYet() {
        let oneBar = 0..<bar
        XCTAssertTrue(LoopRecording.midiTakeRunsFreely(songSounds: false, recordsPasses: false), "a first take on a new song")
        XCTAssertFalse(LoopRecording.midiTakeRunsFreely(songSounds: true, recordsPasses: false),
                       "over a one-bar beat it overdubs, as before")
        XCTAssertFalse(LoopRecording.midiTakeRunsFreely(songSounds: false, recordsPasses: true),
                       "over an empty loop of two bars or more it is loop record")
        XCTAssertFalse(LoopRecording.loopRuns(isOn: true, freeTake: false, freeMIDITake: true, over: oneBar, meter: meter,
                                              timecodeRuns: false),
                       "the one-bar loop of an empty song rests under the first MIDI take")
        XCTAssertFalse(LoopRecording.loopRuns(isOn: true, freeTake: false, freeMIDITake: true, over: loop, meter: meter,
                                              timecodeRuns: false),
                       "and keeps resting when an edit during the take makes the song four bars long")
        XCTAssertTrue(LoopRecording.loopRuns(isOn: true, freeTake: false, over: loop, meter: meter, timecodeRuns: false),
                      "without a free take a four-bar loop runs")
        // With the loop resting the take is one pass: no wrap, every note where it was played.
        let events = [note(60, at: 24_000, sample: 24_000, on: true), note(60, at: 30_000, sample: 30_000, on: false),
                      note(62, at: 1_440_000, sample: 1_440_000, on: true), note(62, at: 1_452_000, sample: 1_452_000, on: false)]
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
                                              to: .init(sample: 1_536_000, played: 1_536_000), wraps: [],
                                              loop: nil, latency: 0, time: time, meter: meter)
        XCTAssertEqual(passes.count, 1)
        XCTAssertEqual(passes.first?.notes.map(\.start), [time.tick(atSample: 24_000), time.tick(atSample: 1_440_000)],
                       "the second note stays in bar 16, not folded into bar 1")
        XCTAssertGreaterThanOrEqual(passes.first?.length ?? 0, 16 * bar)
    }

    func testAFourBarLoopRecordsPassesAndTwoBarsIsTheThreshold() {
        XCTAssertTrue(LoopRecording.recordsPasses(over: loop, meter: meter))
        XCTAssertTrue(LoopRecording.recordsPasses(over: 0..<(2 * bar), meter: meter))
        XCTAssertFalse(LoopRecording.recordsPasses(over: 0..<(2 * bar - 1), meter: meter))
        XCTAssertFalse(LoopRecording.recordsPasses(over: nil, meter: meter))
    }

    func testTheLoopRestsUnderAShortAudioTakeAndWhileAChasedTimecodeRuns() {
        let short = 0..<bar
        XCTAssertTrue(LoopRecording.loopRuns(isOn: true, freeTake: false, over: short, meter: meter, timecodeRuns: false))
        XCTAssertFalse(LoopRecording.loopRuns(isOn: false, freeTake: false, over: loop, meter: meter, timecodeRuns: false))
        XCTAssertFalse(LoopRecording.loopRuns(isOn: true, freeTake: true, over: short, meter: meter, timecodeRuns: false),
                       "a first recording runs freely")
        XCTAssertTrue(LoopRecording.loopRuns(isOn: true, freeTake: true, over: loop, meter: meter, timecodeRuns: false),
                      "loop record")
        XCTAssertFalse(LoopRecording.loopRuns(isOn: true, freeTake: false, over: loop, meter: meter, timecodeRuns: true),
                       "the sender is the master")
        XCTAssertFalse(LoopRecording.loopRuns(isOn: true, freeTake: true, over: loop, meter: meter, timecodeRuns: true))
        XCTAssertTrue(LoopRecording.takeRecordsPasses(isOn: true, over: loop, meter: meter, timecodeRuns: false))
        XCTAssertFalse(LoopRecording.takeRecordsPasses(isOn: true, over: loop, meter: meter, timecodeRuns: true),
                       "no passes while the loop rests")
        XCTAssertFalse(LoopRecording.takeRecordsPasses(isOn: true, over: short, meter: meter, timecodeRuns: false))
    }

    func testTheLatencyMovesEveryCutByTheSameFrames() {
        let passes = LoopRecording.audioPasses(frameCount: 3 * loopFrames + 480, startSample: 0, startPlayed: 0,
                                               latency: 480, wraps: [384_000, 768_000], loop: loop, time: time,
                                               meter: meter)
        XCTAssertEqual(passes.map(\.offset), [480, 384_480, 768_480], "file frame wrap + latency was heard on bar 1")
        XCTAssertEqual(passes.map(\.length), [384_000, 384_000, 384_000])
    }

    func testAPassBegunMidLoopStartsWhereRecordWasPressed() {
        // Record pressed on beat 3 (48 000 frames in), the played clock already at 500 000.
        let passes = LoopRecording.audioPasses(frameCount: 336_000 + loopFrames, startSample: 48_000,
                                               startPlayed: 500_000, latency: 0, wraps: [100_000, 836_000], loop: loop,
                                               time: time, meter: meter)
        XCTAssertEqual(passes.map(\.start), [1_920, 0], "a wrap before the take is not one of its passes")
        XCTAssertEqual(passes.map(\.offset), [0, 336_000])
        XCTAssertEqual(passes.map(\.length), [336_000, 384_000])
    }

    func testAShortLastPassIsDropped() {
        // Stop 1 000 frames after the loop came round: far less than a quarter bar (24 000).
        let passes = LoopRecording.audioPasses(frameCount: 2 * loopFrames + 1_000, startSample: 0, startPlayed: 0,
                                               latency: 0, wraps: [384_000, 768_000], loop: loop, time: time,
                                               meter: meter)
        XCTAssertEqual(passes.map(\.offset), [0, 384_000], "the 1 000-frame pass is no take")
        let kept = LoopRecording.audioPasses(frameCount: 2 * loopFrames + 30_000, startSample: 0, startPlayed: 0,
                                             latency: 0, wraps: [384_000, 768_000], loop: loop, time: time,
                                             meter: meter)
        XCTAssertEqual(kept.map(\.length), [384_000, 384_000, 30_000], "past a quarter bar it stays")
    }

    /// A quarter bar over the loop's end, an eighth on either side: each part alone is too short for a
    /// pass, and the take came back as nothing, so its file was deleted. Every frame stays in the song.
    func testATakeWhoseEveryPassIsShortStaysWhole() async throws {
        let four: Range<Tick> = 0..<15_360, end: Int64 = 384_000
        for (before, after) in [(12_000, 12_000), (23_999, 23_999), (12_000, 1), (100, 23_999)] {
            for latency in [Int64(0), 480] {
                let frames = before + after
                let passes = LoopRecording.audioPasses(frameCount: frames, startSample: end - Int64(before) + latency,
                                                       startPlayed: end - Int64(before) + latency, latency: latency,
                                                       wraps: [end], loop: four, time: time, meter: meter)
                let kept = passes.map(\.length).reduce(0, +)
                XCTAssertGreaterThanOrEqual(kept, frames - 24, "\(before) + \(after), latency \(latency): under one tick at most")
                XCTAssertLessThan(passes.first?.offset ?? frames, 25, "the start goes to a tick, as in every take")
                XCTAssertEqual(passes.last.map { $0.offset + $0.length }, passes.isEmpty ? nil : (after > 24 ? frames : before))
            }
        }
        let (project, track, media) = try audioSong(frameCount: 24_000)
        var start = project
        start.media.removeAll()
        let empty = start
        let passes = LoopRecording.audioPasses(frameCount: 24_000, startSample: end - 12_000, startPlayed: end - 12_000,
                                               latency: 0, wraps: [end], loop: four, time: time, meter: meter)
        XCTAssertEqual(passes.map(\.start), [14_880, 0], "each part where it was played")
        let commands = [Command.addMedia(media)] + LoopRecording.audioCommands(passes, media: media, track: track)
        try await MainActor.run {
            let store = ProjectStore(project: empty)
            try store.perform(commands, title: "Loop Record")
            let recorded = store.project
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(recorded)), recorded, "opened again")
            store.undo()
            XCTAssertEqual(store.project, empty)
            store.redo()
            XCTAssertEqual(store.project, recorded)
        }
    }

    /// At the exact limit a part is a pass as before, and the short one beside it stays out.
    func testAtTheShortestPassTheOldRuleHolds() {
        let end: Int64 = 384_000
        for (before, expected) in [(24_000, [24_000]), (24_025, [24_025])] {
            let passes = LoopRecording.audioPasses(frameCount: before + 1_000, startSample: end - Int64(before),
                                                   startPlayed: end - Int64(before), latency: 0, wraps: [end],
                                                   loop: 0..<15_360, time: time, meter: meter)
            XCTAssertEqual(passes.map(\.length), expected)
        }
    }

    /// Stopped within the latency of the first beat: every frame was heard before the song began.
    func testATakeShorterThanTheLatencyIsKept() {
        for frames in [1_000, 9_600] {
            let passes = LoopRecording.audioPasses(frameCount: frames, startSample: 0, startPlayed: 0, latency: 9_600,
                                                   wraps: [], loop: nil, time: time, meter: meter)
            XCTAssertEqual(passes, [LoopRecording.AudioPass(start: 0, offset: 0, length: frames)])
        }
        XCTAssertEqual(LoopRecording.audioPasses(frameCount: 0, startSample: 0, startPlayed: 0, latency: 0, wraps: [],
                                                 loop: nil, time: time, meter: meter), [], "nothing recorded is no take")
    }

    /// The same take played on keys: a note on either side of the loop's end, in no file at all.
    func testMIDINotesOfAShortTakeOverTheLoopEndStay() {
        let end: Int64 = 384_000
        func moment(_ played: Int64) -> LoopRecording.Moment {
            LoopRecording.Moment(sample: played < end ? played : played - end, played: played)
        }
        let events = [(end - 10_000, UInt8(0x90), UInt8(60)), (end - 4_000, 0x80, 60), (end + 2_000, 0x90, 64), (end + 8_000, 0x80, 64)]
            .map { LoopRecording.Event(moment: moment($0.0), status: $0.1, data1: $0.2, data2: 100) }
        let passes = LoopRecording.midiPasses(events, from: moment(end - 12_000), to: moment(end + 12_000), wraps: [end],
                                              loop: 0..<15_360, latency: 0, time: time, meter: meter)
        XCTAssertEqual(passes.flatMap(\.notes).map(\.pitch).sorted(), [60, 64])
    }

    /// A key just before the loop's end, then a full pass: the first stays out as before, and is told.
    func testNotesOfAShortPassBesideAFullOneAreTold() {
        let end: Int64 = 384_000
        func moment(_ played: Int64) -> LoopRecording.Moment {
            LoopRecording.Moment(sample: played < end ? played : played - end, played: played)
        }
        let events = [(end - 10_000, UInt8(0x90), UInt8(60)), (end - 4_000, 0x80, 60), (end + 48_000, 0x90, 64), (end + 72_000, 0x80, 64)]
            .map { LoopRecording.Event(moment: moment($0.0), status: $0.1, data1: $0.2, data2: 100) }
        var left: [LoopRecording.MIDIPass] = []
        let passes = LoopRecording.midiPasses(events, from: moment(end - 12_000), to: moment(end + 300_000), wraps: [end],
                                              loop: 0..<15_360, latency: 0, time: time, meter: meter, leavingOut: { left.append($0) })
        XCTAssertEqual(passes.flatMap(\.notes).map(\.pitch), [64])
        XCTAssertEqual(left.flatMap(\.notes).map(\.pitch), [60])
    }

    func testATakeThatNeverWrappedIsOneRegionAsBefore() {
        let passes = LoopRecording.audioPasses(frameCount: 1_000, startSample: 24_000, startPlayed: 24_000, latency: 480,
                                               wraps: [], loop: loop, time: time, meter: meter)
        let placed = RecordingPlacement.place(startSample: 24_000, latency: 480, time: time)
        XCTAssertEqual(passes, [LoopRecording.AudioPass(start: placed.start, offset: placed.offset, length: 1_000 - placed.offset)],
                       "however short, a plain take is kept")
    }

    func testTheWholeLoopRecordIsOneUndoStep() async throws {
        let frames = 3 * loopFrames
        let (project, track, media) = try audioSong(frameCount: 0 + frames)
        var empty = project
        empty.media.removeAll()
        let start = empty
        let passes = LoopRecording.audioPasses(frameCount: frames, startSample: 0, startPlayed: 0, latency: 0,
                                               wraps: [384_000, 768_000], loop: loop, time: time, meter: meter)
        let commands = [Command.addMedia(media)] + LoopRecording.audioCommands(passes, media: media, track: track)
        try await MainActor.run {
            let store = ProjectStore(project: start)
            try store.perform(commands, title: "Loop Record")
            XCTAssertEqual(store.project.track(track)?.regions.count, 3)
            store.undo()
            XCTAssertEqual(store.project, start, "one undo takes every pass and the file")
            XCTAssertFalse(store.canUndo)
        }
    }

    func testLiveIsTheExportAndTheNewestPassIsHeard() throws {
        let frames = 3 * loopFrames
        let values = (0..<frames).map { (i: Int) -> Float in Float(i / 384_000 + 1) * 0.1 }
        let buffer = try XCTUnwrap(SampleBuffer(samples: values, sampleRate: rate))
        let passes = LoopRecording.audioPasses(frameCount: frames, startSample: 0, startPlayed: 0, latency: 0,
                                               wraps: [384_000, 768_000], loop: loop, time: time, meter: meter)
        var (project, track, media) = try audioSong(frameCount: frames)
        try apply(LoopRecording.audioCommands(passes, media: media, track: track), to: &project)
        let samples = [media.id: buffer]
        let export = OfflineRender.render(project, sampleRate: rate, tailSeconds: 0, ringOutSeconds: 0, samples: samples,
                                          frameCount: loopFrames)
        XCTAssertEqual(export.left[48_000], 0.3 * Float(0.5).squareRoot(), accuracy: 1e-5, "the third pass sounds")
        for block in [64, 256, 4_096] {
            XCTAssertEqual(live(project, samples, frames: loopFrames, block: block), export.left,
                           "block \(block): live is the export, sample for sample")
        }
    }

    private func live(_ project: Project, _ samples: [MediaID: SampleBuffer], frames: Int, block: Int) -> [Float] {
        let core = EngineCore(sampleRate: rate)
        core.setClickEnabled(false)
        var slots = SlotAssigner(capacity: core.slotCapacity)
        slots.update(for: project)
        core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                    sampleRate: rate, generation: 1, samples: samples))
        core.play()
        var left = [Float](repeating: 0, count: frames), right = [Float](repeating: 0, count: frames)
        var start = 0
        while start < frames {
            let n = Swift.min(block, frames - start)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    core.render(frameCount: n, left: lp + start, right: rp + start)
                }
            }
            start += n
        }
        return left
    }

    // MARK: - MIDI

    private func note(_ pitch: UInt8, at played: Int64, sample: Int64, on: Bool) -> LoopRecording.Event {
        LoopRecording.Event(moment: .init(sample: sample, played: played), status: on ? 0x90 : 0x80,
                            data1: pitch, data2: on ? 100 : 0)
    }

    private func snapshot(_ bpm: Double, generation: UInt64) -> EngineSnapshot {
        let project = Project(tempo: bpm)
        return EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: [:],
                              sampleRate: rate, generation: generation, samples: [:])
    }

    func testMIDITempoChangeKeepsEarlierAndLaterNotesOnTheirBeats() throws {
        for bpm in [90.0, 140.0] {
            let after = TimeConversion(bpm: bpm, sampleRate: rate)
            var history = LoopRecording.TempoHistory()
            history.record(snapshot(120, generation: 1))
            history.record(snapshot(bpm, generation: 2))
            func key(_ on: Bool, _ sample: Int64, generation: UInt64) -> LoopRecording.Event {
                .init(moment: .init(sample: sample + 480, played: sample + 480, generation: generation),
                      status: on ? 0x90 : 0x80, data1: 60, data2: on ? 100 : 0)
            }
            let events = [key(true, 192_000, generation: 1), key(false, 216_000, generation: 1),
                          key(true, after.sample(at: 9_600) + 1, generation: 2),
                          key(false, after.sample(at: 10_560) + 1, generation: 2)]
            let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0, generation: 1),
                to: .init(sample: 400_000, played: 400_000, generation: 2), wraps: [], loop: nil,
                latency: 480, time: after, meter: meter, history: history)
            let pass = try XCTUnwrap(passes.first)
            XCTAssertEqual(pass.notes.map { pass.start + $0.start }, [7_680, 9_600])
            XCTAssertEqual(pass.notes.map(\.length), [960, 960])
        }
    }

    func testMIDIHeldAcrossTempoChangeAfterLoopWrap() throws {
        var history = LoopRecording.TempoHistory()
        history.record(snapshot(120, generation: 1))
        history.record(snapshot(90, generation: 2))
        // In the second pass, 120 to 90 BPM at beat 2.5. The key spans beats 2 to 3.
        let down = LoopRecording.Event(moment: .init(sample: 24_000, played: 408_000, generation: 1),
                                       status: 0x90, data1: 60, data2: 100)
        let up = LoopRecording.Event(moment: .init(sample: 64_001, played: 436_001, generation: 2),
                                     status: 0x80, data1: 60, data2: 0)
        let passes = LoopRecording.midiPasses([down, up], from: .init(sample: 0, played: 0, generation: 1),
            to: .init(sample: 96_000, played: 468_000, generation: 2), wraps: [384_000], loop: loop,
            latency: 0, time: TimeConversion(bpm: 90, sampleRate: rate), meter: meter, history: history)
        let note = try XCTUnwrap(passes.first?.notes.first)
        XCTAssertEqual(note.start, 960)
        XCTAssertEqual(note.length, 960)
    }

    func testMIDITimingFollowsRenderedSnapshotAcrossSkippedPublish() throws {
        let core = EngineCore(sampleRate: rate)
        var left = [Float](repeating: 0, count: 256)
        var right = left
        func render() { core.render(frameCount: 256, left: &left, right: &right) }
        core.publish(snapshot(120, generation: 1))
        core.play()
        render()
        core.beginMIDITiming()
        core.publish(snapshot(140, generation: 2))
        let pending = core.midiMoment
        XCTAssertEqual(pending.generation, 1)
        core.publish(snapshot(90, generation: 3))
        render()
        let current = core.midiMoment
        XCTAssertEqual(current.generation, 3)
        let history = try XCTUnwrap(core.endMIDITiming())
        XCTAssertEqual(history.time(at: pending.generation), time)
        XCTAssertEqual(history.time(at: current.generation), TimeConversion(bpm: 90, sampleRate: rate))
        XCTAssertNil(core.endMIDITiming())
    }

    /// The playhead is sent from bar 3 to bar 1 (or on to bar 5), and a key goes down before the next
    /// buffer. The note was stamped where the song stood before, and ended as one tick.
    func testANoteBeforeTheNextBufferBelongsWhereTheSongWasSent() throws {
        for (target, tick) in [(Int64(0), Tick(0)), (384_000, 15_360)] {
            for jumps in [false, true] {
                for tempo in [120.0, 90] {
                    let core = EngineCore(sampleRate: rate)
                    var left = [Float](repeating: 0, count: 256), right = left
                    func render(_ blocks: Int) { for _ in 0..<blocks { core.render(frameCount: 256, left: &left, right: &right) } }
                    core.publish(snapshot(120, generation: 1))
                    core.seek(toSample: 192_000)
                    core.play()
                    render(4)
                    core.beginMIDITiming()
                    let begin = core.midiMoment
                    XCTAssertEqual(begin.sample, 193_024)
                    var to = target
                    if tempo != 120 {
                        core.publish(snapshot(tempo, generation: 2))
                        to = TimeConversion(bpm: tempo, sampleRate: rate).sample(at: tick)
                    }
                    if jumps, tempo == 120 { core.jump(bySamples: to - core.positionSample) } else { core.seek(toSample: to) }
                    func event(_ status: UInt8) -> LoopRecording.Event { .init(moment: core.midiMoment, status: status, data1: 60, data2: 100) }
                    let down = event(0x90)
                    XCTAssertEqual(down.moment.sample, to)
                    render(94)
                    let up = event(0x80)
                    XCTAssertEqual(up.moment.sample, to + 24_064)
                    let passes = LoopRecording.midiPasses([down, up], from: begin, to: core.midiMoment, wraps: [], loop: nil,
                                                          latency: 0, time: time, meter: meter, history: core.endMIDITiming())
                    let clip = try XCTUnwrap(passes.first), note = try XCTUnwrap(clip.notes.first)
                    XCTAssertEqual(clip.start + note.start, tick)
                    XCTAssertGreaterThan(note.length, 700)
                }
            }
        }
    }

    /// A relay of jumps, asked for here while the render thread answers them. Whoever reads the moment
    /// meanwhile finds each jump counted once: never past what was asked for, and never back.
    func testAJumpIsCountedOnceWhileItIsAnswered() {
        let core = EngineCore(sampleRate: rate)
        core.publish(snapshot(120, generation: 1))
        let asked = Atomic<Int64>(0), over = Atomic<Bool>(false)
        let rendering = Thread {
            var left = [Float](repeating: 0, count: 1), right = left
            while !over.load(ordering: .relaxed) { core.render(frameCount: 1, left: &left, right: &right) }
        }
        rendering.start()
        defer { over.store(true, ordering: .relaxed) }
        let jumping = Thread {
            while !over.load(ordering: .relaxed) {
                asked.add(1_000, ordering: .sequentiallyConsistent)
                core.jump(bySamples: 1_000)
                while core.positionSample < asked.load(ordering: .relaxed), !over.load(ordering: .relaxed) {}
            }
        }
        jumping.start()
        var last: Int64 = 0, wrong = 0
        let until = ContinuousClock.now + .seconds(1.5)
        while ContinuousClock.now < until {
            let sample = core.midiMoment.sample
            if sample > asked.load(ordering: .sequentiallyConsistent) || sample < last { wrong += 1 }
            last = sample
        }
        XCTAssertGreaterThan(last, 100_000, "the jumps were answered")
        XCTAssertEqual(wrong, 0)
    }

    /// Of several seeks before one buffer the last one counts, once; jumps add up.
    func testTheNewestSeekWins() {
        let core = EngineCore(sampleRate: rate)
        var left = [Float](repeating: 0, count: 256), right = left
        core.publish(snapshot(120, generation: 1))
        core.seek(toSample: 96_000)
        core.seek(toSample: 48_000)
        core.render(frameCount: 256, left: &left, right: &right)
        XCTAssertEqual(core.positionSample, 48_000)
        core.render(frameCount: 256, left: &left, right: &right)
        XCTAssertEqual(core.positionSample, 48_000, "answered once")
        core.jump(bySamples: 100)
        core.jump(bySamples: 20)
        core.render(frameCount: 256, left: &left, right: &right)
        core.render(frameCount: 256, left: &left, right: &right)
        XCTAssertEqual(core.positionSample, 48_120)
    }

    func testMIDIRecoveryAfterDeleteOrUndoIsOneUndoableEdit() async throws {
        let passes = LoopRecording.midiPasses([note(60, at: 0, sample: 0, on: true)],
            from: .init(sample: 0, played: 0), to: .init(sample: 24_000, played: 24_000),
            wraps: [], loop: nil, latency: 0, time: time, meter: meter)
        try await MainActor.run {
            for undo in [true, false] {
                let store = ProjectStore(project: Project(tempo: 120))
                let id = TrackID()
                try store.perform(.addTrack(id: id, name: "Keys", kind: .instrument, index: nil))
                if undo { store.undo() } else { try store.perform(.removeTrack(id)) }
                let before = store.project
                let commands = LoopRecording.midiCommands(passes, track: id, in: before)
                try store.perform(commands, title: "Record MIDI")
                let saved = store.project
                XCTAssertNil(saved.track(id))
                let recovered = try XCTUnwrap(saved.tracks.last)
                XCTAssertEqual(recovered.kind, .instrument)
                XCTAssertEqual(recovered.clips.first?.notes.first?.pitch, 60)
                XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(saved)), saved)
                store.undo()
                XCTAssertEqual(store.project, before)
                store.redo()
                XCTAssertEqual(store.project, saved)
            }
        }
    }

    func testMIDINotesLandInThePassTheyWerePlayedIn() throws {
        // Three passes from bar 1; in each, one note on beat 2 (24 000 frames in), a pitch per pass.
        var events: [LoopRecording.Event] = []
        for pass in 0..<3 {
            let base = Int64(pass * loopFrames)
            events.append(note(UInt8(60 + pass), at: base + 24_000, sample: 24_000, on: true))
            events.append(note(UInt8(60 + pass), at: base + 36_000, sample: 36_000, on: false))
        }
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
                                              to: .init(sample: 383_000, played: 1_151_000), wraps: [384_000, 768_000],
                                              loop: loop, latency: 0, time: time, meter: meter)
        XCTAssertEqual(passes.map { $0.notes.map(\.pitch) }, [[60], [61], [62]], "each note in its own pass")
        XCTAssertEqual(passes.map(\.start), [0, 0, 0])
        XCTAssertEqual(passes.first?.notes.first?.start, 960, "on beat 2 of the loop")

        var project = Project(tempo: 120)
        let track = TrackID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try apply(LoopRecording.midiCommands(passes, track: track, firstNumber: 1), to: &project)
        let held = try XCTUnwrap(project.track(track))
        XCTAssertEqual(held.clips.map(\.name), ["Take 1", "Take 2", "Take 3"])
        let group = try XCTUnwrap(held.takeGroups.first)
        XCTAssertEqual(group.takes.count, 3, "one folder of three")
        let plan = PlaybackPlan(compiling: project)
        let pitches = Set(plan.tracks.flatMap { $0.events }.map(\.pitch))
        XCTAssertEqual(pitches, [62], "only the newest pass plays")
    }

    func testAMIDINotePlayedJustAfterTheWrapButHeardBeforeItStaysInTheEarlierPass() throws {
        // Played 100 frames after the wrap, heard 480 frames earlier: the end of pass one.
        let events = [note(64, at: 384_100, sample: 100, on: true), note(64, at: 384_200, sample: 200, on: false),
                      note(65, at: 388_000, sample: 4_000, on: true), note(65, at: 398_000, sample: 14_000, on: false)]
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
                                              to: .init(sample: 60_000, played: 444_000), wraps: [384_000],
                                              loop: loop, latency: 480, time: time, meter: meter)
        XCTAssertEqual(passes.map { $0.notes.map(\.pitch) }, [[64], [65]])
        let first = try XCTUnwrap(passes.first?.notes.first)
        XCTAssertEqual((passes.first?.start ?? 0) + first.start, time.tick(atSample: 384_000 - 380),
                       "where it was heard, before the wrap (clip start plus note start)")
    }

    func testAShortLastMIDIPassIsDropped() {
        let events = [note(60, at: 24_000, sample: 24_000, on: true), note(60, at: 30_000, sample: 30_000, on: false),
                      note(61, at: 384_100, sample: 100, on: true)]
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
                                              to: .init(sample: 1_000, played: 385_000), wraps: [384_000],
                                              loop: loop, latency: 0, time: time, meter: meter)
        XCTAssertEqual(passes.map { $0.notes.map(\.pitch) }, [[60]], "Stop just after the wrap keeps no pass")
    }

    func testAMIDITakeWithoutAWrapIsOneClipAsBefore() {
        let events = [note(60, at: 124_000, sample: 124_000, on: true), note(60, at: 130_000, sample: 130_000, on: false)]
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 120_000, played: 0),
                                              to: .init(sample: 131_000, played: 11_000), wraps: [],
                                              loop: loop, latency: 0, time: time, meter: meter)
        XCTAssertEqual(passes.count, 1)
        XCTAssertEqual(passes.first?.start, bar, "placed on the bar the note began in")
    }

    func testACountInCalledOffLeavesNoTake() {
        let begin = LoopRecording.Moment(sample: 0, played: 0)
        let events = [note(72, at: 0, sample: 0, on: true), note(72, at: 0, sample: 0, on: false)]
        XCTAssertTrue(LoopRecording.midiPasses(events, from: begin, to: begin, wraps: [], loop: nil, latency: 0,
                                               time: time, meter: meter).isEmpty, "keys touched in the clicks are no take")
    }

    /// A key in the last click, or early by the output latency, belongs to the line the song waits on.
    func testAFirstKeyBeforeTheDownbeatStandsOnTheDownbeat() {
        for bpm in [110.0, 120, 145, 174] {
            let time = TimeConversion(tempoMap: Project(tempo: bpm).tempoMap, sampleRate: 48_000)
            for latency: Int64 in [0, 480] {
                let start = time.sample(at: 2 * bar), length: Int64 = 48_000
                let events = [note(72, at: 0, sample: start, on: true), note(72, at: 24_000, sample: start + 24_000, on: false)]
                func pass(rest: Tick?) -> LoopRecording.MIDIPass? {
                    LoopRecording.midiPasses(events, from: .init(sample: start, played: 0), to: .init(sample: start + length, played: length),
                                             wraps: [], loop: nil, latency: latency, time: time, meter: meter, rest: rest).first
                }
                XCTAssertEqual(pass(rest: 2 * bar)?.start, 2 * bar, "\(bpm) BPM, latency \(latency)")
                XCTAssertEqual(pass(rest: 2 * bar)?.notes.first?.start, 0)
                if latency > 0 { XCTAssertEqual(pass(rest: nil)?.start, bar, "Record in a rolling song keeps what was heard before it") }
            }
        }
    }

    /// A jam guest's playhead can be moved to the host's bar after Record: the notes go along.
    func testNotesStandWhereTheyWereHeardAfterThePlayheadMovedBack() {
        let events = [note(60, at: 24_000, sample: 24_000, on: true), note(60, at: 30_000, sample: 30_000, on: false),
                      note(60, at: 48_000, sample: 48_000, on: true), note(60, at: 60_000, sample: 60_000, on: false)]
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 16 * 96_000, played: 0), to: .init(sample: 96_000, played: 96_000),
                                              wraps: [], loop: nil, latency: 0, time: time, meter: meter, rest: 16 * bar)
        XCTAssertEqual(passes.first?.start, 0)
        XCTAssertEqual(passes.first?.notes.map(\.start), [bar / 4, bar / 2])
    }
}

extension LoopRecordingTests {
    func testOrdinaryRecordedChordRetainsOnlyItsAddressedBendInPCM24() throws {
        // A continuous two-key performance in one slot. The wrong address, duplicate tick,
        // detach and a late controller message must not move another strike.
        func event(_ frame: Int64, _ status: UInt8, _ pitch: UInt8, _ velocity: UInt8,
                   _ owner: UInt64, _ expression: LoopRecording.NoteControl? = nil) -> LoopRecording.Event {
            .init(moment: .init(sample: frame, played: frame), status: status, data1: pitch, data2: velocity,
                  owner: owner, noteControl: expression)
        }
        let end = LoopRecording.Moment(sample: 48_000, played: 48_000)
        let played = [event(0, 0x90, 69, 95, 11), event(0, 0x90, 81, 95, 13),
                      event(4_000, 0, 81, 0, 11, .bend(0)),
                      event(8_000, 0, 69, 0, 11, .bend(0xAAAA_1234)),
                      event(8_000, 0, 69, 0, 11, .bend(.max)),
                      event(12_000, 0, 69, 0, 11, .detach),
                      event(18_000, 0, 69, 0, 11, .bend(0)),
                      event(48_000, 0x80, 69, 0, 11), event(48_000, 0x80, 81, 0, 13)]
        let passes = LoopRecording.midiPasses(played, from: .init(sample: 0, played: 0), to: end,
                                              wraps: [], loop: nil, latency: 0, time: time, meter: meter)
        let notes = try XCTUnwrap(passes.first?.notes)
        XCTAssertEqual(notes.map(\.pitch), [69, 81])
        XCTAssertEqual(notes[0].pitchBends, [.init(offset: 320, value: .max)])
        XCTAssertNil(notes[1].pitchBends)
        var song = Project(tempo: 120)
        let track = TrackID()
        try Command.addTrack(id: track, name: "Chord", kind: .instrument, index: nil).apply(to: &song)
        for (parameter, value): (SynthParameter, Double) in [(.waveform, 0), (.cutoff, 18_000), (.filterAmount, 0)] {
            try Command.setInstrumentParameter(track, key: parameter.key.rawValue, value: value).apply(to: &song)
        }
        try apply(LoopRecording.midiCommands(passes, track: track, firstNumber: 1), to: &song)
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(song))
        let audio = OfflineRender.render(reopened, sampleRate: rate, tailSeconds: 0, ringOutSeconds: 0, frameCount: 48_000)
        let wav = WAVFile.data(left: audio.left, right: audio.right, sampleRate: rate)
        XCTAssertEqual(audio.left, live(reopened, [:], frames: 48_000, block: 127))
        // Independent PCM24 readback and frequency measurement on the settled second half.
        XCTAssertEqual(wav.count, 44 + 48_000 * 6)
        guard wav.count == 44 + 48_000 * 6 else { return }
        func amplitude(_ frequency: Double) -> Double {
            var real = 0.0, imaginary = 0.0
            for frame in 24_000..<48_000 {
                let offset = 44 + frame * 6
                let high = Int(wav[offset + 2]) << 16
                let middle = Int(wav[offset + 1]) << 8
                let word = high | middle | Int(wav[offset])
                let sample = Double(word >= 0x800000 ? word - 0x1000000 : word) / 8_388_608
                let angle = 2 * Double.pi * Double(frame) * frequency / rate
                real += sample * cos(angle)
                imaginary += sample * sin(angle)
            }
            return hypot(real, imaginary) / 12_000
        }
        XCTAssertGreaterThan(amplitude(493.8833), 4 * amplitude(440))
        XCTAssertGreaterThan(amplitude(880), 4 * amplitude(987.7666))
        XCTAssertGreaterThan(amplitude(493.8833), 0.001)
        XCTAssertGreaterThan(amplitude(880), 0.001)
    }
}

extension LoopRecordingTests {
    private func liveByte(_ frame: Int64, _ port: UInt8, _ status: UInt8, _ first: UInt8, _ second: UInt8) -> LoopRecording.Event {
        .init(moment: .init(sample: frame, played: frame), status: status, data1: first, data2: second, source: port)
    }

    private func portLost(_ frame: Int64, _ port: UInt8) -> LoopRecording.Event {
        .init(moment: .init(sample: frame, played: frame), status: 0, data1: 0, data2: 0,
              noteControl: .videoPadDisconnect, source: port)
    }

    private func recordedPass(_ events: [LoopRecording.Event], synth: Bool = true) throws -> LoopRecording.MIDIPass {
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
                                              to: .init(sample: 48_000, played: 48_000), wraps: [],
                                              loop: nil, latency: 0, time: time, meter: meter, builtInSynth: synth)
        return try XCTUnwrap(passes.first)
    }

    func testSynthPortLossStoresTheHeardResetsAndKeepsTheOtherKeyThroughReopen() throws {
        let events = [
            liveByte(0, 5, 0x90, 60, 90), liveByte(500, 6, 0x91, 67, 80),
            liveByte(1_000, 5, 0xB0, 64, 127), liveByte(2_000, 5, 0xE2, 1, 16),
            liveByte(3_000, 5, 0xBF, 1, 100), liveByte(6_000, 5, 0x80, 60, 0),
            portLost(8_000, 5), portLost(8_500, 5), liveByte(46_000, 6, 0x81, 67, 0)
        ]
        let pass = try recordedPass(events)
        XCTAssertEqual(pass.controls.map(\.kind), [.controller(number: 64), .pitchBend, .controller(number: 1),
                                                   .controller(number: 64), .pitchBend, .controller(number: 1)])
        XCTAssertEqual(pass.controls.map(\.value), [127, 2_049, 100, 0, 8_192, 0])
        XCTAssertEqual(pass.controls.map(\.start), [40, 80, 120, 320, 320, 320])
        XCTAssertEqual(pass.notes.map(\.pitch), [60, 67])
        XCTAssertEqual(pass.notes.map(\.length), [240, 1_820])
        XCTAssertEqual(try recordedPass(events, synth: false).controls.map(\.value), [127, 2_049, 100])

        var song = Project(tempo: 120)
        let track = TrackID()
        try Command.addTrack(id: track, name: "Synth", kind: .instrument, index: nil).apply(to: &song)
        try apply(LoopRecording.midiCommands([pass], track: track, firstNumber: 1), to: &song)
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(song))
        let clip = try XCTUnwrap(reopened.track(track)?.clips.first)
        XCTAssertEqual(clip.controls, pass.controls)
        XCTAssertEqual(clip.notes, pass.notes)
    }

    func testSynthTakeKeepsAnotherPedalAndIndependentWheelOwners() throws {
        let pass = try recordedPass([
            liveByte(0, 3, 0x90, 60, 90), liveByte(100, 3, 0xB1, 64, 127),
            liveByte(200, 5, 0xBF, 64, 64), liveByte(300, 3, 0xE1, 0, 16),
            liveByte(400, 5, 0xE0, 1, 64), liveByte(500, 5, 0xB0, 1, 72),
            liveByte(600, 3, 0xB0, 1, 25), liveByte(700, 7, 0xB0, 64, 0),
            portLost(800, 3), portLost(900, 7), portLost(1_000, 5)
        ])
        XCTAssertEqual(pass.controls.map(\.value), [127, 64, 2_048, 8_193, 72, 25, 0, 0, 8_192])
        XCTAssertEqual(pass.controls.map(\.start), [4, 8, 12, 16, 20, 24, 32, 40, 40])
        XCTAssertEqual(pass.controls.suffix(3).map(\.kind), [.controller(number: 1), .controller(number: 64), .pitchBend])
        XCTAssertEqual(pass.notes.first?.length, 1_920)
    }

    func testSynthTakeSuppressesTheFirstPedalUpAndDoesNotResetNeutralControlsAgain() throws {
        let pass = try recordedPass([
            liveByte(0, 4, 0x90, 69, 90), liveByte(100, 3, 0xB0, 64, 127),
            liveByte(200, 4, 0xB0, 64, 127), liveByte(300, 4, 0xB0, 64, 0),
            liveByte(400, 4, 0xB0, 1, 10), liveByte(500, 4, 0xE0, 0, 0),
            liveByte(600, 3, 0xB0, 1, 0), liveByte(700, 3, 0xE0, 0, 64),
            portLost(800, 4), portLost(900, 3)
        ])
        XCTAssertEqual(pass.controls.map(\.value), [127, 127, 10, 0, 0, 8_192, 0])
        XCTAssertEqual(pass.controls.map(\.start), [4, 8, 16, 20, 24, 28, 36])
    }

    func testSynthTakeChannelModesMirrorPolySynth() throws {
        for mode: UInt8 in [120, 121, 123] {
            let pass = try recordedPass([
                liveByte(0, 6, 0x90, 60, 90), liveByte(100, 5, 0xE0, 0, 0),
                liveByte(200, 5, 0xB0, 64, 127), liveByte(300, 5, 0xB0, 1, 110),
                liveByte(400, 6, 0xB0, mode, 0), portLost(500, 5), liveByte(600, 6, 0x80, 60, 0)
            ])
            let resetTick: Tick = mode == 120 ? 20 : 16
            XCTAssertEqual(pass.controls.map(\.value), [0, 127, 110, 0, 8_192, 0])
            XCTAssertEqual(pass.controls.map(\.start), [4, 8, 12, resetTick, resetTick, resetTick])
            XCTAssertTrue(pass.controls.allSatisfy { $0.isValid })
            // All sound off and all notes off end the key there; the router forgets it, and a
            // release that comes after them must not draw the note on.
            XCTAssertEqual(pass.notes.map(\.length), [mode == 121 ? 24 : 16])
        }
    }

    func testSynthPortLossUsesTheHeardPassAcrossALoopWrap() throws {
        var lost = portLost(100, 2)
        lost.moment.played = 384_100
        var next = liveByte(2_000, 6, 0x90, 66, 100)
        next.moment.played = 386_000
        var later = portLost(3_000, 5)
        later.moment.played = 387_000
        let events = [
            liveByte(380_000, 2, 0x90, 60, 90), liveByte(381_000, 2, 0xB0, 1, 64),
            liveByte(382_000, 5, 0xB0, 64, 127), lost, next, later
        ]
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
                                              to: .init(sample: 48_000, played: 432_000), wraps: [384_000],
                                              loop: loop, latency: 500, time: time, meter: meter, builtInSynth: true)
        let first = try XCTUnwrap(passes.first)
        XCTAssertEqual(passes.count, 2)
        XCTAssertEqual(first.controls.map(\.value), [64, 127, 0])
        XCTAssertEqual(first.controls.last.map { $0.start + first.start }, 15_344)
        XCTAssertEqual(passes.last?.controls, [])
    }

    func testATakeRecordedOverAFullTakeFolderStillReachesTheSong() throws {
        var (project, track, first) = try audioSong(frameCount: barFrames)
        for _ in 0..<TakeGroup.maximumTakes {
            let take = RegionID()
            try Command.placeAudio(track: track, id: take, media: first.id, start: 0).apply(to: &project)
            try Command.foldTake(track: track, take: take.rawValue, group: TakeGroupID()).apply(to: &project)
        }
        XCTAssertEqual(project.track(track)?.takeGroups.first?.takes.count, TakeGroup.maximumTakes)
        let again = MediaFile(name: "Take 65", path: "Media/take-65.caf", frameCount: barFrames, sampleRate: rate)
        let passes = LoopRecording.audioPasses(frameCount: barFrames, startSample: 0, startPlayed: 0, latency: 0,
                                               wraps: [], loop: nil, time: time, meter: meter)
        let commands = LoopRecording.audioCommands(passes, tracks: [(track: track, media: again)], in: project)
        XCTAssertNoThrow(try apply(commands, to: &project), "the take is refused whole")
        XCTAssertTrue(project.tracks.contains { $0.regions.contains { $0.media == again.id } }, "the new take is in the song")
    }

    // MARK: - More passes than one folder holds

    /// A take folder holds 64 takes. A loop take that ran longer still keeps every pass: the one
    /// that finds the folder full opens a further one over the same loop with the pass before it,
    /// the newest sounding.
    /// Also when the armed track is gone at Stop and the take lands on the recovered track.
    func testEveryPassOfALongMIDILoopTakeReachesTheSong() throws {
        let played = TakeGroup.maximumTakes + 6
        var events: [LoopRecording.Event] = []
        for pass in 0..<played {
            let base = Int64(pass * loopFrames)
            events.append(note(UInt8(30 + pass), at: base + 24_000, sample: 24_000, on: true))
            events.append(note(UInt8(30 + pass), at: base + 36_000, sample: 36_000, on: false))
        }
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
                                              to: .init(sample: 383_000, played: Int64(played * loopFrames - 1_000)),
                                              wraps: (1..<played).map { Int64($0 * loopFrames) }, loop: loop,
                                              latency: 0, time: time, meter: meter)
        XCTAssertEqual(passes.count, played)
        for gone in [false, true] {
            var project = Project(tempo: 120)
            let armed = TrackID()
            if !gone { try Command.addTrack(id: armed, name: "Keys", kind: .instrument, index: nil).apply(to: &project) }
            try apply(LoopRecording.midiCommands(passes, track: armed, in: project), to: &project)
            let held = try XCTUnwrap(gone ? project.tracks.last : project.track(armed))
            XCTAssertEqual(held.clips.map { $0.notes.map(\.pitch) }, (0..<played).map { [30 + $0] }, "no pass is dropped")
            XCTAssertEqual(held.clips.map(\.name), (1...played).map { "Take \($0)" })
            XCTAssertEqual(held.placements.count, played, "every pass is placed on the loop")
            XCTAssertEqual(held.takeGroups.map(\.takes.count), [TakeGroup.maximumTakes - 1, 7], "a second folder after the full one")
            XCTAssertEqual(held.takeGroups.flatMap(\.takes), held.placements.map(\.id.rawValue), "the lanes in the order they were played")
            XCTAssertEqual(heardPitches(on: held.id, in: project), [UInt8(30 + played - 1)], "the newest pass alone sounds")
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(project)), project, "the saved song opens again")
        }
    }

    /// Two folders fill and a third begins, each with the pass before the one that found the last
    /// one full. Every pass is in the song and has its lane, in the order it was played.
    func testALoopTakeFillsFolderAfterFolder() throws {
        let played = 2 * TakeGroup.maximumTakes + 3
        let pitch = { (pass: Int) in UInt8(20 + pass % 100) }
        var events: [LoopRecording.Event] = []
        for pass in 0..<played {
            let base = Int64(pass * loopFrames)
            events.append(note(pitch(pass), at: base + 24_000, sample: 24_000, on: true))
            events.append(note(pitch(pass), at: base + 36_000, sample: 36_000, on: false))
        }
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
                                              to: .init(sample: 383_000, played: Int64(played * loopFrames - 1_000)),
                                              wraps: (1..<played).map { Int64($0 * loopFrames) }, loop: loop,
                                              latency: 0, time: time, meter: meter)
        var project = Project(tempo: 120)
        let armed = TrackID()
        try Command.addTrack(id: armed, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try apply(LoopRecording.midiCommands(passes, track: armed, in: project), to: &project)
        let held = try XCTUnwrap(project.track(armed))
        XCTAssertEqual(held.clips.map { $0.notes.map(\.pitch) }, (0..<played).map { [Int(pitch($0))] }, "no pass is dropped")
        XCTAssertEqual(held.placements.count, played)
        XCTAssertEqual(held.takeGroups.map(\.takes.count), [TakeGroup.maximumTakes - 1, TakeGroup.maximumTakes - 1, 5])
        XCTAssertEqual(held.takeGroups.flatMap(\.takes), held.placements.map(\.id.rawValue), "the lanes in the order they were played")
        XCTAssertEqual(heardPitches(on: armed, in: project), [pitch(played - 1)], "the newest pass alone sounds")
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(project)), project, "the saved song opens again")
    }

    /// The folder over the loop is already full, as after a long evening of takes. The next loop
    /// take keeps every pass in a further one; the older takes are silent under the newest.
    func testALoopTakeOverAFullFolderKeepsEveryPass() throws {
        var (project, track, first) = try audioSong(frameCount: barFrames)
        for _ in 0..<TakeGroup.maximumTakes {
            let take = RegionID()
            try Command.placeAudio(track: track, id: take, media: first.id, start: 0).apply(to: &project)
            try Command.foldTake(track: track, take: take.rawValue, group: TakeGroupID()).apply(to: &project)
        }
        let frames = 3 * loopFrames
        let again = MediaFile(name: "Take 65", path: "Media/take-65.caf", frameCount: frames, sampleRate: rate)
        let passes = LoopRecording.audioPasses(frameCount: frames, startSample: 0, startPlayed: 0, latency: 0,
                                               wraps: [384_000, 768_000], loop: loop, time: time, meter: meter)
        XCTAssertEqual(passes.count, 3)
        try apply(LoopRecording.audioCommands(passes, tracks: [(track: track, media: again)], in: project), to: &project)
        let held = try XCTUnwrap(project.track(track))
        XCTAssertEqual(held.regions.filter { $0.media == again.id }.map(\.offset), [0, 384_000, 768_000],
                       "every pass of the file has its region")
        XCTAssertEqual(held.takeGroups.map(\.takes.count), [TakeGroup.maximumTakes - 1, 4])
        let heard = held.playedRegions(in: project)
        XCTAssertEqual(heard.map(\.media), [again.id], "the full folder is silent under the loop")
        XCTAssertEqual(heard.map(\.offset), [768_000], "and the newest pass sounds")
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(project)), project, "the saved song opens again")
    }

    func testEveryPassOfALongAudioLoopTakeReachesTheSong() throws {
        let played = TakeGroup.maximumTakes + 6
        let frames = played * loopFrames
        let passes = LoopRecording.audioPasses(frameCount: frames, startSample: 0, startPlayed: 0, latency: 0,
                                               wraps: (1..<played).map { Int64($0 * loopFrames) }, loop: loop,
                                               time: time, meter: meter)
        XCTAssertEqual(passes.count, played)
        for gone in [false, true] {
            var (project, track, _) = try audioSong(frameCount: barFrames)
            if gone { try Command.removeTrack(track).apply(to: &project) }
            let file = MediaFile(name: "Take 2", path: "Media/take-2.caf", frameCount: frames, sampleRate: rate)
            try apply(LoopRecording.audioCommands(passes, tracks: [(track: track, media: file)], in: project), to: &project)
            let held = try XCTUnwrap(gone ? project.tracks.last : project.track(track))
            XCTAssertEqual(held.regions.map(\.offset), (0..<played).map { $0 * loopFrames }, "no pass is dropped")
            XCTAssertEqual(held.takeGroups.map(\.takes.count), [TakeGroup.maximumTakes - 1, 7])
            XCTAssertEqual(held.takeGroups.flatMap(\.takes), held.regions.map(\.id.rawValue), "the lanes in the order they were played")
            XCTAssertEqual(held.playedRegions(in: project).map(\.offset), [(played - 1) * loopFrames], "the newest pass sounds")
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(project)), project, "the saved song opens again")
        }
    }

    /// After a loop take that filled a folder and went on in the next, a pass chosen from either
    /// folder is heard alone: the pass the other folder had chosen does not sound with it. Also
    /// when the take ended with the very pass that found the folder full.
    func testAPassChosenAfterALongLoopTakeIsHeardAlone() throws {
        for played in [TakeGroup.maximumTakes + 1, TakeGroup.maximumTakes + 6] {
            let wraps = (1..<played).map { Int64($0 * loopFrames) }
            // A pass of the first folder, the two newest, then the very first.
            let chosen = [9, played - 2, played - 1, 0]

            var events: [LoopRecording.Event] = []
            for pass in 0..<played {
                let base = Int64(pass * loopFrames)
                events.append(note(UInt8(30 + pass), at: base + 24_000, sample: 24_000, on: true))
                events.append(note(UInt8(30 + pass), at: base + 36_000, sample: 36_000, on: false))
            }
            let playedNotes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
                                                       to: .init(sample: 383_000, played: Int64(played * loopFrames - 1_000)),
                                                       wraps: wraps, loop: loop, latency: 0, time: time, meter: meter)
            var song = Project(tempo: 120)
            let keys = TrackID()
            try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &song)
            try apply(LoopRecording.midiCommands(playedNotes, track: keys, in: song), to: &song)
            for pass in chosen {
                let held = try XCTUnwrap(song.track(keys))
                let clip = try XCTUnwrap(held.clips.first { $0.notes.first?.pitch == 30 + pass })
                let take = try XCTUnwrap(held.placements.first { $0.clip == clip.id }).id.rawValue
                let folder = try XCTUnwrap(held.takeGroup(holding: take), "pass \(pass + 1) of \(played) has no lane")
                let span = try XCTUnwrap(song.takeSpan(take, on: held))
                try Command.compTake(track: keys, group: folder.id, take: take, start: span.lowerBound, end: span.upperBound)
                    .apply(to: &song)
                XCTAssertEqual(heardPitches(on: keys, in: song), [UInt8(30 + pass)], "pass \(pass + 1) of \(played) alone")
            }
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(song)), song, "the saved song opens again")

            let frames = played * loopFrames
            let passes = LoopRecording.audioPasses(frameCount: frames, startSample: 0, startPlayed: 0, latency: 0,
                                                   wraps: wraps, loop: loop, time: time, meter: meter)
            var (project, track, _) = try audioSong(frameCount: barFrames)
            let file = MediaFile(name: "Take 2", path: "Media/take-2.caf", frameCount: frames, sampleRate: rate)
            try apply(LoopRecording.audioCommands(passes, tracks: [(track: track, media: file)], in: project), to: &project)
            for pass in chosen {
                let held = try XCTUnwrap(project.track(track))
                let take = try XCTUnwrap(held.regions.first { $0.offset == pass * loopFrames }).id.rawValue
                let folder = try XCTUnwrap(held.takeGroup(holding: take), "pass \(pass + 1) of \(played) has no lane")
                let span = try XCTUnwrap(project.takeSpan(take, on: held))
                try Command.compTake(track: track, group: folder.id, take: take, start: span.lowerBound, end: span.upperBound)
                    .apply(to: &project)
                XCTAssertEqual(try XCTUnwrap(project.track(track)).playedRegions(in: project).map(\.offset), [pass * loopFrames],
                               "pass \(pass + 1) of \(played) alone")
            }
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(project)), project, "the saved song opens again")
        }
    }

    /// The pitches the compiled song strikes on `track`, in order.
    private func heardPitches(on track: TrackID, in project: Project) -> [UInt8] {
        let events = PlaybackPlan(compiling: project).tracks.first { $0.track == track }?.events ?? []
        return events.compactMap { event in
            if case .noteOn = event.kind { return event.pitch }
            return nil
        }
    }
}
