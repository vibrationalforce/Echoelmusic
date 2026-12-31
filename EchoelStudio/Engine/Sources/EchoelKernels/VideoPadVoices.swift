import EchoelDSP
import Synchronization

/// One lower MPE zone per live port. The sequencer has a separate bank: an overdub must
/// neither bend nor release the same pad in the arrangement. Only the render thread mutates
/// these fixed tables. The main thread sees just one atomic pair (pad, source frame).
final class VideoPadVoices {
    private struct Controls {
        var bend: Float = 0
        var pressure: Float = 0
        var slide: Float = 0
    }

    private struct Strike {
        var handle: SamplerVoiceHandle
        var member: Int
        var owner: UInt64
        var polyPressure: Float = 0
        var noteBend: Float = 0
        var brightness: Float = 0
    }

    // Mirrors LiveKeys' eight source slots. Channel 1 is the master of each port. One more
    // master holds the clip's channel-less wheel and controllers.
    private static let score = 8 * 16
    private let controls: UnsafeMutablePointer<Controls>
    private let strikes: UnsafeMutablePointer<Strike?>
    private let cursor = Atomic<UInt64>(0)

    init() {
        controls = .allocate(capacity: Self.score + 1)
        controls.initialize(repeating: Controls(), count: Self.score + 1)
        strikes = .allocate(capacity: 32)
        strikes.initialize(repeating: nil, count: 32)
    }

    deinit {
        controls.deinitialize(count: Self.score + 1)
        controls.deallocate()
        strikes.deinitialize(count: 32)
        strikes.deallocate()
    }

    func clear() {
        controls.update(repeating: Controls(), count: Self.score + 1)
        strikes.update(repeating: nil, count: 32)
        cursor.store(0, ordering: .relaxed)
    }

    /// Clip messages have no port. Only the second bank and its master belong to
    /// that stream. Live pressure, slide and pre-strike bends survive a loop or launch.
    func releaseScore(sampler: inout Sampler) {
        for key in 16..<32 {
            if let strike = strikes[key] { sampler.noteOff(strike.handle) }
            strikes[key] = nil
        }
        controls[Self.score] = Controls()
    }

    func disconnect(_ source: UInt8, sampler: inout Sampler) {
        let start = Int(source & 7) * 16
        (controls + start).update(repeating: Controls(), count: 16)
        // LiveKeys supplies final note-offs. A key on a second controller may still hold a
        // merged pitch, which must continue without the unplugged port's expression.
        for key in 0..<16 {
            guard let strike = strikes[key], strike.member / 16 == start / 16 else { continue }
            strikes[key] = Strike(handle: strike.handle, member: -1, owner: 0)
            sampler.expressVideoPad(strike.handle, semitones: 0, pressure: 0, slide: 0)
        }
    }

    func publish(_ sampler: borrowing Sampler) {
        if let position = sampler.videoPadPosition {
            let pair = UInt64(position.index + 1) << 32 | UInt64(UInt32(clamping: position.frame))
            cursor.store(pair, ordering: .relaxed)
        } else {
            cursor.store(0, ordering: .relaxed)
        }
    }

    func position() -> (index: Int, frame: Int)? {
        let pair = cursor.load(ordering: .relaxed)
        guard pair != 0 else { return nil }
        return (Int(pair >> 32) - 1, Int(pair & 0xFFFF_FFFF))
    }

    private func apply(_ key: Int, sampler: inout Sampler) {
        guard let strike = strikes[key], strike.member >= 0 else { return }
        let master = controls[strike.member & ~15]
        let note = strike.member & 15 == 0 ? Controls() : controls[strike.member]
        sampler.expressVideoPad(strike.handle, semitones: master.bend + note.bend + strike.noteBend,
                                pressure: max(strike.polyPressure, max(master.pressure, note.pressure)),
                                slide: master.slide + note.slide + strike.brightness)
    }

    /// The sender has already merged repeated live pitches before the audio FIFO. The key
    /// that finally releases a pitch can therefore be on a different channel or port.
    func receive(source: UInt8?, status: UInt8, _ a: UInt8, _ b: UInt8, owner: UInt64, sampler: inout Sampler) {
        let base = source == nil ? 16 : 0
        let member = source == nil ? Self.score : Int((source ?? 0) & 7) * 16 + Int(status & 15)
        let channel = member & 15
        switch status & 0xF0 {
        case 0x90 where b > 0:
            guard let index = sampler.slices.slice(for: a) else { return }
            let key = base + index
            if let old = strikes[key] { sampler.noteOff(old.handle) }
            strikes[key] = nil
            if let handle = sampler.startNote(pitch: a, velocity: b) {
                strikes[key] = Strike(handle: handle, member: member, owner: owner)
                apply(key, sampler: &sampler)
            }
            return
        case 0x80, 0x90:
            guard let index = sampler.slices.slice(for: a) else { return }
            let key = base + index
            if let old = strikes[key] { sampler.noteOff(old.handle) }
            strikes[key] = nil
            return
        case 0xA0:
            guard let index = sampler.slices.slice(for: a), strikes[base + index]?.member == member else { return }
            strikes[base + index]?.polyPressure = Float(b) / 127
            apply(base + index, sampler: &sampler)
            return
        case 0xD0: controls[member].pressure = Float(a) / 127
        case 0xE0:
            let delta = Int(a) + Int(b) * 128 - 8192
            controls[member].bend = Float(delta) * (channel == 0 ? 2 : 48) / 8192
        case 0xB0 where a == 74: controls[member].slide = Float(Int(b) - 64) / (b < 64 ? 64 : 63)
        case 0xB0 where a == 121: controls[member] = Controls()
        case 0xB0 where a == 120 || a == 123:
            if a == 120 { sampler.reset() } else { sampler.allNotesOff() }
            clear()
            return
        default: return
        }
        for key in base..<(base + 16) {
            guard let strike = strikes[key], strike.member >= 0,
                  (channel == 0 ? strike.member / 16 == member / 16 : strike.member == member) else { continue }
            if status & 0xF0 == 0xB0, a == 121, strike.member == member { strikes[key]?.polyPressure = 0 }
            apply(key, sampler: &sampler)
        }
    }

    /// Scheduled per-note bends and native addressed messages. The owner check prevents
    /// delayed expression from reaching a retrigger on a second port.
    func express(_ value: SynthNoteExpression, pitch: UInt8, owner: UInt64, sampler: inout Sampler) {
        guard owner != 0, let index = sampler.slices.slice(for: pitch) else { return }
        for bank in 0..<2 {
            let key = index + bank * 16
            guard strikes[key]?.owner == owner else { continue }
            switch value {
            case .pitchBend(let bend): strikes[key]?.noteBend = Float(Int64(bend) - 0x8000_0000) * (48 / 2_147_483_648)
            case .bend(let semitones): strikes[key]?.noteBend = Swift.min(Swift.max(semitones, -96), 96)
            case .pressure(let pressure): strikes[key]?.polyPressure = Float(pressure) / Float(UInt32.max)
            case .brightness(let slide): strikes[key]?.brightness = Float(Int64(slide) - 0x8000_0000) / 2_147_483_648
            case .reset:
                strikes[key]?.noteBend = 0
                strikes[key]?.polyPressure = 0
                strikes[key]?.brightness = 0
            case .detach: strikes[key]?.owner = 0
            }
            apply(key, sampler: &sampler)
        }
    }
}
