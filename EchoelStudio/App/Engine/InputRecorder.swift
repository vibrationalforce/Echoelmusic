import AVFoundation
import EchoelCore
import EchoelEngine
import Foundation
import Synchronization

/// The render-thread half of recording: a sink node hands every input block to `receive`,
/// which copies the track's input channel — or its pair, left and right side by side — into a
/// ring while a take is armed and notes the
/// playhead at the take's first frame. No locks, no allocation, no I/O — the file is written
/// by a `TakeWriter` that drains the ring. One recorder per built graph: a take keeps the one it
/// began on until its file is written, and a rebuilt graph gets a new one (`TakeLifecycle`).
final class InputRecorder: @unchecked Sendable {
    let liveSetTap = LiveInputTap()
    /// The sink's negotiated width, before starting the engine can change the route.
    let connectedChannels: Int
    let single: SingleInputTake
    /// Independent, opt-in input one. No reader ever takes samples from the disk writer.
    let voice: VoiceInputBuffer
    private let core: EngineCore
    private let start = Atomic<Int64>(-1)
    private let startPlayedFrames = Atomic<Int64>(-1)
    private let channel = Atomic<Int>(0)
    private let paired = Atomic<Bool>(false)
    /// Reserved only on an interface with two stereo pairs. Two seconds at the graph rate.
    let simultaneous: PairedInputTake?
    private let secondChannel = Atomic<Int>(-1)
    /// Skip the optional group owner on ordinary inputs. The recorder waits for any block that
    /// already borrowed the group, even after this fast-path flag has been cleared.
    private let groupEnabled = Atomic<Bool>(false)
    private let scratch: UnsafeMutablePointer<Float>
    private static let scratchFrames = 8_192

    /// Ten seconds of headroom for a pair: the writer drains every 50 ms, so only a stalled disk
    /// drops audio. The capacity is even, so a full ring drops whole stereo frames, never a side.
    init(core: EngineCore, sampleRate: Double, inputChannels: Int) {
        connectedChannels = inputChannels
        simultaneous = inputChannels >= 4 ? PairedInputTake(capacityFrames: Int(sampleRate * 2)) : nil
        self.core = core
        voice = VoiceInputBuffer(capacity: Int(sampleRate / 2))
        single = SingleInputTake(capacityFrames: Int(Swift.max(sampleRate, 8_000) * 10))
        scratch = .allocate(capacity: Self.scratchFrames)
        scratch.initialize(repeating: 0, count: Self.scratchFrames)
    }

    deinit {
        scratch.deallocate()
    }

    /// Main thread: the next input block starts a take, from input `channel` (0-based) — with
    /// `pair`, from it and the input after it, interleaved left, right in the ring.
    func arm(channel: Int, pair: Bool, second: Int? = nil) {
        secondChannel.store(second ?? -1, ordering: .relaxed)
        self.channel.store(Swift.max(0, channel), ordering: .releasing)
        paired.store(pair, ordering: .releasing)
        start.store(-1, ordering: .releasing)
        startPlayedFrames.store(-1, ordering: .releasing)
        if second != nil {
            simultaneous?.arm()
            groupEnabled.store(true, ordering: .releasing)
        } else {
            single.arm()
        }
    }

    /// Main thread: input after this is no longer recorded. Idempotent.
    func disarm() {
        single.stop()
        groupEnabled.store(false, ordering: .releasing)
        simultaneous?.stop()
    }

    var truncatedSingle: Bool { secondChannel.load(ordering: .acquiring) < 0 && single.isTruncated }

    var truncatedGroup: Bool { secondChannel.load(ordering: .acquiring) >= 0 && simultaneous?.isTruncated == true }

    /// The output sample the playhead stood at when the take's first frame arrived; −1 before.
    var startSample: Int64 { secondChannel.load(ordering: .acquiring) >= 0 ? simultaneous?.startSample ?? -1 : start.load(ordering: .acquiring) }

    /// `EngineCore.playedFrames` when the take's first frame arrived: the clock a loop's wraps are
    /// counted on, so the file can be cut into passes (Loop record).
    var startPlayed: Int64 { secondChannel.load(ordering: .acquiring) >= 0 ? simultaneous?.startPlayed ?? -1 : startPlayedFrames.load(ordering: .acquiring) }

