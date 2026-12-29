import EchoelCore
import EchoelDSP
import EchoelKernels
import XCTest
@testable import EchoelEngine

/// A built-in effect kernel on an insert chain, the way its Audio Unit plays it.
private final class KernelInsert: HostedProcessor, @unchecked Sendable {
    let kernel: EffectKernel
    let isBypassed = false
    let insert: InsertID? = nil
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    var sampleRate: Double { kernel.sampleRate }

    init(_ kernel: EffectKernel) { self.kernel = kernel }

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}

    func follow(key: SongKey) { kernel.follow(key: key) }

    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        kernel.process(left: left, right: right, frames: frames)
    }
}

final class ExportTests: XCTestCase {
    private let bar = MusicalTime.ticksPerBar(.common)

    func testCapturedTakeSurvivesRightTrimMixerReopenAndBothExports() throws {
        var take = MIDITake()
        take.noteOn(pitch: 60, velocity: 96, at: 0)
        take.noteOff(pitch: 60, at: 480)
        take.noteOn(pitch: 69, velocity: 80, at: bar)
        take.noteOff(pitch: 69, at: bar + 480)
        let recorded = try XCTUnwrap(take.clip(endingAt: 2 * bar, bar: bar))
        let track = Track(name: "Take", kind: .instrument)
        let id = ClipID()
        var song = Project(tempo: 120, tracks: [track])
        try Command.createClip(track: track.id, id: id, name: "Part", length: recorded.length).apply(to: &song)
        try Command.addNotes(id, recorded.notes).apply(to: &song)
        try Command.placeClip(track: track.id, id: PlacementID(), clip: id, start: recorded.start).apply(to: &song)
        let originalMIDI = MIDIFile.data(for: song)
        try Command.setClipLength(id, length: bar).apply(to: &song)
        try Command.setVolume(.track(track.id), db: -6).apply(to: &song)
        try Command.setPan(.track(track.id), pan: 0.5).apply(to: &song)
        song = try ProjectCodec.decode(ProjectCodec.encode(song))
        let shortened = try XCTUnwrap(song.track(track.id)?.clips.first)
        let cut = try MIDIFileImport.read(MIDIFile.data(for: song))
        XCTAssertEqual(cut.tracks.flatMap(\.notes).map(\.pitch), [60])
        let cutMix = OfflineRender.render(song, sampleRate: 48_000, tailSeconds: 0, ringOutSeconds: 0)
        XCTAssertEqual(cutMix.frameCount, 12_000)
        for edit in try ClipLength.restoreHiddenMIDI(for: shortened, in: song).get() {
            try edit.apply(to: &song)
        }
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(song))
        let restored = try XCTUnwrap(reopened.track(track.id))
        XCTAssertEqual(restored.clips.first?.notes, recorded.notes)
        XCTAssertEqual(restored.mixer.volumeDB, -6)
        XCTAssertEqual(restored.mixer.pan, 0.5)
        XCTAssertEqual(MIDIFile.data(for: reopened), originalMIDI)
        let mix = OfflineRender.render(reopened, sampleRate: 48_000, tailSeconds: 0, ringOutSeconds: 0)
        XCTAssertEqual(mix.frameCount, 108_000)
        XCTAssertTrue(mix.right.dropFirst(96_000).contains { abs($0) > 0.001 })
        let wave = WAVFile.data(left: mix.left, right: mix.right, sampleRate: 48_000)
        XCTAssertEqual(wave.count, 44 + 108_000 * 6)
        XCTAssertEqual(String(decoding: wave[8..<12], as: UTF8.self), "WAVE")
    }

    private func oneNoteSong(start: Tick = 0, length: Tick = 960) throws -> Project {
        var project = Project(tempo: 120)
        let track = TrackID(), clip = ClipID()
        try Command.addTrack(id: track, name: "K", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: track, id: clip, name: "C", length: bar).apply(to: &project)
        try Command.addNotes(clip, [Note(pitch: 60, start: start, length: length)]).apply(to: &project)
        try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        return project
    }

    private func fourTrackSong() throws -> Project {
        var project = Project(name: "Four Tracks", tempo: 120)
        for index in 0..<4 {
            let track = TrackID(), clip = ClipID()
            try Command.addTrack(id: track, name: "Track \(index + 1)", kind: .instrument, index: nil).apply(to: &project)
            try Command.createClip(track: track, id: clip, name: "Part \(index + 1)", length: bar).apply(to: &project)
            try Command.addNotes(clip, [Note(pitch: 48 + index * 5, start: 0, length: 960)]).apply(to: &project)
            try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        }
        return project
    }

    func testAFourTrackSongReopensAndRendersAllStemsOffline() throws {
        let saved = try fourTrackSong()
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(saved))

        XCTAssertEqual(reopened, saved)
        let stems = OfflineRender.stems(of: reopened)
        XCTAssertEqual(stems.map(\.track), reopened.tracks.map(\.id))
        let mix = OfflineRender.render(reopened, sampleRate: 48_000, tailSeconds: 0, ringOutSeconds: 0)
        XCTAssertGreaterThan(mix.peak, 0.01)
        for stem in stems {
            let rendered = OfflineRender.render(reopened, sampleRate: 48_000, tailSeconds: 0, ringOutSeconds: 0,
                                                isolating: stem.track, frameCount: mix.left.count)
            XCTAssertEqual(rendered.left.count, mix.left.count)
            XCTAssertEqual(rendered.right.count, mix.right.count)
            XCTAssertGreaterThan(rendered.peak, 0.01, stem.name)
        }
    }

    func testTheRenderCoversTheSongPlusTheTail() throws {
        let result = OfflineRender.render(try oneNoteSong(start: 960, length: 960), sampleRate: 48_000, tailSeconds: 1)
        // The note ends at tick 1 920 = 1 s; plus a 1 s tail.
        XCTAssertEqual(result.frameCount, 96_000)
        let first = try XCTUnwrap(result.left.firstIndex { Swift.abs($0) > 1e-6 })
        XCTAssertTrue((24_000...24_002).contains(first), "\(first)")
        XCTAssertGreaterThan(result.peak, 0.01)
        XCTAssertLessThan(result.peak, 1)
        XCTAssertTrue(result.left[95_000...].allSatisfy { Swift.abs($0) < 1e-4 }, "the release has rung out")
    }

    func testALongReleaseRingsOutPastTheFixedTailAndThenStops() throws {
        var song = try oneNoteSong(start: 0, length: 960)
        let track = try XCTUnwrap(song.tracks.first?.id)
        try Command.setInstrumentParameter(track, key: SynthParameter.release.key.rawValue, value: 5).apply(to: &song)
        let rate = 48_000.0
        let result = OfflineRender.render(song, sampleRate: rate, tailSeconds: 2)
        // The note ends at 0.5 s; a 2 s fixed tail would stop at 2.5 s, mid-release.
        XCTAssertGreaterThan(result.frameCount, Int(3.5 * rate), "the release is not cut at the fixed tail")
        XCTAssertLessThan(result.frameCount, Int((2.5 + OfflineRender.maximumRingOutSeconds) * rate),
                          "and the render ends once it has died away, before the limit")
        let end = result.left[(result.frameCount - 1_000)...]
        XCTAssertTrue(end.allSatisfy { Swift.abs($0) < 1e-4 }, "the last samples are silence")

        let cut = OfflineRender.render(song, sampleRate: rate, tailSeconds: 2, ringOutSeconds: 0)
        XCTAssertEqual(cut.frameCount, Int(2.5 * rate), "no ring-out keeps the fixed length")
    }

    /// A delay whose repeats lie further apart than a short silence: the export waits through
    /// each gap for the next repeat instead of stopping in it, and the file still ends where the
    /// last repeat dies away, not on the quiet window after it (audit 2026-10-23).
    func testASlowDelaysRepeatsAreAllInTheExportAndItEndsWithThem() throws {
        var song = try oneNoteSong(start: 0, length: 120)
        let track = try XCTUnwrap(song.tracks.first?.id)
        try Command.setInstrumentParameter(track, key: SynthParameter.release.key.rawValue, value: 0.01).apply(to: &song)
        let rate = 48_000.0
        let delay = KernelInsert(EffectKernel(effect: .delay, sampleRate: rate))
        delay.kernel.setParameter(0, 1)     // time, seconds
        delay.kernel.setParameter(1, 0.6)   // feedback
        delay.kernel.setParameter(2, 0.5)   // mix
        let result = OfflineRender.render(song, sampleRate: rate, tailSeconds: 2, effects: [track: [delay]])
        func peak(_ seconds: ClosedRange<Double>) -> Float {
            let from = Int(seconds.lowerBound * rate)
            let to = Swift.min(Int(seconds.upperBound * rate), result.frameCount)
            guard from < to else { return 0 }
            return result.left[from..<to].reduce(Float(0)) { Swift.max($0, Swift.abs($1)) }
        }
        XCTAssertGreaterThan(peak(3.0...3.1), 1e-3, "the third repeat, after a silent gap past the fixed tail")
        XCTAssertGreaterThan(peak(5.0...5.1), 1e-4, "and the fifth")
        let last = try XCTUnwrap(result.left.indices.last)
        let ending: Float = Swift.max(Swift.abs(result.left[last]), Swift.abs(result.right[last]))
        XCTAssertGreaterThanOrEqual(ending, OfflineRender.quietLevel, "the file ends with the sound, not seconds after it")
    }

    /// The song's key reaches an insert through the snapshot (VOX): under the same sung A, a
    /// harmonizer's ison holds D in D major and C in C major, in the export as in playback.
    func testAnInsertSingsInTheSongsKeyInTheExport() throws {
        let rate = 48_000.0
        func isonHertz(root: Int) throws -> Double {
            var song = Project(tempo: 120)
            let track = TrackID(), clip = ClipID()
            try Command.addTrack(id: track, name: "Voice", kind: .instrument, index: nil).apply(to: &song)
            try Command.createClip(track: track, id: clip, name: "A", length: bar).apply(to: &song)
            try Command.addNotes(clip, [Note(pitch: 69, start: 0, length: bar)]).apply(to: &song)
            try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &song)
            try XCTUnwrap(Command.setParameter(.keyRoot, to: Double(root))).apply(to: &song)
            try XCTUnwrap(Command.setParameter(.scale, to: Double(Scale.allCases.firstIndex(of: .major) ?? 0))).apply(to: &song)
            try Command.setInstrumentParameter(track, key: SynthParameter.waveform.key.rawValue, value: 0).apply(to: &song)
            let dry = OfflineRender.render(song, sampleRate: rate, tailSeconds: 0, ringOutSeconds: 0)
            let harmonizer = KernelInsert(EffectKernel(effect: .harmonizer, sampleRate: rate))
            harmonizer.kernel.setParameter(3, 1)                                    // level
            harmonizer.kernel.setParameter(5, Float(HarmonyStyle.ison.rawValue))    // style
            let wet = OfflineRender.render(song, sampleRate: rate, tailSeconds: 0, ringOutSeconds: 0,
                                           effects: [track: [harmonizer]])
            XCTAssertEqual(harmonizer.kernel.key.root, root, "the snapshot handed the insert the song's key")
            let ison = zip(wet.left, dry.left).map { (pair: (Float, Float)) -> Float in pair.0 - pair.1 }
            let end = Int(1.8 * rate)
            return try XCTUnwrap(PitchTracker.frequency(of: Array(ison[(end - 6_000)..<end]), sampleRate: rate))
        }
        XCTAssertEqual(1_200 * log2(try isonHertz(root: 2) / 293.66), 0, accuracy: 5, "D4 under A4 in D major")
        XCTAssertEqual(1_200 * log2(try isonHertz(root: 0) / 261.63), 0, accuracy: 5, "C4 under A4 in C major")
    }

    /// The song's tone system and concert pitch reach the synth's notes in the export — the same
    /// engine that plays live. E4 in just intonation on C sits 13.7 cents below its equal-tempered
    /// 329.63 Hz (5/4 is 386.3 cents, not 400), and A = 442 Hz lifts every class by 7.85 cents.
    func testTheSynthPlaysTheSongsToneSystemAndConcertPitchInTheExport() throws {
        let rate = 48_000.0
        func hertz(_ pitch: Int, tuning: String?, concertPitch: Double?) throws -> Double {
            var song = Project(tempo: 120)
            let track = TrackID(), clip = ClipID()
            try Command.addTrack(id: track, name: "Voice", kind: .instrument, index: nil).apply(to: &song)
            try Command.createClip(track: track, id: clip, name: "A", length: bar).apply(to: &song)
            try Command.addNotes(clip, [Note(pitch: pitch, start: 0, length: bar)]).apply(to: &song)
            try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &song)
            try Command.setInstrumentParameter(track, key: SynthParameter.waveform.key.rawValue, value: 0).apply(to: &song)
            if let tuning, let index = TuningSystem.library.firstIndex(where: { $0.id == tuning }) {
                try XCTUnwrap(Command.setParameter(.tuning, to: Double(index))).apply(to: &song)
            }
            if let concertPitch { try XCTUnwrap(Command.setParameter(.concertPitch, to: concertPitch)).apply(to: &song) }
            let out = OfflineRender.render(song, sampleRate: rate, tailSeconds: 0, ringOutSeconds: 0)
            let end = Int(1.8 * rate)
            return try XCTUnwrap(PitchTracker.frequency(of: Array(out.left[(end - 6_000)..<end]), sampleRate: rate))
        }
        XCTAssertEqual(1_200 * log2(try hertz(64, tuning: nil, concertPitch: nil) / 329.628), 0, accuracy: 2,
                       "the default song is twelve equal steps at A = 440")
        XCTAssertEqual(1_200 * log2(try hertz(64, tuning: "just-major", concertPitch: nil) / 329.628), -13.7, accuracy: 2,
                       "a just major third on C")
        XCTAssertEqual(1_200 * log2(try hertz(69, tuning: nil, concertPitch: 442) / 440), 7.85, accuracy: 2,
                       "concert pitch 442")
    }

    func testAnEmptySongRendersNothing() {
        let result = OfflineRender.render(Project())
        XCTAssertEqual(result.frameCount, 0)
        XCTAssertEqual(result.peak, 0)
    }

    /// The fixed length — the song and its tail, before any ring-out — is known without rendering,
    /// so an export can refuse a song no WAV file holds before the first block (review 2026-10-28,
    /// 2.3) instead of after hours of rendering.
    func testTheFixedLengthIsKnownBeforeTheFirstBlock() throws {
        let song = try oneNoteSong(start: 960, length: 960)
        XCTAssertEqual(OfflineRender.fixedFrameCount(song, sampleRate: 48_000, tailSeconds: 1), 96_000)
        XCTAssertEqual(Int(OfflineRender.fixedFrameCount(song, tailSeconds: 1)),
                       OfflineRender.render(song, tailSeconds: 1, ringOutSeconds: 0).frameCount)
        XCTAssertEqual(OfflineRender.fixedFrameCount(Project()), 0)
        XCTAssertEqual(OfflineRender.fixedFrameCount(song, sampleRate: .nan, tailSeconds: .infinity),
                       OfflineRender.fixedFrameCount(song, sampleRate: 48_000, tailSeconds: 0),
                       "a rate that is no number reads as 48 kHz, a tail that is none as no tail")
        XCTAssertEqual(OfflineRender.fixedFrameCount(song, tailSeconds: 1e9),
                       OfflineRender.fixedFrameCount(song, tailSeconds: OfflineRender.longestTailSeconds),
                       "a tail of a thousand years is the longest tail")

        // The longest song at the slowest tempo lies thirty-three hours in: more than one WAV file
        // can hold, and more than 2³² samples — a number, not an overflow.
        var long = Project(tempo: 20)
        let track = TrackID(), clip = ClipID()
        try Command.addTrack(id: track, name: "K", kind: .instrument, index: nil).apply(to: &long)
        try Command.createClip(track: track, id: clip, name: "C", length: bar).apply(to: &long)
        try Command.addNotes(clip, [Note(pitch: 60, start: 0, length: bar)]).apply(to: &long)
        try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: MusicalTime.maximumTick - bar).apply(to: &long)
        let frames = OfflineRender.fixedFrameCount(long)
        XCTAssertGreaterThan(frames, Int64(WAVFile.maximumFrames(.twentyFour)))
        XCTAssertGreaterThan(frames, Int64(UInt32.max))
        XCTAssertLessThan(frames, Int64(40 * 3_600 * 48_000))
    }

    func testTheExportIsDeterministic() throws {
        let song = try oneNoteSong()
        XCTAssertEqual(OfflineRender.render(song).left, OfflineRender.render(song).left)
    }

    func testTheStreamedRenderIsTheWholeRender() throws {
        let song = try oneNoteSong(start: 960, length: 960)
        var left: [Float] = [], right: [Float] = [], blocks = 0
        let summary = OfflineRender.render(song, tailSeconds: 1, blockFrames: 1_000) { l, r, count in
            XCTAssertLessThanOrEqual(count, 1_000)
            left.append(contentsOf: UnsafeBufferPointer(start: l, count: count))
            right.append(contentsOf: UnsafeBufferPointer(start: r, count: count))
            blocks += 1
        }
        let whole = OfflineRender.render(song, tailSeconds: 1)
        XCTAssertEqual(blocks, 96)
        XCTAssertEqual(summary.frameCount, whole.frameCount)
        XCTAssertEqual(summary.peak, whole.peak)
        XCTAssertEqual(left, whole.left)
        XCTAssertEqual(right, whole.right)
    }

    func testAThrowingBlockStopsTheRender() throws {
        struct Stop: Error {}
        var blocks = 0
        XCTAssertThrowsError(try OfflineRender.render(try oneNoteSong(), blockFrames: 512) { _, _, _ in
            blocks += 1
            if blocks == 3 { throw Stop() }
        })
        XCTAssertEqual(blocks, 3)
    }

    func testFailedFileReplacementNeverOverwritesAnExistingExportInPlace() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? files.removeItem(at: folder)
        }
        let output = folder.appendingPathComponent("export.wav")
        let probe = folder.appendingPathComponent("probe.wav")
        let original = Data(repeating: 0x5A, count: 2_048)
        try original.write(to: output)
        try original.write(to: probe)
        // The file itself remains writable. Its parent does not allow replacement.
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        guard !files.createFile(atPath: probe.path, contents: nil),
              files.isWritableFile(atPath: output.path) else {
            throw XCTSkip("This filesystem cannot reproduce a refused replacement of a writable file.")
        }
        XCTAssertThrowsError(try WAVWriter(url: output, sampleRate: 48_000))
        XCTAssertEqual(try Data(contentsOf: output), original)
        XCTAssertThrowsError(try BW64Writer(url: output, sampleRate: 48_000, channels: 2,
                                            chna: Data(), axml: Data()))
        XCTAssertEqual(try Data(contentsOf: output), original)
    }

    func testExcessFrameCountAfterFirstWriteFailsBeforeAddingOrReading() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try WAVWriter(url: url, sampleRate: 48_000)
        let samples: [Float] = [0.25]
        try samples.withUnsafeBufferPointer { buffer in
            let sample = try XCTUnwrap(buffer.baseAddress)
            try writer.append(left: sample, right: sample, count: 1)
            XCTAssertThrowsError(try writer.append(left: sample, right: sample, count: Int.max)) {
                XCTAssertEqual($0 as? WAVWriter.WriteError, .tooLong)
            }
        }
        try writer.finish()
        XCTAssertEqual(writer.frameCount, 1)
        XCTAssertEqual(try Data(contentsOf: url), WAVFile.data(left: samples, right: samples, sampleRate: 48_000))
    }

    func testTheWriterWritesWhatDataEncodes() throws {
        let left: [Float] = [0, 0.5, -1, 0.25, 2]
        let right: [Float] = [1, 0, 0, -0.25, .nan]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("writer-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try WAVWriter(url: url, sampleRate: 44_100)
        try left.withUnsafeBufferPointer { l in
            try right.withUnsafeBufferPointer { r in
                guard let lp = l.baseAddress, let rp = r.baseAddress else { return XCTFail("no storage") }
                try writer.append(left: lp, right: rp, count: 2)
                try writer.append(left: lp + 2, right: rp + 2, count: 3)
            }
        }
        try writer.finish()
        XCTAssertEqual(writer.frameCount, 5)
        XCTAssertEqual(try Data(contentsOf: url), WAVFile.data(left: left, right: right, sampleRate: 44_100))
    }

    /// A writer of one channel writes a mono file of the two sides averaged (W17): a bake whose
    /// sides came out the same is written mono, and the song holds it as one channel.
    func testAWriterOfOneChannelWritesTheSidesAveraged() throws {
        let left: [Float] = [0.5, -1, 0.25]
        let right: [Float] = [0.5, 0, -0.25]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mono-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try WAVWriter(url: url, sampleRate: 48_000, channels: 1)
        XCTAssertEqual(writer.channels, 1)
        try left.withUnsafeBufferPointer { l in
            try right.withUnsafeBufferPointer { r in
                guard let lp = l.baseAddress, let rp = r.baseAddress else { return XCTFail("no storage") }
                try writer.append(left: lp, right: rp, count: 3)
            }
        }
        try writer.finish()
        let data = try Data(contentsOf: url)
        XCTAssertEqual(data.count, 44 + 3 * 3, "three bytes a frame")
        func u32(_ at: Int) -> UInt32 { data[at..<at + 4].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) } }
        func u16(_ at: Int) -> UInt16 { UInt16(data[at]) | UInt16(data[at + 1]) << 8 }
        XCTAssertEqual(u16(22), 1, "mono")
        XCTAssertEqual(u32(28), 48_000 * 3)
        XCTAssertEqual(u16(32), 3)
        XCTAssertEqual(u32(40), 9)
        func sample(_ frame: Int) -> Int32 {
            let at = 44 + 3 * frame
            let raw = Int32(data[at]) | Int32(data[at + 1]) << 8 | Int32(data[at + 2]) << 16
            return (raw << 8) >> 8
        }
        XCTAssertEqual(sample(0), WAVFile.integer(0.5, bits: 24))
        XCTAssertEqual(sample(1), WAVFile.integer(-0.5, bits: 24))
        XCTAssertEqual(sample(2), 0)
        XCTAssertEqual(WAVFile.maximumFrames(.twentyFour, channels: 1), (Int(UInt32.max) - 36) / 3,
                       "one channel fits twice the frames")
    }

    /// A 32-bit float file keeps what goes past full scale (W17b): Bake Effects writes it, so an
    /// effect that peaks above 0 dBFS opens again with the same peaks. Its header says IEEE float
    /// and counts its frames in a `fact` chunk; an export stays 24-bit integer.
    func testAFloatFileKeepsWhatGoesPastFullScale() throws {
        let left: [Float] = [2.5, -3, 0.25, .nan]
        let right: [Float] = [0, 1.75, -1, .infinity]
        let data = WAVFile.data(left: left, right: right, sampleRate: 44_100, bitDepth: .float32)
        XCTAssertEqual(data.count, 58 + 4 * 2 * 4)
        func u32(_ at: Int) -> UInt32 { data[at..<at + 4].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) } }
        func u16(_ at: Int) -> UInt16 { UInt16(data[at]) | UInt16(data[at + 1]) << 8 }
        func sample(_ index: Int) -> Float { Float(bitPattern: u32(58 + 4 * index)) }
        XCTAssertEqual(u32(4), UInt32(data.count - 8))
        XCTAssertEqual(u32(16), 18, "fmt carries its extension size")
        XCTAssertEqual(u16(20), 3, "IEEE float")
        XCTAssertEqual(u16(22), 2)
        XCTAssertEqual(u32(24), 44_100)
        XCTAssertEqual(u32(28), 44_100 * 8)
        XCTAssertEqual(u16(32), 8)
        XCTAssertEqual(u16(34), 32)
        XCTAssertEqual(u16(36), 0, "no extension")
        XCTAssertEqual(String(decoding: data[38..<42], as: UTF8.self), "fact")
        XCTAssertEqual(u32(42), 4)
        XCTAssertEqual(u32(46), 4, "four frames")
        XCTAssertEqual(String(decoding: data[50..<54], as: UTF8.self), "data")
        XCTAssertEqual(u32(54), 32)
        XCTAssertEqual((0..<8).map(sample), [2.5, 0, -3, 1.75, 0.25, -1, 0, 0],
                       "past full scale as it is, non-finite as silence")
        XCTAssertEqual(WAVFile.maximumFrames(.float32), (Int(UInt32.max) - 50) / 8)

        // The writer writes what `data` encodes, and its header is completed the same way.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("float-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try WAVWriter(url: url, sampleRate: 44_100, bitDepth: .float32)
        try left.withUnsafeBufferPointer { l in
            try right.withUnsafeBufferPointer { r in
                guard let lp = l.baseAddress, let rp = r.baseAddress else { return XCTFail("no storage") }
                try writer.append(left: lp, right: rp, count: 1)
                try writer.append(left: lp + 1, right: rp + 1, count: 3)
            }
        }
        try writer.finish()
        XCTAssertEqual(try Data(contentsOf: url), data)

        // An export is integer PCM and clips at full scale, as before.
        let export = WAVFile.data(left: [2.5], right: [-3], sampleRate: 44_100)
        XCTAssertEqual(export.count, 44 + 6)
        XCTAssertEqual(Array(export[44..<50]), [0xFF, 0xFF, 0x7F, 0x01, 0x00, 0x80])
    }

    /// Count samples, not frames. The writer emits the same bytes across block boundaries.
    func testWAVReportsOnlyActualOverloadsAndReplacements() throws {
        let left: [Float] = [1, -1.5, .nan, -1, 0, .infinity]
        let right: [Float] = [-1, 1.1, 1.5, 0, -.infinity, 1]
        for depth in [WAVFile.BitDepth.sixteen, .twentyFour, .float32] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("counts-\(UUID()).wav")
            defer { try? FileManager.default.removeItem(at: url) }
            let writer = try WAVWriter(url: url, sampleRate: 48_000, bitDepth: depth)
            try left.withUnsafeBufferPointer { l in
                try right.withUnsafeBufferPointer { r in
                    let lp = try XCTUnwrap(l.baseAddress), rp = try XCTUnwrap(r.baseAddress)
                    try writer.append(left: lp, right: rp, count: 2)
                    XCTAssertEqual(writer.clippedSamples, depth == .float32 ? 0 : 2)
                    XCTAssertEqual(writer.silencedSamples, 0)
                    try writer.append(left: lp + 2, right: rp + 2, count: 4)
                }
            }
            try writer.finish()
            XCTAssertEqual(writer.frameCount, 6)
            XCTAssertEqual(writer.clippedSamples, depth == .float32 ? 0 : 3)
            XCTAssertEqual(writer.silencedSamples, 3)
            XCTAssertEqual(try Data(contentsOf: url),
                           WAVFile.data(left: left, right: right, sampleRate: 48_000, bitDepth: depth))
        }
    }

    func testWAVCountsOnlySuccessfulWritesAfterMonoDownmix() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mono-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try WAVWriter(url: url, sampleRate: 44_100, channels: 1)
        let left: [Float] = [2, 2, .nan, 2], right: [Float] = [-2, 1, 0, 0]
        try writer.append(left: left, right: right, count: 0)
        XCTAssertEqual(writer.clippedSamples, 0)
        try writer.append(left: left, right: right, count: 4)
        try writer.finish()
        XCTAssertThrowsError(try writer.append(left: left, right: right, count: 4))
        XCTAssertEqual(writer.frameCount, 4)
        XCTAssertEqual(writer.clippedSamples, 1)
        XCTAssertEqual(writer.silencedSamples, 1)
    }

    func testTheHeaderNeverCountsPastWhatRIFFCanHold() {
        let header = WAVFile.header(frames: .max, sampleRate: 48_000, bitDepth: .twentyFour)
        func u32(_ at: Int) -> UInt32 { header[at..<at + 4].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) } }
        XCTAssertEqual(Int(u32(40)), WAVFile.maximumFrames(.twentyFour) * 6)
        XCTAssertLessThanOrEqual(Int(u32(4)), Int(UInt32.max))
    }

    func testTheWAVHeaderDescribesTheData() {
        let data = WAVFile.data(left: [0, 0.5, -1], right: [1, 0, 0], sampleRate: 44_100)
        XCTAssertEqual(data.count, 44 + 3 * 2 * 3)
        XCTAssertEqual(String(decoding: data[0..<4], as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: data[8..<12], as: UTF8.self), "WAVE")
        XCTAssertEqual(String(decoding: data[36..<40], as: UTF8.self), "data")
        func u32(_ at: Int) -> UInt32 { data[at..<at + 4].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) } }
        func u16(_ at: Int) -> UInt16 { UInt16(data[at]) | UInt16(data[at + 1]) << 8 }
        XCTAssertEqual(u32(4), UInt32(data.count - 8))
        XCTAssertEqual(u16(20), 1)            // PCM
        XCTAssertEqual(u16(22), 2)            // stereo
        XCTAssertEqual(u32(24), 44_100)
        XCTAssertEqual(u32(28), 44_100 * 6)
        XCTAssertEqual(u16(32), 6)
        XCTAssertEqual(u16(34), 24)
        XCTAssertEqual(u32(40), 18)
    }

    func testSamplesEncodeAndClipAtFullScale() {
        XCTAssertEqual(WAVFile.integer(1, bits: 24), 8_388_607)
        XCTAssertEqual(WAVFile.integer(-1, bits: 24), -8_388_607)
        XCTAssertEqual(WAVFile.integer(2, bits: 24), 8_388_607)
        XCTAssertEqual(WAVFile.integer(-7, bits: 16), -32_767)
        XCTAssertEqual(WAVFile.integer(0, bits: 16), 0)
        XCTAssertEqual(WAVFile.integer(.nan, bits: 24), 0)
        // A negative 24-bit sample is written as its two's-complement low three bytes.
        let data = WAVFile.data(left: [-1], right: [0], sampleRate: 48_000)
        XCTAssertEqual(Array(data[44..<47]), [0x01, 0x00, 0x80])
    }
}
