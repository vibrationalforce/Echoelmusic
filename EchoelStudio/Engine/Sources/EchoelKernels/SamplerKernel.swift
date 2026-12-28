import EchoelCore
import EchoelDSP
import Foundation
import Synchronization

/// An instrument kernel that plays a sample the user chooses.
public protocol SampleLoadingKernel: InstrumentKernel {
    /// Hands `buffer` (or no sample) to the render thread. Call from one thread at a time,
    /// never the render thread. False when the render thread has fallen 63 loads behind — it
    /// is not running; the caller keeps the sample and offers it again.
    @discardableResult func load(_ buffer: SampleBuffer?) -> Bool

    /// A host selection supersedes pending selections, including while the host is stopped.
    /// Use the same single loading thread as load(_:). Nil explicitly clears the instrument.
    func loadLatest(_ buffer: SampleBuffer?)
}

/// The built-in sampler as a plugin plays it: notes transpose the sample from its root key,
/// with attack, release, level and gate/one-shot. Shared by the Echoel Sampler Audio Unit and
/// its tests. Nothing allocates on the render thread.
///
/// The loading thread and render thread exchange ownership of preallocated sample slots.
/// Only the loading thread owns the strong references that keep the DSP's sample alive.
public final class SamplerKernel: SampleLoadingKernel, @unchecked Sendable {
    /// The sampler's Core table (`InstrumentDevice.sampler`); the address of a row is its index.
    public static let parameters = InstrumentDevice.sampler.parameters.map(InstrumentKernelParameter.init)
    /// The envelope shapes a host's preset menu lists (`InstrumentPreset.samplerShapes`), by
    /// address; each leaves the root key.
    public static var factoryPresets: [InstrumentKernelPreset] { InstrumentKernelPreset.factory(for: .sampler) }
    /// Computed, not stored: the render thread reads it, and a stored static is a lazy global.
    private static var slotCount: Int { 4 }

    /// Where each row sits, looked up by its Core key once, in `init`.
    private let rootAddress: Int, fineAddress: Int, attackAddress: Int, releaseAddress: Int, levelAddress: Int, modeAddress: Int
    /// What the table does not set (decay and sustain), copied once from `SamplerPatch()` — the
    /// counterpart of `SynthPatch.parameterBase`. At the table's defaults the kernel plays exactly
    /// `SamplerPatch()`.
    private let base = SamplerPatch()

    public let sampleRate: Double
    public let maximumFrames: Int

    private let values: UnsafeMutablePointer<Float>
    private let ranges: [ClosedRange<Float>]
    private let version = Atomic<UInt64>(0)
    private var appliedVersion: UInt64 = .max
    private var sampler: Sampler
    private let pads = VideoPadVoices()
    private var assignedBuffer: ObjectIdentifier?
    private let mono: UnsafeMutablePointer<Float>
    /// Notes are shifted so the sample's root key plays it at its own speed.
    private var transpose = 0
    /// The voice each held key started, per MIDI channel and key (16 × 128), so its note-off ends
    /// that voice after the root key moved, a repeated key first ends its own earlier voice, and
    /// two keys that land on one pitch (clamped at an edge, or the same key on two channels) end
    /// only their own (Codex handover S3). This is no MPE: the channel only tells keys apart.
    private let held: UnsafeMutablePointer<SamplerVoiceHandle?>
    private static var heldCount: Int { 16 * 128 }

    // One writer, one audio reader. Each side accesses only its own slots. An exchange
    // releases a slot and acquires the previous one in a single operation. The low two bits
    // name the slot. Bit 2 means the writer supplied a new selection, including a clear.
    private struct Slot {
        var sequence: UInt64 = 0
        var sample: UnsafeMutableRawPointer?
    }
    private let slots: UnsafeMutablePointer<Slot>
    private let exchangeSlot = Atomic<Int>(2)
    private let installed = Atomic<UInt64>(0)

    // Audio only. Retire the last sample one exchange *after* replacing it in the DSP.
    // The writer cannot release it while setSample is still dropping its reference.
    private var playing = 0
    private var retired = 1

    // Loading only. A superseded, unplayed selection is reclaimed on this side immediately.
    private var writing = 3
    private var nextSequence: UInt64 = 0
    private var kept = [SampleBuffer?](repeating: nil, count: 4)

    public init(sampleRate: Double, maximumFrames: Int = 4_096) {
        let rate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 48_000
        self.sampleRate = rate
        self.maximumFrames = Swift.max(1, maximumFrames)
        ranges = Self.parameters.map { Float($0.range.lowerBound)...Float($0.range.upperBound) }
        rootAddress = Self.address(of: .samplerRoot)
        fineAddress = Self.address(of: .samplerFine)
        attackAddress = Self.address(of: .samplerAttack)
        releaseAddress = Self.address(of: .samplerRelease)
        levelAddress = Self.address(of: .samplerLevel)
        modeAddress = Self.address(of: .samplerMode)
        values = .allocate(capacity: Self.parameters.count)
        for (i, parameter) in Self.parameters.enumerated() { values[i] = Float(parameter.defaultValue) }
        sampler = Sampler(sampleRate: Float(rate))
        mono = .allocate(capacity: self.maximumFrames)
        mono.initialize(repeating: 0, count: self.maximumFrames)
        held = .allocate(capacity: Self.heldCount)
        // No key holds a voice yet: a note-off for a key that never sounded ends nothing.
        held.initialize(repeating: nil, count: Self.heldCount)
        slots = .allocate(capacity: Self.slotCount)
        slots.initialize(repeating: Slot(), count: Self.slotCount)
    }

