import EchoelCore
import EchoelDSP
import EchoelKernels
import Foundation

/// Renders a whole song faster than real time through the same `EngineCore` that plays it
/// live, so an export sounds exactly like playback (click off). Main thread or a background
/// task — never the render thread: it allocates the output.
public enum OfflineRender {
    public struct Result: Sendable {
        public let left: [Float]
        public let right: [Float]
        public let sampleRate: Double
        /// The largest absolute sample, before any clipping a file format applies.
        public let peak: Float
        public var frameCount: Int { left.count }
    }

    /// What a streamed render produced.
    public struct Summary: Sendable {
        public let frameCount: Int
        public let sampleRate: Double
        /// The largest absolute sample, before any clipping a file format applies.
        public let peak: Float
    }

    /// The longest a render goes on past the fixed tail while something still sounds.
    public static let maximumRingOutSeconds: Double = 30
    /// A tail counts as rung out once this long stays below `quietLevel`: longer than the
    /// built-in delay's longest time, so a repeat that follows a silent gap is waited for — the
    /// window was 0.25 s and cut every repeat of a slower delay (audit 2026-10-23). A plugin
    /// effect that leaves a longer gap is not seen.
    static let quietSeconds: Double = StereoDelay.maximumSeconds + 0.25
    /// −100 dBFS: below anything a 16-bit file can carry.
    static let quietLevel: Float = 1e-5

    /// The song from its start to the end of its last note or audio region, plus `tailSeconds`, and
    /// then on until the sound has died away — a long reverb, a delay, a slow release — for at most
    /// `ringOutSeconds` more. An empty song renders nothing. `samples` are the loaded media files, as for
    /// live playback; a sampler whose file is missing stays silent in the export too. `units` and
    /// `effects` are plugin units prepared at `sampleRate` for this render alone — never the live
    /// ones, which the render thread is calling. Holds the whole song in memory: for a file, use
    /// the streaming form.
    ///
    /// For a stem, `isolating` names the track or return heard (`EngineSnapshot.init`), and
    /// `frameCount` fixes the length — the mix's, so every file of an export lines up — with no
    /// ring-out and silence where the source plays nothing.
    ///
    /// `headphoneSpatial` renders the mix as Headphone Spatial monitoring plays it
    /// (`EngineCore.setHeadphoneSpatial`); off, the export is the stereo mix it always was.
    public static func render(_ project: Project, sampleRate: Double = 48_000, tailSeconds: Double = 2,
                              ringOutSeconds: Double = OfflineRender.maximumRingOutSeconds,
                              samples: [MediaID: SampleBuffer] = [:], units: [TrackID: any HostedInstrument] = [:],
                              effects: [TrackID: [any HostedProcessor]] = [:], masterEffects: [any HostedProcessor] = [],
                              isolating: TrackID? = nil, frameCount: Int? = nil,
                              headphoneSpatial: Bool = false, arrangementSwingOrigin: Tick = 0) -> Result {
        var left: [Float] = [], right: [Float] = []
        let summary = render(project, sampleRate: sampleRate, tailSeconds: tailSeconds, ringOutSeconds: ringOutSeconds,
                             samples: samples,
                             units: units, effects: effects, masterEffects: masterEffects,
                             isolating: isolating, frameCount: frameCount,
                             headphoneSpatial: headphoneSpatial, arrangementSwingOrigin: arrangementSwingOrigin) { l, r, count in
            left.append(contentsOf: UnsafeBufferPointer(start: l, count: count))
            right.append(contentsOf: UnsafeBufferPointer(start: r, count: count))
        }
        return Result(left: left, right: right, sampleRate: summary.sampleRate, peak: summary.peak)
    }

    /// The rates a render runs at: an output rate outside them reads as 48 kHz, so no length
    /// below multiplies into a trap.
    static let rates: ClosedRange<Double> = 8_000...768_000
    /// The longest fixed tail: more silence than that is no tail.
    static let longestTailSeconds: Double = 600

