import EchoelDSP
import Foundation
import Synchronization

/// Listening to a file in the media browser (Recovery 7): one decoded sample played once from its
/// start, on top of whatever the song plays, at a fixed level below unity. Not part of the song —
/// an export never hears it, the mixer never sees it.
///
/// Threading, as `EngineCore`'s snapshots: the main thread decodes the file (off the render thread,
/// before `play`), hands the take over through one atomic pointer and keeps every take alive until
/// the render thread has said it no longer plays it; the render thread never allocates and never
/// frees. A newer `play` replaces the take that sounds, and `stop` ends it; either way it fades out
/// over a few milliseconds instead of being cut mid-waveform.
public final class PreviewPlayer: @unchecked Sendable {
    /// The level a file is heard at until the musician sets another: −6 dB, so a loud file over a
    /// playing song stays under the song.
    public static let level: Float = 0.5
    /// The listening level's range in decibels, its own and independent of the master fader.
    public static let levelRange: ClosedRange<Double> = -40...0
    /// The first output channel of the cue pair, 3/4, on an interface with at least four outputs.
    public static let cueChannel = 2
    /// How long a start and a stop ramp, in seconds of the file: no click at either edge.
    public static let fadeSeconds: Double = 0.005

    private final class Take: Sendable {
        let buffer: SampleBuffer
        let number: UInt64
        init(_ buffer: SampleBuffer, number: UInt64) {
            self.buffer = buffer
            self.number = number
        }
    }

    // MARK: Shared

    private let pending = Atomic<UnsafeMutableRawPointer?>(nil)
    /// Takes up to this number are asked to stop.
    private let stopRequest = Atomic<UInt64>(0)
    /// The newest take the render thread has let go of, and every older one with it: played to its
    /// end, stopped, or replaced and faded out.
    private let released = Atomic<UInt64>(0)
    // Odd tokens reserve the shared output for a program stream. The stream tap
    // drops any block from before the first full, timestamped render without preview.
    private let programRequest = Atomic<UInt64>(0)
    private let quietToken = Atomic<UInt64>(0)
    private let quietHost = Atomic<UInt64>(0)
    private let discardThrough = Atomic<UInt64>(0)
    /// The listening level as a gain's bits, written on the main thread, read per block.
    private let gainBits = Atomic<UInt32>(PreviewPlayer.level.bitPattern)
    /// Whether listening goes to the cue pair instead of the main one.
    private let cue = Atomic<Bool>(false)
    /// When the newest take the render thread took played its first frame: the host time of the
    /// render call and the frame within it. Written once per take start by the render thread,
    /// guarded by `startVersion` (odd while it writes), so a reader never pairs one take's number
    /// with another's time.
    private let startVersion = Atomic<UInt64>(0)
    private let startNumber = Atomic<UInt64>(0)
    private let startHost = Atomic<UInt64>(0)
    private let startFrame = Atomic<Int64>(0)

    // MARK: Main thread

    private var held: [Take] = []
    private var count: UInt64 = 0

    // MARK: Render thread

    private var current: Take?
    private var elapsed: Int64 = 0
    /// Where the take ends in its own frames: its length, or a stop's fade-out.
    private var end: Double = 0
    private var stopping = false
    /// The take `current` replaced, until it has faded out; its position and end as above. A newer
    /// take waits that long, so there are never more than two.
    private var leaving: Take?
    private var leavingElapsed: Int64 = 0
    private var leavingEnd: Double = 0

    public init() {}

    deinit {
        // A take never taken was never retained by the pointer; `held` releases it.
        _ = pending.exchange(nil, ordering: .acquiringAndReleasing)
    }

    // MARK: - Main thread

    /// Plays `buffer` from its start, replacing what plays. Returns the take's number, which
    /// `isPlaying(_:)` answers for.
    @discardableResult
    public func play(_ buffer: SampleBuffer) -> UInt64 {
        guard !isReservedForProgram else { return 0 }
        count += 1
        let take = Take(buffer, number: count)
        held.append(take)
        if let unseen = pending.exchange(Unmanaged.passUnretained(take).toOpaque(), ordering: .acquiringAndReleasing) {
            // Never taken, and now it never can be.
            let skipped = Unmanaged<Take>.fromOpaque(unseen).takeUnretainedValue()
            held.removeAll { $0 === skipped }
        }
        prune()
        return take.number
    }

    /// How many takes were started so far. It only rises, so a look now and then also finds the
    /// file that began and ended since the last one.
    public var started: UInt64 { count }