    /// Render thread.
    func receive(_ list: UnsafePointer<AudioBufferList>, frames: Int, sampleTime: Int64? = nil) {
        guard frames > 0 else { return }
        // A live set is independent of play, loop, count-in and incoming transport.
        liveSetTap.append(frames: frames, sampleTime: sampleTime) { index in
            let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
            var lane = index
            for b in 0..<min(inputs.count, Track.inputChannelLimit) {
                let width = Int(inputs[b].mNumberChannels)
                guard width > 0 else { return nil }
                if lane < width {
                    guard let s = source(inputs, .init(buffer: b, lane: lane), frames: frames),
                          s.held >= frames else { return nil }
                    return .init(first: UnsafePointer(s.data + s.lane), stride: s.stride, frames: s.held)
                }
                lane -= width
            }
            return nil
        }
        monitor(list, frames: frames)
        voice.receive(frames: frames) {
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
            guard let first = buffers.first, let data = first.mData?.assumingMemoryBound(to: Float.self) else {
                return nil
            }
            let samples = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            return (UnsafeBufferPointer(start: data, count: samples), Int(first.mNumberChannels))
        }
        if groupEnabled.load(ordering: .acquiring), let group = simultaneous, group.beginBlock() {
            defer { group.endBlock() }
            guard core.acceptsRecordedInput else { return }
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
            let first = channel.load(ordering: .relaxed), second = secondChannel.load(ordering: .relaxed)
            func input(_ index: Int) -> PairedInputTake.Source? {
                // Core Audio can describe four mono buffers, two stereo buffers or one interleaved block.
                var lane = index
                for buffer in 0..<min(buffers.count, Track.inputChannelLimit) {
                    let width = Int(buffers[buffer].mNumberChannels)
                    if lane < width {
                        guard let s = source(buffers, .init(buffer: buffer, lane: lane), frames: frames) else { return nil }
                        return .init(first: UnsafePointer(s.data + s.lane), stride: s.stride, frames: s.held)
                    }
                    lane -= width
                }
                return nil
            }
            let lead = group.startSample < 0 ? Int(min(max(core.countInLeadFrames, 0), Int64(frames))) : 0
            group.append(input(first), input(first + 1), input(second), input(second + 1), frames: frames,
                         skipping: lead, positionAfterBlock: core.positionSample, playedAfterBlock: core.playedFrames)
            return
        }
        guard single.beginBlock() else { return }
        defer { single.endBlock() }
        // While a count-in clicks nothing is recorded: the take starts on its downbeat.
        guard core.acceptsRecordedInput else { return }
        var lead = 0
        if start.load(ordering: .relaxed) < 0 {
            // The frames of this block before a count-in's downbeat inside it are no part of the
            // take; 0 without a count-in.
            lead = Int(Swift.min(Swift.max(core.countInLeadFrames, 0), Int64(frames)))
            // The playhead has already moved past the block that plays with this input block.
            let taken = Int64(frames - lead)
            startPlayedFrames.store(core.playedFrames - taken, ordering: .releasing)
            start.store(Swift.max(0, core.positionSample - taken), ordering: .releasing)
        }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        let wanted = channel.load(ordering: .acquiring)
        let pair = paired.load(ordering: .acquiring)
        // One buffer per channel, or all channels interleaved in one; a channel the input lacks
        // ends the take, and a pair's missing right records its left (`InputLanes`).
        let perBuffer = buffers.count > 0 ? Int(buffers[0].mNumberChannels) : 1
        guard let lanes = InputLanes.resolve(left: wanted, right: pair ? wanted + 1 : wanted,
                                             buffers: buffers.count, channelsPerBuffer: perBuffer) else {
            single.inputIsMissing()
            return
        }
        guard let left = source(buffers, lanes.left, frames: frames) else { return }
        guard pair else {
            guard left.held > lead else { return }
            copy(left.data + lead * left.stride, lane: left.lane, stride: left.stride, held: left.held - lead) {
                single.write($0, count: $1)
            }
            return
        }
        guard let right = source(buffers, lanes.right, frames: frames) else { return }
        // Left and right side by side; a frame is written whole or not at all.
        let whole = Swift.min(left.held, right.held)
        let step = Self.scratchFrames / 2
        var done = lead
        while done < whole {
            let n = Swift.min(whole - done, step)
            for i in 0..<n {
                scratch[2 * i] = left.data[(done + i) * left.stride + left.lane]
                scratch[2 * i + 1] = right.data[(done + i) * right.stride + right.lane]
            }
            single.write(scratch, count: 2 * n)
            done += n
        }
    }

