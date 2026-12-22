import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelEngine

/// An audio clip's loop points in the engine: each pass plays the chosen part of the file from
/// its own start, a playing clip takes new points with the next snapshot, and a start the file
/// on disk no longer reaches stops the clip instead of playing something else.
final class AudioClipLoopPointsTests: XCTestCase {
    private let rate = 48_000.0
    /// One beat at 120 BPM, in output samples.
    private let beat = 24_000
    /// The centre-pan gain of one channel.
    private let centre = Float(0.5).squareRoot()

    private struct Stage {
        var project: Project
        var track: TrackID
        var clip: ClipID
        var media: MediaFile
        var engine: EngineCore
        var slot: Int
    }

    /// The file as the song knows it: one beat long, rising from 0 to 1, so a sample says where
    /// in the file it came from.
    private func ramp(frames: Int) throws -> SampleBuffer {
        try XCTUnwrap(SampleBuffer(samples: (0..<frames).map { Float($0) / Float(beat) }, sampleRate: rate))
    }

    /// One audio track with a clip playing `frames` frames from `offset` of a one-beat file,
    /// looping every beat, launched; `onDisk` is how many frames the decoded file really has.
    private func stage(offset: Int, frames: Int, onDisk: Int? = nil) throws -> Stage {
        var project = Project(tempo: 120)
        let track = TrackID(), clip = ClipID()
        let media = MediaFile(name: "Rise", path: "Media/rise.wav", frameCount: beat, sampleRate: rate)
        try Command.addTrack(id: track, name: "Audio", kind: .audio, index: nil).apply(to: &project)
        try Command.addMedia(media).apply(to: &project)
        try Command.createAudioClip(track: track, id: clip, name: "Rise", length: MusicalTime.ticksPerQuarter,
                                    audio: ClipAudio(media: media.id, length: beat)).apply(to: &project)
        try Command.setClipAudio(clip, offset: offset, length: frames).apply(to: &project)
        let engine = EngineCore(sampleRate: rate)
        engine.setClickEnabled(false)
        engine.setLaunchQuantum(0)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: project)
        let slot = try XCTUnwrap(slots.slots[track], "an audio track gets a session slot")
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                      sampleRate: rate, generation: 1, samples: [media.id: try ramp(frames: onDisk ?? beat)]))
        engine.launch(slot: slot, .launch(clip))
        engine.play()
        return Stage(project: project, track: track, clip: clip, media: media, engine: engine, slot: slot)
    }

    private func render(_ engine: EngineCore, frames: Int, block: Int = 256) -> [Float] {
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        var start = 0
        while start < frames {
            let n = Swift.min(block, frames - start)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    engine.render(frameCount: n, left: lp + start, right: rp + start)
                }
            }
            start += n
        }
        return left
    }

    /// What the file holds at `frame`, as one channel of a centred track plays it.
    private func heard(_ frame: Int) -> Float { Float(frame) / Float(beat) * centre }

    func testEveryPassPlaysTheChosenPartFromItsOwnStart() throws {
        // A quarter of the file from its second quarter, every beat.
        let s = try stage(offset: 6_000, frames: 6_000)
        let out = render(s.engine, frames: 2 * beat)
        for pass in [0, beat] {
            XCTAssertEqual(out[pass + 100], heard(6_100), accuracy: 1e-4, "past the fade-in the pass plays from the start chosen")
            XCTAssertEqual(out[pass + 3_000], heard(9_000), accuracy: 1e-4)
            XCTAssertEqual(out[pass + 5_900], heard(11_900), accuracy: 1e-4, "up to the end chosen")
            XCTAssertTrue(out[(pass + 6_000)..<(pass + beat)].allSatisfy { $0 == 0 },
                          "and nothing of the file behind it: the rest of the loop is silence")
        }
        // Each pass comes in and goes out through a short fade, so a part cut out of the middle
        // of a sound does not click at the seam. Read at the second pass: the first one starts
        // under the clip's launch fade as well, which would hide a missing fade of its own.
        XCTAssertLessThan(abs(out[beat]), heard(6_000) * 0.1)
        XCTAssertLessThan(abs(out[beat + 5_999]), heard(12_000) * 0.1)
        let steps = zip(out.dropFirst(), out).map { abs($0 - $1) }
        XCTAssertLessThan(steps.max() ?? 1, heard(12_000) / 32, "no sample jumps")
    }

    func testAPlayingClipTakesNewPointsWithTheNextSnapshot() throws {
        var s = try stage(offset: 6_000, frames: 6_000)
        let first = render(s.engine, frames: beat)
        XCTAssertEqual(first[3_000], heard(9_000), accuracy: 1e-4)

        // The sheet's one step: another part and a loop of half a beat.
        try Command.setClipAudio(s.clip, offset: 12_000, length: 3_000).apply(to: &s.project)
        try Command.setClipLength(s.clip, length: MusicalTime.ticksPerQuarter / 2).apply(to: &s.project)
        var slots = SlotAssigner(capacity: s.engine.slotCapacity)
        slots.update(for: s.project)
        s.engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: s.project), project: s.project, slots: slots.slots,
                                        sampleRate: rate, generation: 2, samples: [s.media.id: try ramp(frames: beat)]))
        let second = render(s.engine, frames: beat)
        for pass in [0, beat / 2] {
            XCTAssertEqual(second[pass + 1_500], heard(13_500), accuracy: 1e-4, "the new part, every half beat")
            XCTAssertTrue(second[(pass + 3_000)..<(pass + beat / 2)].allSatisfy { $0 == 0 })
        }
        let reports = Array(sequence(state: s.engine) { $0.launchReports.pop() })
        XCTAssertEqual(reports.last, LaunchReport(slot: s.slot, clip: s.clip, state: .playing), "it never stopped")
    }

    func testAStartTheFileOnDiskNoLongerReachesStopsTheClip() throws {
        // The song says the file has a beat of frames; the file that was decoded has a third of
        // it, and the part starts behind its end.
        let s = try stage(offset: 12_000, frames: 6_000, onDisk: 8_000)
        let out = render(s.engine, frames: beat)
        XCTAssertTrue(out.allSatisfy { $0 == 0 }, "nothing plays rather than another part of the file")
        let reports = Array(sequence(state: s.engine) { $0.launchReports.pop() })
        XCTAssertEqual(reports.last?.state, .stopped, "and Session shows the clip stopped")
    }

    func testAPartTheFileOnDiskCutsShortPlaysWhatIsThere() throws {
        // The part reaches 2 000 frames past what was decoded: it plays to the file's end.
        let s = try stage(offset: 6_000, frames: 6_000, onDisk: 10_000)
        let out = render(s.engine, frames: beat)
        XCTAssertEqual(out[2_000], heard(8_000), accuracy: 1e-4)
        XCTAssertTrue(out[4_000..<beat].allSatisfy { $0 == 0 })
    }

    func testRelaunchAtNonzeroLoopEntryReportsTheAudibleOrigin() throws {
        let s = try stage(offset: 0, frames: beat)
        let quarter = MusicalTime.ticksPerQuarter
        s.engine.setLaunchQuantum(quarter)
        s.engine.setLoop(quarter..<(2 * quarter))
        _ = render(s.engine, frames: beat + 333)
        while s.engine.launchReports.pop() != nil {}
        s.engine.launch(slot: s.slot, .launch(s.clip))
        let audio = render(s.engine, frames: beat + 3_000, block: 193)
        let reports = Array(sequence(state: s.engine) { $0.launchReports.pop() })
        XCTAssertEqual(reports.map(\.state), [.queued, .playing])
        XCTAssertEqual(reports.map(\.tick), [2 * quarter, quarter])
        XCTAssertEqual(audio[beat - 333 + 3_000], heard(3_000), accuracy: 1e-4)
    }

    func testMissingAndCancelledAudioReplacementsKeepTheOriginalSamples() throws {
        let s = try stage(offset: 0, frames: beat)
        _ = render(s.engine, frames: 2_000)
        s.engine.launch(slot: s.slot, .launch(ClipID()))
        let kept = render(s.engine, frames: 2_000)
        XCTAssertEqual(kept[1_000], heard(3_000), accuracy: 1e-4)
        s.engine.setLaunchQuantum(MusicalTime.ticksPerQuarter)
        s.engine.launch(slot: s.slot, .launch(s.clip))
        s.engine.launch(slot: s.slot, .cancelLaunch(s.clip, at: MusicalTime.ticksPerQuarter))
        let pass = render(s.engine, frames: beat)
        XCTAssertEqual(pass[beat - 2_000], heard(2_000), accuracy: 1e-4)
        let events = Array(sequence(state: s.engine) { $0.launchReports.pop() })
        XCTAssertEqual(events.map(\.state), [.queued, .playing, .queued, .stopped, .queued, .cancelled])
    }
}