    /// Control thread only, in the same serialization domain as play/stop.
    /// Activate before installing the audio tap; remove that tap before deactivation.
    @discardableResult
    public func reserveForProgram(_ active: Bool) -> UInt64 {
        let previous = programRequest.load(ordering: .acquiring)
        guard (previous & 1 == 1) != active else { return previous }
        let next = previous &+ 1
        if active { discardThrough.store(count, ordering: .releasing) }
        programRequest.store(next, ordering: .releasing)
        return next
    }

    public var isReservedForProgram: Bool { programRequest.load(ordering: .acquiring) & 1 == 1 }

    /// Tap callback: a stale reservation, missing timestamp or an in-flight mixed
    /// block never enters the publisher. Use the buffer's real first-frame host time.
    public func permitsProgramBuffer(token: UInt64, hostTime: UInt64) -> Bool {
        guard token & 1 == 1, hostTime > 0,
              programRequest.load(ordering: .acquiring) == token,
              quietToken.load(ordering: .acquiring) == token else { return false }
        let first = quietHost.load(ordering: .acquiring)
        return first > 0 && hostTime >= first
            && quietToken.load(ordering: .acquiring) == token
            && programRequest.load(ordering: .acquiring) == token
    }

    /// Sets the listening level in decibels, clamped to `levelRange`; a value that is not a number
    /// is ignored. The song's own level and the master never move.
    public func setLevel(decibels: Double) {
        guard decibels.isFinite else { return }
        let clamped = Swift.min(Swift.max(decibels, Self.levelRange.lowerBound), Self.levelRange.upperBound)
        gainBits.store(Float(pow(10, clamped / 20)).bitPattern, ordering: .relaxed)
    }

    /// The gain listening plays at now.
    public var gain: Float { Float(bitPattern: gainBits.load(ordering: .relaxed)) }

    /// Sends listening to the cue pair (outputs 3/4) — heard there only while the output has four
    /// channels or more; on a stereo output it stays on the main pair.
    public func setCueOutput(_ on: Bool) { cue.store(on, ordering: .relaxed) }

    public var sendsToCue: Bool { cue.load(ordering: .relaxed) }

    /// The first channel of the pair listening plays on, for an output of `channelCount` channels:
    /// the cue pair when it is chosen and the output has it, else the main pair. Render-thread safe.
    public func firstChannel(channelCount: Int) -> Int {
        Self.firstChannel(cue: cue.load(ordering: .relaxed), channelCount: channelCount)
    }

    public static func firstChannel(cue: Bool, channelCount: Int) -> Int {
        cue && channelCount >= cueChannel + 2 ? cueChannel : 0
    }

    /// Fades out what plays, and a take not yet started never starts.
    public func stop() {
        stopRequest.store(count, ordering: .releasing)
        prune()
    }

    /// Whether take `number` still sounds, or is about to: false once it ended, was stopped or was
    /// replaced. Cheap; a leaf view polls it.
    public func isPlaying(_ number: UInt64) -> Bool {
        prune()
        guard number > 0, number == count else { return false }
        return !isReservedForProgram && discardThrough.load(ordering: .acquiring) < number
            && released.load(ordering: .acquiring) < number && stopRequest.load(ordering: .acquiring) < number
    }

    /// Whether any take sounds.
    public var isPlaying: Bool { isPlaying(count) }

    /// When take `number` played its first frame: the host time of the render call that started
    /// it and the frame within that call. A take stopped before it was heard records the block
    /// its fade-out played in. Nil until the render thread has started it, when a newer
    /// take started since, when the render call carried no host time, or when the render thread is
    /// writing the start at this moment (ask again). The first frame is heard at that host time
    /// plus `frame` frames at the output rate, plus the output's latency.
    public func start(of number: UInt64) -> (hostTime: UInt64, frame: Int64)? {
        let before = startVersion.load(ordering: .sequentiallyConsistent)
        guard before % 2 == 0 else { return nil }
        let taken = startNumber.load(ordering: .sequentiallyConsistent)
        let host = startHost.load(ordering: .sequentiallyConsistent)
        let frame = startFrame.load(ordering: .sequentiallyConsistent)
        guard startVersion.load(ordering: .sequentiallyConsistent) == before,
              number > 0, taken == number, host != 0 else { return nil }
        return (host, frame)
    }

    /// The takes the main thread still keeps alive — for the tests: it drops every take the render
    /// thread can no longer reach.
    public var heldTakes: Int {
        prune()
        return held.count
    }

    private func prune() {
        let done = released.load(ordering: .acquiring)
        // The render thread reaches the take that plays and the one it replaced until it releases
        // them, and a newer one waiting in `pending`; nothing older.
        held.removeAll { $0.number <= done }
    }