    deinit {
        values.deallocate()
        mono.deallocate()
        held.deinitialize(count: Self.heldCount)
        held.deallocate()
        slots.deinitialize(count: Self.slotCount)
        slots.deallocate()
    }

    /// Any thread. Clamped to the parameter's range; a value that is not finite is ignored.
    public func setParameter(_ address: Int, _ value: Float) {
        guard address >= 0, address < ranges.count, value.isFinite else { return }
        let range = ranges[address]
        values[address] = Swift.min(Swift.max(value, range.lowerBound), range.upperBound)
        version.add(1, ordering: .releasing)
    }

    public func parameter(_ address: Int) -> Float {
        address >= 0 && address < ranges.count ? values[address] : 0
    }

    /// The row's index in the table. Every sampler row is in it (`InstrumentTablesTests`), so the
    /// fallback 0 only keeps a broken table memory-safe on the render thread.
    private static func address(of row: InstrumentParameter) -> Int {
        InstrumentDevice.sampler.parameters.firstIndex { $0.key == row.key } ?? 0
    }

    @discardableResult public func load(_ buffer: SampleBuffer?) -> Bool {
        // Preserve the backpressure contract for clients which want to detect a stalled host.
        let done = installed.load(ordering: .acquiring)
        guard nextSequence &- done < 63 else { return false }
        loadLatest(buffer)
        return true
    }

    /// Call only from the same serialized writer as loadLatest, never from audio.
    /// The release-store after setSample guarantees older buffers have left the DSP.
    /// Reclaim those holds even if the kernel's slot has not yet rotated back to us.
    /// Only the writer changes slot.sequence. The reader never touches kept.
    @discardableResult public func collectRetiredSamples() -> Bool {
        let done = installed.load(ordering: .acquiring)
        for i in kept.indices where kept[i] != nil {
            let age = done &- slots[i].sequence
            if age > 0, age < (UInt64.max / 2) { kept[i] = nil }
        }
        return done == nextSequence
    }

    public func loadLatest(_ buffer: SampleBuffer?) {
        collectRetiredSamples()
        nextSequence &+= 1
        kept[writing] = buffer
        slots[writing] = Slot(sequence: nextSequence, sample: buffer.map { Unmanaged.passUnretained($0).toOpaque() })
        writing = exchangeSlot.exchange(writing | 4, ordering: .acquiringAndReleasing) & 3
        kept[writing] = nil
    }

    // MARK: - Render thread

    /// Only the engine activates expressive pad sets. AUv3 keeps its ordinary per-key path.
    public func receiveVideoPad(source: UInt8, status: UInt8, _ first: UInt8, _ second: UInt8, owner: UInt64) -> Bool {
        guard sampler.slices.expressivePads else { return false }
        if status & 0xF0 == 0x90 { commitParameters() }
        pads.receive(source: source, status: status, first & 127, second & 127, owner: owner, sampler: &sampler)
        return true
    }

    public func resetVideoPadSource(_ source: UInt8) {
        if sampler.slices.expressivePads { pads.disconnect(source, sampler: &sampler) }
    }

    public func releaseVideoPadScore() -> Bool {
        guard sampler.slices.expressivePads else { return false }
        pads.releaseScore(sampler: &sampler)
        return true
    }

    public func videoPadPosition() -> (index: Int, frame: Int)? { pads.position() }

    public func liveNoteOn(pitch: UInt8, velocity: UInt8, owner: UInt64) {
        guard sampler.slices.expressivePads else { return receive(status: 0x90, pitch, velocity) }
        commitParameters()
        pads.receive(source: nil, status: 0x90, pitch & 127, velocity & 127, owner: owner, sampler: &sampler)
    }

    public func bendLiveNote(pitch: UInt8, owner: UInt64, value: UInt32, detach: Bool) {
        applyLiveNoteExpression(detach ? .detach : .pitchBend(value), pitch: pitch, owner: owner)
    }

    public func applyLiveNoteExpression(_ expression: SynthNoteExpression, pitch: UInt8, owner: UInt64) {
        if sampler.slices.expressivePads { pads.express(expression, pitch: pitch, owner: owner, sampler: &sampler) }
    }

