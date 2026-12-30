import AudioToolbox
import AVFoundation
import EchoelCore
import EchoelKernels
import Foundation
import Synchronization

/// A unit that sings in the song's key: Echoel's own effects (`StandardEffectUnit`), whose
/// harmonizer has choir styles in the key (VOX). No Audio Unit API carries a key, so the engine's
/// snapshot hands it to every insert and `HostedEffect` passes it on to a unit that takes it.
public protocol SongKeyFollowing: AnyObject {
    /// Any thread, the render thread included: must not allocate or lock.
    func follow(key: SongKey)
}

/// A unit that reads a level to move other values with: Echoel's Envelope Follower
/// (`StandardEffectUnit`). No Audio Unit API carries such a level, so `HostedEffect` asks its owner.
public protocol ModulationLevelReading: AnyObject {
    /// The level after the last block, 0 … 1; nil when the unit reads none. Any thread, the render
    /// thread included: must not allocate or lock.
    var modulationLevel: Double? { get }
}

/// A unit whose detector can hear another sound in place of its own: Echoel's Compressor and
/// Squish (`StandardEffectUnit`). The unit has one input bus, so the engine's key (`Insert.keyInput`)
/// reaches it through `HostedEffect` and this door, not through the Audio Unit API.
public protocol KeyInputHearing: AnyObject {
    /// The sound for the unit's next render block, as many samples a side as that block has
    /// frames, or nil on both sides for none. Render thread only, in the thread that then calls the
    /// render block: must not allocate or lock.
    func hear(keyLeft: UnsafePointer<Float>?, keyRight: UnsafePointer<Float>?)
}

/// An Audio Unit effect on a track's insert chain, processed inside the engine's own render
/// pass like `HostedUnit`. The unit pulls the track's stereo bus through a pull-input block made
/// once, here; its output replaces the bus.
///
/// Built on the main thread from a unit whose render resources are allocated at the engine's
/// rate. The render thread only calls the blocks and writes buffers allocated here.
public final class HostedEffect: HostedProcessor, @unchecked Sendable {
    public let sampleRate: Double
    public let maximumFrames: Int
    /// A bypassed effect is skipped; the bus passes through unchanged.
    public let isBypassed: Bool
    /// The insert this effect plays, so the song's automation of it finds it.
    public let insert: InsertID?
    /// Main thread only: read when a snapshot is compiled, replaced when the unit's tree changes
    /// (`updateParameterRanges`); the render thread never reads it.
    public private(set) var parameterRanges: [UInt64: ClosedRange<Float>]
    /// The unit's output bus: 2 channels, or 1 where it is mono, which plays on both sides
    /// (`UnitPreparation.Layout`). A mono INPUT needs no telling: the unit's pull asks for one
    /// buffer, and hears the bus summed at half each.
    public let outputChannels: Int

    private let renderBlock: AURenderBlock
    private let scheduleParameter: AUScheduleParameterBlock?
    private let owner: AnyObject?
    /// The owner, when it sings in the song's key; found once, here, not on the render thread.
    private let keyFollower: (any SongKeyFollowing)?
    /// The owner, when it reads a level (`envelope.1`); found once, here.
    private let levelReader: (any ModulationLevelReading)?
    /// The owner, when its detector can hear a key; found once, here.
    private let keyListener: (any KeyInputHearing)?
    /// What the unit's host blocks read, when they were set on it.
    private let clock: HostClock?
    private let outLeft: UnsafeMutablePointer<Float>
    private let outRight: UnsafeMutablePointer<Float>
    /// The bus summed to one channel, for a unit with a mono input that hands no buffer of its own.
    private let inMono: UnsafeMutablePointer<Float>
    private let list: UnsafeMutableAudioBufferListPointer
    /// Render thread only: what the pull-input block hands the unit during one `process` call.
    private var inLeft: UnsafeMutablePointer<Float>?
    private var inRight: UnsafeMutablePointer<Float>?
    private var sampleTime: Double = 0
    private var pullInput: AURenderPullInputBlock?
    /// Render thread only, like `process`: a bypassed insert's effect stays loaded and stands still.
    public var hasPlayed: Bool { sampleTime > 0 }
    /// Blocks the effect refused: written on the render thread, read from any.
    private let failures = Atomic<Int>(0)
    public var renderFailures: Int { failures.load(ordering: .relaxed) }