    /// The frames a render of `project` writes before any ring-out — the song to the end of its
    /// last note or audio region, plus `tailSeconds` — without rendering it. For telling before
    /// the first block whether a file can hold the song (`WAVFile.maximumFrames`), instead of
    /// after hours of rendering (review 2026-10-28, 2.3). 0 for an empty song; 64-bit, since a
    /// song may be longer than 2³² samples.
    public static func fixedFrameCount(_ project: Project, sampleRate: Double = 48_000, tailSeconds: Double = 2,
                                       samples: [MediaID: SampleBuffer] = [:], arrangementSwingOrigin: Tick = 0) -> Int64 {
        let plan = PlaybackPlan(compiling: project, arrangementSwingOrigin: arrangementSwingOrigin)
        let rate = renderRate(sampleRate)
        var slots = SlotAssigner(capacity: Track.limit(for: .instrument))
        slots.update(for: project)
        let snapshot = EngineSnapshot(plan: plan, project: project, slots: slots.slots, sampleRate: rate, generation: 1,
                                      samples: samples)
        // A warped region's end without its stretch: the length is known before anything renders.
        let audioEnd = Swift.max(snapshot.audioEnd, RegionWarp.end(of: project, samples: samples, sampleRate: rate))
        guard plan.songEnd > 0 || audioEnd > 0 else { return 0 }
        return fixedFrames(plan: plan, audioEnd: audioEnd, rate: rate, tailSeconds: tailSeconds)
    }

    private static func renderRate(_ sampleRate: Double) -> Double {
        sampleRate.isFinite && rates.contains(sampleRate) ? sampleRate : 48_000
    }

    /// The song's end in samples plus the tail: one tempo map conversion, saturating, never a trap.
    private static func fixedFrames(plan: PlaybackPlan, audioEnd: Int64, rate: Double, tailSeconds: Double) -> Int64 {
        let time = TimeConversion(tempoMap: plan.tempoMap, sampleRate: rate)
        let tail = MusicalTime.integer((Swift.min(Swift.max(tailSeconds.isFinite ? tailSeconds : 0, 0), longestTailSeconds) * rate).rounded())
        let end = Swift.max(time.sample(at: Swift.max(0, plan.songEnd)), audioEnd, 0)
        // Both bounded far below Int64.max: the song by `MusicalTime.maximumTick` and `rates`, the
        // tail by `longestTailSeconds`.
        return end + tail
    }