    /// One input's samples in the block: its buffer's data, its lane and stride there, and the
    /// frames the buffer really holds, whatever the frame count claims.
    private func source(_ buffers: UnsafeMutableAudioBufferListPointer, _ place: InputLanes.Lane,
                        frames: Int) -> (data: UnsafeMutablePointer<Float>, lane: Int, stride: Int, held: Int)? {
        guard place.buffer < buffers.count else { return nil }
        let buffer = buffers[place.buffer]
        guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return nil }
        let stride = Swift.max(1, Int(buffer.mNumberChannels))
        guard place.lane < stride else { return nil }
        return (data, place.lane, stride, held(buffer, frames: frames, stride: stride))
    }

    /// Every input a track monitors, to the engine — whether or not a take runs.
    private func monitor(_ list: UnsafePointer<AudioBufferList>, frames: Int) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        let inputs = core.inputs
        // One block of every input at once: the render lines a pair's two sides up only between
        // two of them, never with one side written and the other not yet.
        inputs.writeBlock { copyMonitored(buffers, to: inputs, frames: frames) }
    }

    private func copyMonitored(_ buffers: UnsafeMutableAudioBufferListPointer, to inputs: InputMonitor, frames: Int) {
        if buffers.count > 1 {
            for (channel, buffer) in buffers.enumerated() where inputs.isWanted(channel) {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let stride = Swift.max(1, Int(buffer.mNumberChannels))
                copy(data, lane: 0, stride: stride, held: held(buffer, frames: frames, stride: stride)) {
                    inputs.write(channel: channel, $0, count: $1)
                }
            }
        } else if let buffer = buffers.first, let data = buffer.mData?.assumingMemoryBound(to: Float.self) {
            let stride = Swift.max(1, Int(buffer.mNumberChannels))
            for channel in 0..<Swift.min(stride, InputMonitor.channelLimit) where inputs.isWanted(channel) {
                copy(data, lane: channel, stride: stride, held: held(buffer, frames: frames, stride: stride)) {
                    inputs.write(channel: channel, $0, count: $1)
                }
            }
        }
    }

    /// Frames the buffer really holds, whatever the frame count claims.
    private func held(_ buffer: AudioBuffer, frames: Int, stride: Int) -> Int {
        Swift.min(frames, Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * stride))
    }

    /// One channel of a buffer, de-interleaved through `scratch` when it must be.
    private func copy(_ data: UnsafeMutablePointer<Float>, lane: Int, stride: Int, held: Int,
                      to write: (UnsafePointer<Float>, Int) -> Void) {
        guard stride > 1 else {
            write(UnsafePointer(data), held)
            return
        }
        var done = 0
        while done < held {
            let n = Swift.min(held - done, Self.scratchFrames)
            for i in 0..<n { scratch[i] = data[(done + i) * stride + lane] }
            write(UnsafePointer(scratch), n)
            done += n
        }
    }

    nonisolated static func makeSinkNode(_ recorder: InputRecorder) -> AVAudioSinkNode {
        AVAudioSinkNode { @Sendable stamp, frameCount, list in
            let time = stamp.pointee.mFlags.contains(.sampleTimeValid) ? Int64(exactly: stamp.pointee.mSampleTime) : nil
            recorder.receive(list, frames: Int(frameCount), sampleTime: time)
            return noErr
        }
    }
}