    /// The unit's own latency (`AUAudioUnit.latency`), asked each time a snapshot is compiled on
    /// the main thread, so a unit whose latency follows its settings is compensated as it is
    /// now; 0 while bypassed, because the engine then skips it.
    public var latencyFrames: Int {
        guard !isBypassed, let unit = owner as? AUAudioUnit else { return 0 }
        return PluginLatency.frames(seconds: unit.latency, sampleRate: sampleRate)
    }

    public init(render: @escaping AURenderBlock, sampleRate: Double, maximumFrames: Int, isBypassed: Bool = false,
                owner: AnyObject?, insert: InsertID? = nil, scheduleParameter: AUScheduleParameterBlock? = nil,
                parameterRanges: [UInt64: ClosedRange<Float>] = [:], clock: HostClock? = nil,
                outputChannels: Int = 2) {
        renderBlock = render
        self.outputChannels = outputChannels == 1 ? 1 : 2
        self.clock = clock
        self.insert = insert
        self.scheduleParameter = scheduleParameter
        self.parameterRanges = parameterRanges
        self.sampleRate = sampleRate
        self.maximumFrames = Swift.max(1, maximumFrames)
        self.isBypassed = isBypassed
        self.owner = owner
        keyFollower = owner as? any SongKeyFollowing
        levelReader = owner as? any ModulationLevelReading
        keyListener = owner as? any KeyInputHearing
        outLeft = .allocate(capacity: self.maximumFrames)
        outLeft.initialize(repeating: 0, count: self.maximumFrames)
        outRight = .allocate(capacity: self.maximumFrames)
        outRight.initialize(repeating: 0, count: self.maximumFrames)
        inMono = .allocate(capacity: self.maximumFrames)
        inMono.initialize(repeating: 0, count: self.maximumFrames)
        list = AudioBufferList.allocate(maximumBuffers: 2)
        // Made once: forming a closure on the render thread would allocate.
        pullInput = { [unowned self] _, _, frames, _, input in
            self.fill(input, frames: Int(frames))
        }
    }

    deinit {
        outLeft.deallocate()
        outRight.deallocate()
        inMono.deallocate()
        free(list.unsafeMutablePointer)
    }

    /// The unit replaced its parameter tree: the ranges the next snapshot compiles automation
    /// against. Main thread only, like the read.
    public func updateParameterRanges(_ ranges: [UInt64: ClosedRange<Float>]) {
        parameterRanges = ranges
    }