    /// The same render, handed to `write` one block at a time, so a song of any length needs only
    /// two blocks of memory. `write` may throw to stop; the render stops with it.
    public static func render(_ project: Project, sampleRate: Double = 48_000, tailSeconds: Double = 2,
                              ringOutSeconds: Double = OfflineRender.maximumRingOutSeconds,
                              samples: [MediaID: SampleBuffer] = [:], units: [TrackID: any HostedInstrument] = [:],
                              effects: [TrackID: [any HostedProcessor]] = [:], masterEffects: [any HostedProcessor] = [],
                              isolating: TrackID? = nil, frameCount: Int? = nil,
                              headphoneSpatial: Bool = false,
                              blockFrames: Int = 16_384, arrangementSwingOrigin: Tick = 0,
                              into write: (UnsafePointer<Float>, UnsafePointer<Float>, Int) throws -> Void) rethrows -> Summary {
        let plan = PlaybackPlan(compiling: project, arrangementSwingOrigin: arrangementSwingOrigin)
        let rate = renderRate(sampleRate)
        let core = EngineCore(sampleRate: rate)
        core.setClickEnabled(false)
        // The Spatial Headphone Mix: what Headphone Spatial monitoring plays, from the first sample.
        core.setHeadphoneSpatial(headphoneSpatial)
        var slots = SlotAssigner(capacity: core.slotCapacity)
        slots.update(for: project)
        // Every warped region's stretch and every synth's wavetable, ready before the first block:
        // the export plays what the song plays once its stretches and tables are in (AUD-2).
        let snapshot = EngineSnapshot(plan: plan, project: project, slots: slots.slots, sampleRate: rate, generation: 1,
                                      samples: samples, units: units,
                                      effects: OfflineConvolution.chains(in: project, samples: samples, rate: rate, hosted: effects),
                                      masterEffects: masterEffects, isolating: isolating, renderRecordedMotion: true, warped: RegionWarp.prepare(project, samples: samples),
                                      wavetables: Wavetables.prepare(project, samples: samples))
        guard frameCount != nil || plan.songEnd > 0 || snapshot.audioEnd > 0 else {
            return Summary(frameCount: 0, sampleRate: rate, peak: 0)
        }
        core.publish(snapshot)
        core.play()

        let frames = frameCount.map { Swift.max(0, $0) }
            ?? Int(fixedFrames(plan: plan, audioEnd: snapshot.audioEnd, rate: rate, tailSeconds: tailSeconds))
        let ringOut = frameCount != nil ? 0 : Swift.min(Swift.max(0, ringOutSeconds.isFinite ? ringOutSeconds : 0), maximumRingOutSeconds)
        let limit = frames + Int(ringOut * rate)
        let quietFrames = Swift.max(1, Int(quietSeconds * rate))
        let block = Swift.max(1, blockFrames)
        let left = UnsafeMutablePointer<Float>.allocate(capacity: block)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: block)
        // Ring-out frames after the last audible one, held back: written only if sound follows
        // them, so a file ends where its sound does, not on the quiet window. The loop stops
        // before more than a window and a block are held.
        let holdCapacity = ringOut > 0 ? quietFrames + block : 1
        let heldLeft = UnsafeMutablePointer<Float>.allocate(capacity: holdCapacity)
        let heldRight = UnsafeMutablePointer<Float>.allocate(capacity: holdCapacity)
        defer {
            left.deallocate()
            right.deallocate()
            heldLeft.deallocate()
            heldRight.deallocate()
        }
        // Delay compensation plays everything `total` frames behind its sources, so a device's
        // outputs line up (`DelayCompensation`). An export renders those frames first and drops
        // them: the file, its cue markers, every stem and an ADM file start on the song's first
        // sample, and the end of the song and its tail is not cut by them. Read from the snapshot
        // as the engine plays it (`publish` limits the slots and returns, which recomputes it).
        var leadIn = snapshot.limited(toSlots: core.slotCapacity, returnCapacity: EngineCore.returnCapacity)
            .compensation.total
        while leadIn > 0 {
            let count = Swift.min(block, leadIn)
            left.update(repeating: 0, count: count)
            right.update(repeating: 0, count: count)
            core.render(frameCount: count, left: left, right: right)
            leadIn -= count
        }
        var peak: Float = 0
        var done = 0, written = 0, held = 0
        // One past the last sample that was still audible.
        var lastAudible = 0
        // The song and its fixed tail, then a block at a time while the tail still sounds.
        while done < frames || (done < limit && done - lastAudible < quietFrames) {
            let count = Swift.min(block, (done < frames ? frames : limit) - done)
            left.update(repeating: 0, count: count)
            right.update(repeating: 0, count: count)
            core.render(frameCount: count, left: left, right: right)
            for i in 0..<count {
                let level = Swift.max(Swift.abs(left[i]), Swift.abs(right[i]))
                peak = Swift.max(peak, level)
                if level >= quietLevel || !level.isFinite { lastAudible = done + i + 1 }
            }
            if done < frames {
                try write(left, right, count)
                written += count
            } else {
                let audible = Swift.min(Swift.max(lastAudible - done, 0), count)
                if audible > 0 {
                    if held > 0 { try write(heldLeft, heldRight, held) }
                    written += held
                    held = 0
                    try write(left, right, audible)
                    written += audible
                }
                let rest = Swift.min(count - audible, holdCapacity - held)
                (heldLeft + held).update(from: left + audible, count: rest)
                (heldRight + held).update(from: right + audible, count: rest)
                held += rest
            }
            done += count
        }
        return Summary(frameCount: written, sampleRate: rate, peak: peak)
    }
}