    public func receive(status: UInt8, _ data1: UInt8, _ data2: UInt8) {
        if sampler.slices.expressivePads {
            if status & 0xF0 == 0x90 { commitParameters() }
            pads.receive(source: nil, status: status, data1 & 127, data2 & 127, owner: 0, sampler: &sampler)
            return
        }
        let key = Int(status & 0x0F) * 128 + Int(data1 & 0x7F)
        switch status & 0xF0 {
        case 0x90 where data2 & 0x7F > 0:
            // A host sends a change and a note at the same offset before any render: the note
            // hears the root key, the patch and the sample that came with it (audit 2026-10-23).
            // Both are one atomic compare when nothing changed.
            takeNewSample()
            commitParameters()
            // The same key again ends its own earlier voice first, never another key's.
            if let earlier = held[key] { sampler.noteOff(earlier) }
            // A sliced sample is played by pads: the note names the slice, the root key moves nothing.
            let shift = sampler.slices.count > 0 ? 0 : transpose
            let pitch = UInt8(Swift.min(Swift.max(Int(data1 & 0x7F) + shift, 0), 127))
            held[key] = sampler.startNote(pitch: pitch, velocity: data2 & 0x7F, key: data1 & 0x7F,
                                          keyboardShift: shift)
        case 0x80, 0x90:
            if let voice = held[key] { sampler.noteOff(voice) }
            held[key] = nil
        case 0xB0 where data1 == 123: sampler.allNotesOff()
        case 0xB0 where data1 == 120: sampler.reset()
        default: break
        }
    }

    public func render(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, gain: Float) {
        takeNewSample()
        commitParameters()
        var done = 0
        while done < frames {
            let n = Swift.min(frames - done, maximumFrames)
            mono.update(repeating: 0, count: n)
            let first = UnsafeMutableBufferPointer(start: mono, count: n)
            let second = UnsafeMutableBufferPointer(start: right + done, count: n)
            if sampler.slices.videoPads { (right + done).update(repeating: 0, count: n) }
            if sampler.slices.videoPads && sampler.renderVideoPair(left: first, right: second) {
                for i in 0..<n {
                    left[done + i] = mono[i].isFinite ? mono[i] * gain : 0
                    second[i] = second[i].isFinite ? second[i] * gain : 0
                }
            } else {
                sampler.render(into: first)
                for i in 0..<n {
                    let sample = mono[i].isFinite ? mono[i] * gain : 0
                    left[done + i] = sample
                    right[done + i] = sample
                }
            }
            done += n
        }
        if sampler.slices.videoPads { pads.publish(sampler) }
    }

    /// Render thread. Applies values set since the last call, so the next note already hears them.
    public func commitParameters() {
        let current = version.load(ordering: .acquiring)
        guard current != appliedVersion else { return }
        appliedVersion = current
        applyPatch()
    }

    /// Render thread. Whether a voice is sounding.
    public var isSounding: Bool { sampler.activeVoiceCount > 0 }

    /// Render thread. All sound off (CC 120).
    public func reset() {
        sampler.reset()
        if sampler.slices.expressivePads { pads.clear() }
    }

    /// Render thread. The tuning the next notes start in (`EngineInstrumentKernel.retune`).
    public func retune(_ temperament: Temperament) {
        if temperament != sampler.temperament { sampler.setTemperament(temperament) }
    }

    /// Render thread, for the app's engine: plays `buffer` from now on (nil: no sample). The caller
    /// owns the buffer's lifetime and keeps it alive until it knows rendering moved on — the engine
    /// already does that for its snapshot. Never mix this with `load` on one kernel: `load` keeps
    /// its own list of buffers and would not know about this one.
    public func assign(_ buffer: SampleBuffer?) {
        let identity = buffer.map { ObjectIdentifier($0) }
        if identity != assignedBuffer, sampler.slices.expressivePads { pads.clear() }
        assignedBuffer = identity
        sampler.setSample(buffer)
    }

    /// Render thread, for the app's engine: the pads the sample is cut into (`.none`: played across
    /// the keys), from the next note on. A value of fixed size: nothing to keep alive.
    public func assign(slices: SampleSlices) {
        // An edited pad count could strand a gate whose note no longer maps to a slice.
        // Tuning and boundary changes at the same count leave ongoing strikes alone.
        let old = sampler.slices
        if old.videoPads != slices.videoPads || old.rhythmPads != slices.rhythmPads
            || (slices.expressivePads && old.count != slices.count) {
            sampler.reset()
            pads.clear()
        }
        sampler.setSlices(slices)
    }

    private func takeNewSample() {
        guard exchangeSlot.load(ordering: .acquiring) & 4 != 0 else { return }
        let newest = exchangeSlot.exchange(retired, ordering: .acquiringAndReleasing) & 3
        let slot = slots[newest]
        let buffer = slot.sample.map { Unmanaged<SampleBuffer>.fromOpaque($0).takeUnretainedValue() }
        sampler.setSample(buffer)
        retired = playing
        playing = newest
        installed.store(slot.sequence, ordering: .releasing)
    }

    private func applyPatch() {
        // The sampler plays its buffer's root (60) unshifted; the root key moves every note.
        transpose = 60 - Int(values[rootAddress].rounded())
        var patch = base
        patch.envelope.attack = values[attackAddress]
        patch.envelope.release = values[releaseAddress]
        patch.oneShot = values[modeAddress] >= 0.5
        patch.level = values[levelAddress]
        patch.fineCents = values[fineAddress]
        sampler.setPatch(patch)
    }
}