    /// Render thread: the unit's input is the bus, in its own buffers or pointed at ours.
    private func fill(_ input: UnsafeMutablePointer<AudioBufferList>, frames: Int) -> AUAudioUnitStatus {
        guard let inLeft, let inRight, frames <= maximumFrames else { return kAudioUnitErr_TooManyFramesToProcess }
        let buffers = UnsafeMutableAudioBufferListPointer(input)
        if buffers.count == 1 {
            // A mono input: the bus summed, each side at half, into the unit's buffer or ours.
            let target = buffers[0].mData?.assumingMemoryBound(to: Float.self) ?? inMono
            let count = buffers[0].mData == nil ? frames
                : Swift.min(frames, Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size)
            for i in 0..<count { target[i] = 0.5 * (inLeft[i] + inRight[i]) }
            if buffers[0].mData == nil {
                buffers[0].mData = UnsafeMutableRawPointer(inMono)
                buffers[0].mDataByteSize = UInt32(frames * MemoryLayout<Float>.size)
            }
            return noErr
        }
        for (index, buffer) in buffers.enumerated() {
            let source = index == 0 ? inLeft : inRight
            let bytes = UInt32(frames * MemoryLayout<Float>.size)
            if let data = buffer.mData {
                let count = Swift.min(frames, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
                data.assumingMemoryBound(to: Float.self).update(from: source, count: count)
            } else {
                buffers[index].mData = UnsafeMutableRawPointer(source)
                buffers[index].mDataByteSize = bytes
            }
        }
        return noErr
    }

    public func follow(_ transport: HostTransport) {
        clock?.update(transport)
    }

    /// The song's key, for a unit that sings in it; any other unit never hears of it.
    public func follow(key: SongKey) {
        keyFollower?.follow(key: key)
    }

    /// The key for the next `process` call, for a unit that hears one; any other unit never hears
    /// of it. A bypassed effect is not rendered, so it keeps the pointers until the engine hands
    /// nil after the chain's run, and never reads them.
    public func hear(keyLeft: UnsafePointer<Float>?, keyRight: UnsafePointer<Float>?) {
        keyListener?.hear(keyLeft: keyLeft, keyRight: keyRight)
    }

    /// The owner's level; nil for a bypassed effect, which the engine skips, so its level would
    /// stand still.
    public var modulationLevel: Double? {
        isBypassed ? nil : levelReader?.modulationLevel
    }

    public func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {
        scheduleParameter?(AUEventSampleTimeImmediate + AUEventSampleTime(Swift.max(0, offset)),
                           AUAudioFrameCount(Swift.max(0, ramp)), address, value)
    }

    /// Replaces `frames` of the bus with the effect's output. A unit that fails a block, or hands
    /// back fewer samples than it (`mDataByteSize` of memory of its own), leaves the bus as it was
    /// and counts the block; a sample that is not finite becomes silence.
    ///
    /// A refused block of a LATENT unit therefore plays dry and `latencyFrames` early against the
    /// compensated paths (render audit 2026-11-25, finding 8): two jumps, into and out of it. Kept
    /// on purpose: silence would lose the track live when a unit keeps refusing, and a delayed dry
    /// history costs a ring per latent insert for a fault that clicks anyway. Exports fail on any
    /// refused block (`renderFailures`), so no file carries the jump.
    public func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        guard !isBypassed, frames > 0, frames <= maximumFrames else { return }
        inLeft = left
        inRight = right
        defer { inLeft = nil; inRight = nil }
        let bytes = UInt32(frames * MemoryLayout<Float>.size)
        // As many buffers as the unit's output bus has channels; the list was made for two.
        list.count = outputChannels
        list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: UnsafeMutableRawPointer(outLeft))
        if outputChannels > 1 {
            list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: UnsafeMutableRawPointer(outRight))
        }
        var flags = AudioUnitRenderActionFlags()
        var stamp = AudioTimeStamp()
        stamp.mSampleTime = sampleTime
        stamp.mFlags = .sampleTimeValid
        let status = renderBlock(&flags, &stamp, AUAudioFrameCount(frames), 0, list.unsafeMutablePointer, pullInput)
        sampleTime += Double(frames)
        // A unit may point the buffers at memory of its own and says how much it holds; fewer
        // samples than the block is a refused block, never a read past that memory.
        guard status == noErr, Self.holdsTheBlock(list, bytes: bytes) else {
            failures.add(1, ordering: .relaxed)
            return
        }
        guard let l = list[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let r = list.count > 1 ? (list[1].mData?.assumingMemoryBound(to: Float.self) ?? l) : l
        for i in 0..<frames {
            let a = l[i], b = r[i]
            left[i] = a.isFinite ? a : 0
            right[i] = b.isFinite ? b : 0
        }
    }

    /// Render thread: whether each of the first two output buffers that has memory holds `bytes`.
    /// One without memory is never read here: the first plays on both sides, or, without any,
    /// nothing plays, as before. Shared with `HostedUnit`; comparisons only.
    static func holdsTheBlock(_ list: UnsafeMutableAudioBufferListPointer, bytes: UInt32) -> Bool {
        for index in 0..<Swift.min(list.count, 2) where list[index].mData != nil {
            if list[index].mDataByteSize < bytes { return false }
        }
        return true
    }
}