extension OfflineRender {
    /// One file of a stem export: a track or a return, heard on its own.
    public struct Stem: Equatable, Sendable {
        public let track: TrackID
        /// The file name without its extension: the place in the export, then the track's name,
        /// so two tracks of one name stay two files and the files sort in mixer order.
        public let name: String
    }

    /// The stems of the song's mix, in song order: every track the mix hears that plays a note or
    /// an audio region in the arrangement, and every return such a track sends to that the mix
    /// hears. Mute and solo decide as they do for the mix. Rendered `isolating` each one at the
    /// mix's frame count and without the master's inserts, they add up to the mix before those.
    public static func stems(of project: Project, samples: [MediaID: SampleBuffer] = [:]) -> [Stem] {
        var slots = SlotAssigner(capacity: Track.limit(for: .instrument))
        slots.update(for: project)
        let snapshot = EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                      sampleRate: 48_000, generation: 1, samples: samples, renderRecordedMotion: true)
        var playing: [TrackID: [EngineSnapshot.SendTap]] = [:]
        for lane in snapshot.lanes where lane.events.contains(where: Self.isNoteOn) {
            playing[lane.track] = lane.sends
        }
        for lane in snapshot.audioLanes where !lane.regions.isEmpty || RegionWarp.plays(lane.track, in: project, samples: samples) {
            playing[lane.track] = lane.sends
        }
        let heard = { (left: Float, right: Float, mix: EngineSnapshot.MovingMix?) -> Bool in
            left != 0 || right != 0 || mix != nil
        }
        var audible = Set<TrackID>()
        for lane in snapshot.lanes where playing[lane.track] != nil && heard(lane.gainLeft, lane.gainRight, lane.mix) {
            audible.insert(lane.track)
        }
        for lane in snapshot.audioLanes where playing[lane.track] != nil && heard(lane.gainLeft, lane.gainRight, lane.mix) {
            audible.insert(lane.track)
        }
        let fedBuses = Set(playing.values.flatMap { $0.map(\.bus) })
        for lane in snapshot.returns where fedBuses.contains(lane.bus) && heard(lane.gainLeft, lane.gainRight, lane.mix) {
            audible.insert(lane.track)
        }
        let tracks = project.tracks.filter { audible.contains($0.id) }
        let width = Swift.max(2, String(tracks.count).count)
        return tracks.enumerated().map { index, track in
            let number = String(index + 1)
            let place = String(repeating: "0", count: width - number.count) + number
            return Stem(track: track.id, name: place + " " + ProjectLibrary.safeFileName(for: track.name))
        }
    }

    private static func isNoteOn(_ event: PlaybackPlan.NoteEvent) -> Bool {
        if case .noteOn = event.kind { return true }
        return false
    }
}

/// A named position in a WAV file, in its frames: written as a cue point with a label.
public struct WAVCue: Equatable, Sendable {
    public let frame: Int
    public let name: String

    public init(frame: Int, name: String) {
        self.frame = frame
        self.name = name
    }
}