    // MARK: - Render thread

    /// Adds the take that sounds into `left` and `right` (`frames` each), at an output rate of
    /// `outputRate`. Render-thread safe: no allocation, no lock, no release of the last reference.
    /// `hostTime` is the host time of the render call and `offset` the frame within it that
    /// `left` and `right` start at; a take that starts here records both (`start(of:)`).
    public func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int,
                       outputRate: Double, hostTime: UInt64 = 0, offset: Int = 0) {
        guard frames > 0, outputRate.isFinite, outputRate > 0 else { return }
        if leaving == nil, let pointer = pending.exchange(nil, ordering: .acquiringAndReleasing) {
            if let replaced = current {
                let rate = replaced.buffer.sampleRate
                leavingElapsed = elapsed
                leavingEnd = Swift.min(end, Double(elapsed) * rate / outputRate + Self.fadeSeconds * rate)
            }
            leaving = current
            let take = Unmanaged<Take>.fromOpaque(pointer).takeUnretainedValue()
            current = take
            elapsed = 0
            end = Double(take.buffer.frameCount)
            stopping = false
        }
        let token = programRequest.load(ordering: .acquiring)
        let reserved = token & 1 == 1
        if reserved || (current?.number ?? .max) <= discardThrough.load(ordering: .acquiring) {
            // Clear the render reference before the control thread may prune its held reference.
            let discarded = current?.number ?? leaving?.number
            current = nil
            leaving = nil
            if let discarded { released.store(discarded, ordering: .releasing) }
            // A reservation that begins in a later chunk can't certify the earlier
            // frames in that render call. Wait until a full call begins muted.
            if reserved, offset == 0, hostTime != 0, quietToken.load(ordering: .acquiring) != token {
                quietHost.store(hostTime, ordering: .releasing)
                quietToken.store(token, ordering: .releasing)
            }
            return
        }
        var ended: UInt64 = 0
        if let take = leaving {
            let buffer = take.buffer
            let step = buffer.sampleRate / outputRate
            buffer.add(intoLeft: left, right: right, count: frames, elapsed: leavingElapsed, step: step, offset: 0,
                       length: leavingEnd, fade: Self.fadeSeconds * buffer.sampleRate, envelope: RegionEnvelope(gain: gain))
            leavingElapsed += Int64(frames)
            if Double(leavingElapsed) * step >= leavingEnd { ended = take.number }
        }
        if ended > 0 {
            leaving = nil
            released.store(ended, ordering: .releasing)
            ended = 0
        }
        if let take = current {
            let buffer = take.buffer
            let step = buffer.sampleRate / outputRate
            let fade = Self.fadeSeconds * buffer.sampleRate
            if !stopping, stopRequest.load(ordering: .acquiring) >= take.number {
                stopping = true
                end = Swift.min(end, Double(elapsed) * step + fade)
            }
            // The first block that plays the take records where: a block of no frames or at no usable
            // rate never reaches here, so it records no start that was not heard.
            if elapsed == 0 { recordStart(take.number, hostTime: hostTime, offset: offset) }
            let envelope = RegionEnvelope(gain: gain)
            buffer.add(intoLeft: left, right: right, count: frames, elapsed: elapsed, step: step,
                       offset: 0, length: end, fade: fade, envelope: envelope)
            elapsed += Int64(frames)
            if Double(elapsed) * step >= end { ended = take.number }
        }
        // The block's `take` and `buffer` are gone here. Dropping `current` now leaves the main
        // thread's `held` with the last reference, and only `released` lets `prune` drop it there:
        // published while a local still held the take, the main thread could let go first and the
        // last release, with the buffer's `free`, would fall on this thread.
        // `released` speaks for every older take too, so one that ends first waits for the other.
        guard ended > 0, leaving == nil else { return }
        current = nil
        released.store(ended, ordering: .releasing)
    }

    /// Render thread: the take's start, behind `startVersion` (odd while writing).
    private func recordStart(_ number: UInt64, hostTime: UInt64, offset: Int) {
        let version = startVersion.load(ordering: .relaxed)
        startVersion.store(version &+ 1, ordering: .sequentiallyConsistent)
        startNumber.store(number, ordering: .sequentiallyConsistent)
        startHost.store(hostTime, ordering: .sequentiallyConsistent)
        startFrame.store(Int64(offset), ordering: .sequentiallyConsistent)
        startVersion.store(version &+ 2, ordering: .sequentiallyConsistent)
    }
}