/// Writes a take to a 32-bit float CAF file of one or two channels from the recorder's ring —
/// a pair arrives left, right side by side — off the main thread.
actor TakeWriter {
    enum WriterError: Error { case noFormat, writeFailed }

    /// 1 for one input, 2 for a pair.
    nonisolated let channels: Int
    private var file: AVAudioFile?
    private var otherFile: AVAudioFile?
    private let group: PairedInputTake?
    private var writeFailed = false
    private let chunk: AVAudioPCMBuffer
    /// A pair's samples as the ring holds them, before they are split into the two channels;
    /// empty for one input.
    private var woven: [Float]
    private let ring: AudioRing
    /// Frames written so far; after a failed write, what the file holds.
    private(set) var frames = 0
    /// A take may not outgrow what the song can load again: longer audio is never written, so
    /// the take ends at the limit instead of being refused whole when it is read back.
    private let maximumFrames: Int

    /// True once the last permitted frame has been written, even on an exact fit.
    private(set) var reachedLimit = false

    init(url: URL, sampleRate: Double, channels: Int, ring: AudioRing, other: (URL, PairedInputTake)? = nil) throws {
        group = other?.1
        let width = channels == 2 ? 2 : 1
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                         channels: AVAudioChannelCount(width), interleaved: false),
              let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384) else {
            throw WriterError.noFormat
        }
        file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
                               interleaved: false)
        if let other {
            otherFile = try AVAudioFile(forWriting: other.0, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                        interleaved: false)
        }
        self.chunk = chunk
        self.channels = width
        woven = [Float](repeating: 0, count: width == 2 ? (other == nil ? 2 : 4) * Int(chunk.frameCapacity) : 0)
        self.ring = ring
        maximumFrames = Int(AudioFileImport.longestSeconds(atRate: sampleRate) * sampleRate)
        // A block that arrived as the previous take was stopped would otherwise open this one.
        ring.discardAvailable()
    }

    /// Writes whatever is waiting in the ring.
    func drain() throws {
        guard !writeFailed else { throw WriterError.writeFailed }
        guard !reachedLimit, let file else { return }
        guard let channelData = chunk.floatChannelData else {
            writeFailed = true
            throw WriterError.writeFailed
        }
        let data = channelData[0]
        let capacity = Int(chunk.frameCapacity)
        while true {
            // In frames: the ring holds whole ones, so a pair always reads an even count.
            let n: Int
            if let group {
                n = woven.withUnsafeMutableBufferPointer { values in
                    guard let base = values.baseAddress else { return 0 }
                    return group.read(into: base, frames: capacity)
                }
            } else if channels == 2 {
                let right = channelData[1]
                let ring = ring
                n = woven.withUnsafeMutableBufferPointer { pair -> Int in
                    guard let base = pair.baseAddress else { return 0 }
                    let got = ring.read(into: base, count: 2 * capacity) / 2
                    for i in 0..<got {
                        data[i] = base[2 * i]
                        right[i] = base[2 * i + 1]
                    }
                    return got
                }
            } else {
                n = ring.read(into: data, count: capacity)
            }
            guard n > 0 else { return }
            let window = TakeLifecycle.WriteWindow(maximum: maximumFrames, written: frames, offered: n)
            let kept = window.count
            guard kept > 0 else { reachedLimit = true; return }
            chunk.frameLength = AVAudioFrameCount(kept)
            do {
                if let otherFile {
                    for i in 0..<kept {
                        data[i] = woven[4 * i]
                        channelData[1][i] = woven[4 * i + 1]
                    }
                    try file.write(from: chunk)
                    for i in 0..<kept {
                        data[i] = woven[4 * i + 2]
                        channelData[1][i] = woven[4 * i + 3]
                    }
                    try otherFile.write(from: chunk)
                } else {
                    try file.write(from: chunk)
                }
            } catch {
                writeFailed = true
                throw error
            }
            frames += kept
            if window.reachesLimit { reachedLimit = true; return }
        }
    }

    /// Writes the rest, closes the file and returns its length in frames.
    func finish() throws -> Int {
        defer {
            file = nil
            otherFile = nil
        }
        try drain()
        return frames
    }
}

/// A finished take, ready to become a region.
struct RecordedTake: Sendable {
    let url: URL
    let sampleRate: Double
    /// See `InputRecorder.startSample`.
    let startSample: Int64
    /// 1 for one input, 2 for a pair (`TakeWriter.channels`).
    let channels: Int
    /// See `InputRecorder.startPlayed`.
    let startPlayed: Int64
    /// Output plus input latency in samples, as the session reported it when the take began.
    let latency: Int64
    /// The tempo map the engine played when the take began — a followed clock's, not the song's,
    /// while following one. `startSample` was stamped against it, so the take is placed with it:
    /// the map at the stop may be a drifted clock's, under which the same sample is a later tick
    /// (`RecordingPlacement`, review 2026-10-28, 2.2).
    let tempoMap: TempoMap
    /// The loop the song ran over while the take recorded, nil while it did not loop; and
    /// `EngineCore.playedFrames` at each of its wraps. The take's passes are cut from them.
    let loop: Range<Tick>?
    let wraps: [Int64]
    /// A write failed: the take is what the file held until then, and of two files one may hold a last piece more.
    let isCutShort: Bool
}