/// A WAV file (RIFF, little-endian, interleaved), stereo unless a writer asks for one channel.
/// 24-bit integer PCM by default, the studio standard for exports and stems, where samples beyond
/// full scale are clipped, never wrapped. 32-bit float keeps them: Bake Effects writes it, so an
/// effect that peaks above 0 dBFS opens again with the same peaks (W17b).
public enum WAVFile {
    /// An existing file may be writable even when its directory refuses replacement.
    /// Opening it anyway would overwrite the header and leave bytes from a previous take.
    static func prepareOutput(at url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    public enum BitDepth: Int, Sendable { case sixteen = 16, twentyFour = 24, float32 = 32 }

    public static func data(left: [Float], right: [Float], sampleRate: Double, bitDepth: BitDepth = .twentyFour,
                            cues: [WAVCue] = []) -> Data {
        let frames = Swift.min(left.count, right.count, maximumFrames(bitDepth))
        let bytesPerSample = bitDepth.rawValue / 8
        let dataSize = frames * 2 * bytesPerSample
        let tail = cueChunks(cues, frames: frames)
        var out = header(frames: frames, sampleRate: sampleRate, bitDepth: bitDepth,
                         trailing: tail.isEmpty ? 0 : dataSize % 2 + tail.count)
        out.reserveCapacity(headerLength(bitDepth) + dataSize)

        var bytes = [UInt8](repeating: 0, count: dataSize)
        var i = 0
        func put(_ sample: Float) {
            let value = word(sample, as: bitDepth)
            for b in 0..<bytesPerSample {
                bytes[i] = UInt8(truncatingIfNeeded: value >> UInt32(8 * b))
                i += 1
            }
        }
        for frame in 0..<frames {
            put(left[frame])
            put(right[frame])
        }
        out.append(contentsOf: bytes)
        if !tail.isEmpty {
            if dataSize % 2 == 1 { out.append(0) }
            out.append(tail)
        }
        return out
    }

    /// The `cue ` chunk and its `LIST`/`adtl` labels for `cues` inside a file of `frames` frames —
    /// the cue points Pro Tools, Logic, Reaper, Resolve and Audition read as markers. A cue past
    /// the end of the file is left out; none at all is no chunk.
    public static func cueChunks(_ cues: [WAVCue], frames: Int) -> Data {
        let kept = cues.filter { $0.frame >= 0 && $0.frame <= frames && $0.frame <= Int(UInt32.max) }
        guard !kept.isEmpty else { return Data() }
        var out = Data()
        out.append(contentsOf: Array("cue ".utf8))
        append(UInt32(4 + 24 * kept.count), to: &out)
        append(UInt32(kept.count), to: &out)
        for (index, cue) in kept.enumerated() {
            let position = UInt32(cue.frame)
            append(UInt32(index + 1), to: &out)                         // cue point id
            append(position, to: &out)                                  // play-order position
            out.append(contentsOf: Array("data".utf8))
            append(UInt32(0), to: &out)                                 // chunk start
            append(UInt32(0), to: &out)                                 // block start
            append(position, to: &out)                                  // sample offset
        }
        var labels = Data()
        labels.append(contentsOf: Array("adtl".utf8))
        for (index, cue) in kept.enumerated() {
            let text = Array(cue.name.utf8.prefix(255)) + [0]
            labels.append(contentsOf: Array("labl".utf8))
            append(UInt32(4 + text.count), to: &labels)
            append(UInt32(index + 1), to: &labels)
            labels.append(contentsOf: text)
            if text.count % 2 == 1 { labels.append(0) }
        }
        out.append(contentsOf: Array("LIST".utf8))
        append(UInt32(labels.count), to: &out)
        out.append(labels)
        return out
    }

    /// The song's markers as cue points of a file rendered from the song's start at `sampleRate`.
    public static func cues(for project: Project, sampleRate: Double) -> [WAVCue] {
        guard sampleRate.isFinite, sampleRate > 0 else { return [] }
        return project.markerSeconds().compactMap { marker in
            let frame = (marker.seconds * sampleRate).rounded()
            guard frame.isFinite, frame >= 0, frame <= Double(UInt32.max) else { return nil }
            return WAVCue(frame: Int(frame), name: marker.name)
        }
    }

    /// The most frames of `channels` (1 or 2) one file can hold: RIFF counts its size in 32 bits —
    /// in stereo about four hours at 48 kHz in 24-bit (715,827,876 frames), six at 16-bit, three
    /// in 32-bit float.
    public static func maximumFrames(_ bitDepth: BitDepth, channels: Int = 2) -> Int {
        (Int(UInt32.max) - (headerLength(bitDepth) - 8)) / (writtenChannels(channels) * bitDepth.rawValue / 8)
    }

    /// 1 or 2: a file holds one channel or two.
    static func writtenChannels(_ channels: Int) -> Int {
        channels == 1 ? 1 : 2
    }

    /// The bytes before the samples: 44 for integer PCM, 58 for float — a format that is not
    /// integer PCM states the size of its format extension (none, 0) and counts its frames in a
    /// `fact` chunk, as the WAVE format asks.
    static func headerLength(_ bitDepth: BitDepth) -> Int {
        bitDepth == .float32 ? 58 : 44
    }

    /// The header for `frames` frames of `channels` (1 or 2).
    static func header(frames: Int, sampleRate: Double, bitDepth: BitDepth, channels requested: Int = 2,
                       trailing: Int = 0) -> Data {
        let bytesPerSample = bitDepth.rawValue / 8
        let channels = writtenChannels(requested)
        let held = Swift.min(Swift.max(0, frames), maximumFrames(bitDepth, channels: channels))
        let dataSize = held * channels * bytesPerSample
        let rate = UInt32(sampleRate > 0 && sampleRate.isFinite ? Swift.min(sampleRate.rounded(), 768_000) : 48_000)
        let float = bitDepth == .float32

        var out = Data(capacity: headerLength(bitDepth))
        out.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(clamping: headerLength(bitDepth) - 8 + dataSize + Swift.max(0, trailing)), to: &out)
        out.append(contentsOf: Array("WAVE".utf8))
        out.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(float ? 18 : 16), to: &out)                      // fmt chunk size
        append(UInt16(float ? 3 : 1), to: &out)                        // IEEE float, or PCM
        append(UInt16(channels), to: &out)
        append(rate, to: &out)
        append(rate * UInt32(channels * bytesPerSample), to: &out)     // byte rate
        append(UInt16(channels * bytesPerSample), to: &out)            // block align
        append(UInt16(bitDepth.rawValue), to: &out)
        if float {
            append(UInt16(0), to: &out)                                // no format extension
            out.append(contentsOf: Array("fact".utf8))
            append(UInt32(4), to: &out)
            append(UInt32(held), to: &out)                             // frames
        }
        out.append(contentsOf: Array("data".utf8))
        append(UInt32(dataSize), to: &out)
        return out
    }

    /// Full scale maps to the largest positive code; non-finite samples become silence.
    static func integer(_ sample: Float, bits: Int) -> Int32 {
        let maximum = Float((1 << (bits - 1)) - 1)
        guard sample.isFinite else { return 0 }
        let clipped = Swift.min(Swift.max(sample, -1), 1)
        return Int32((clipped * maximum).rounded())
    }

    /// `sample` as `bitDepth` writes it, in the low bytes of a word: integer PCM clipped at full
    /// scale, float as it is; a non-finite sample is silence either way.
    static func word(_ sample: Float, as bitDepth: BitDepth) -> UInt32 {
        switch bitDepth {
        case .float32: return (sample.isFinite ? sample : 0).bitPattern
        case .sixteen, .twentyFour: return UInt32(bitPattern: integer(sample, bits: bitDepth.rawValue))
        }
    }

    static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
}

/// Writes a WAV file block by block, so an export never holds the song in memory. The header is
/// written first with the sizes left open and completed by `finish`. Stereo 24-bit by default; a
/// writer of one channel writes the two sides it is given averaged — a bake whose sides came out
/// the same writes a mono file, which a song then holds as one channel (W17) — and a bake is
/// written in 32-bit float (`RegionBake.write`, W17b).
public final class WAVWriter {
    public enum WriteError: Error, Equatable {
        /// The song is longer than one WAV file can hold (`WAVFile.maximumFrames`).
        case tooLong
        /// A source note must be a single bounded, NUL-free UTF-8 string.
        case invalidSourceNote
    }

    private let handle: FileHandle
    private let bitDepth: WAVFile.BitDepth
    private let sampleRate: Double
    /// 1 or 2.
    public let channels: Int
    private var bytes: [UInt8] = []
    public private(set) var frameCount = 0

    /// Creates `url`, replacing a file that is there, for frames of `channels` (1, or 2 for anything else).
    public init(url: URL, sampleRate: Double, bitDepth: WAVFile.BitDepth = .twentyFour, channels: Int = 2) throws {
        try WAVFile.prepareOutput(at: url)
        handle = try FileHandle(forWritingTo: url)
        self.bitDepth = bitDepth
        self.sampleRate = sampleRate
        self.channels = WAVFile.writtenChannels(channels)
        try handle.write(contentsOf: WAVFile.header(frames: 0, sampleRate: sampleRate, bitDepth: bitDepth,
                                                    channels: self.channels))
    }

    /// Appends `count` frames: `left` and `right` side by side, or, in a file of one channel, the
    /// two averaged.
    public func append(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int) throws {
        guard count > 0 else { return }
        guard count <= WAVFile.maximumFrames(bitDepth, channels: channels) - frameCount else { throw WriteError.tooLong }
        let bytesPerSample = bitDepth.rawValue / 8
        let size = count * channels * bytesPerSample
        if bytes.count != size { bytes = [UInt8](repeating: 0, count: size) }
        let depth = bitDepth
        let stereo = channels == 2
        bytes.withUnsafeMutableBufferPointer { out in
            var i = 0
            func put(_ sample: Float) {
                let value = WAVFile.word(sample, as: depth)
                for b in 0..<bytesPerSample {
                    out[i] = UInt8(truncatingIfNeeded: value >> UInt32(8 * b))
                    i += 1
                }
            }
            for frame in 0..<count {
                if stereo {
                    put(left[frame])
                    put(right[frame])
                } else {
                    put((left[frame] + right[frame]) * 0.5)
                }
            }
        }
        try handle.write(contentsOf: bytes)
        frameCount += count
    }

    /// Writes `cues` after the samples (the song's markers, `WAVFile.cues(for:sampleRate:)`), the
    /// sizes into the header, and closes the file.
    public func finish(cues: [WAVCue] = []) throws {
        try finish(cues: cues, sourceNote: nil)
    }

    /// Keep a reviewed source with its PCM without changing the song document.
    /// A RIFF INFO comment is independent of the timeline's cue labels.
    public func finish(cues: [WAVCue] = [], sourceNote: String?) throws {
        var tail = WAVFile.cueChunks(cues, frames: frameCount)
        if let sourceNote, !sourceNote.isEmpty {
            guard sourceNote.utf8.count <= 4_096, !sourceNote.utf8.contains(0) else {
                throw WriteError.invalidSourceNote
            }
            let size = sourceNote.utf8.count + 1
            tail.append(contentsOf: "LIST".utf8)
            WAVFile.append(UInt32(12 + size + size % 2), to: &tail)
            tail.append(contentsOf: "INFOICMT".utf8)
            WAVFile.append(UInt32(size), to: &tail)
            tail.append(contentsOf: sourceNote.utf8)
            tail.append(0)
            if size % 2 == 1 { tail.append(0) }
        }
        let dataSize = frameCount * channels * (bitDepth.rawValue / 8)
        var trailing = 0
        if !tail.isEmpty {
            guard WAVFile.headerLength(bitDepth) - 8 + dataSize + dataSize % 2 + tail.count <= Int(UInt32.max)
            else { throw WriteError.tooLong }
            try handle.seekToEnd()
            // A chunk starts on an even byte: an odd sample block is padded first.
            if dataSize % 2 == 1 { try handle.write(contentsOf: Data([0])) }
            try handle.write(contentsOf: tail)
            trailing = dataSize % 2 + tail.count
        }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: WAVFile.header(frames: frameCount, sampleRate: sampleRate, bitDepth: bitDepth,
                                                    channels: channels, trailing: trailing))
        try handle.close()
    }
}
