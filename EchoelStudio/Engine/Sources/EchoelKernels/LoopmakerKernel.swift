import EchoelCore
import Foundation
import EchoelDSP
import Synchronization

/// Two bars of scale degrees, played by the Studio's own instrument and drum voices.
/// Only the AU parameter cells cross threads. Live MIDI and clock state belong to render.
public final class LoopmakerKernel: InstrumentKernel, @unchecked Sendable {
    public enum Control: Int, CaseIterable {
        case x, y, root, scale, keySource, trigger, tempo, pulse, concertPitch
    }

    private static func choice(_ id: String, _ name: String, _ names: [String], _ initial: Int = 0) -> InstrumentKernelParameter {
        .init(identifier: id, title: name, unit: .choice, range: 0...Double(names.count - 1),
              defaultValue: Double(initial), choices: names)
    }

    public static let parameters: [InstrumentKernelParameter] = [
        .init(identifier: "loop_x", title: "World X", unit: .amount, range: 0...1, defaultValue: 0),
        .init(identifier: "loop_y", title: "World Y", unit: .amount, range: 0...1, defaultValue: 0),
        choice("loop_root", "Key", MusicalContext.rootNames, 2),
        choice("loop_scale", "Scale", ["Minor", "Major", "Dorian", "Lydian"]),
        choice("loop_key_source", "Key source", ["Set here", "Host MIDI"], 1),
        choice("loop_trigger", "Play", ["My MIDI phrase", "Host transport loop", "Held-note pattern"]),
        .init(identifier: "loop_tempo", title: "Fallback tempo", unit: .bpm, range: 20...300, defaultValue: 100),
        choice("loop_pulse", "Pulse input", ["Off", "MIDI CC 74"]),
        .init(identifier: "loop_tuning", title: "Concert pitch", unit: .hertz,
              range: MusicalContext.concertPitchRange, defaultValue: 440)
    ]

    private final class Cell: Sendable {
        let bits: Atomic<UInt32>
        init(_ value: Float) { bits = Atomic(value.bitPattern) }
    }
    private let cells: [Cell]
    public let sampleRate: Double
    private let capacity: Int
    private let synth: SynthKernel
    private let drums: DrumKernel
    private let kitL: UnsafeMutablePointer<Float>
    private let kitR: UnsafeMutablePointer<Float>
    private let held = UnsafeMutablePointer<UInt16>.allocate(capacity: 128)
    private let mapped = UnsafeMutablePointer<Int16>.allocate(capacity: 16 * 128)
    private let soundingCount = UnsafeMutablePointer<Int>.allocate(capacity: 128)
    private var playMode = 0
    private var heldCount = 0
    private var rootFromMIDI: Int?
    private var majorFromMIDI: Bool?
    private let scales = [Scale.minor, .major, .dorian, .lydian].map { $0.intervals.sorted() }
    private var hostTempo: Double?
    private var hostMoving = false
    private var nextBeat = 0.0
    private var previousStep = -1
    private var sounding = SIMD4<Int16>(repeating: -1)
    private var running = false
    private var pulseValue: Float = 0
    private var pulsePhase = 0.0
    private var freshFrames = 0
    private var colour: Float = 0
    private var smoothL: Float = 0
    private var smoothR: Float = 0
    private let glide: Float
    private var tuning = 440.0
    private let neutralCutoff: Float
    private let brightCutoff: Float

    public init(sampleRate: Double, maximumFrames: Int) {
        let rate = sampleRate.isFinite && (8_000...768_000).contains(sampleRate) ? sampleRate : 48_000
        self.sampleRate = rate
        capacity = max(1, maximumFrames)
        cells = Self.parameters.map { Cell(Float($0.defaultValue)) }
        synth = SynthKernel(sampleRate: rate, maximumFrames: capacity)
        drums = DrumKernel(sampleRate: rate, maximumFrames: capacity)
        kitL = .allocate(capacity: capacity)
        kitR = .allocate(capacity: capacity)
        held.initialize(repeating: 0, count: 128)
        mapped.initialize(repeating: -1, count: 16 * 128)
        soundingCount.initialize(repeating: 0, count: 128)
        glide = Float(1 - exp(-1 / (0.025 * rate)))
        neutralCutoff = Float(1 - exp(-2 * Double.pi * 1400 / rate))
        brightCutoff = Float(1 - exp(-2 * Double.pi * 6800 / rate))
    }

    deinit { held.deallocate(); mapped.deallocate(); soundingCount.deallocate(); kitL.deallocate(); kitR.deallocate() }

    public func setParameter(_ address: Int, _ value: Float) {
        guard cells.indices.contains(address), value.isFinite else { return }
        let row = Self.parameters[address]
        let clamped = min(Float(row.range.upperBound), max(Float(row.range.lowerBound), value))
        cells[address].bits.store((row.choices.isEmpty ? clamped : clamped.rounded()).bitPattern, ordering: .relaxed)
    }

    public func parameter(_ address: Int) -> Float {
        guard cells.indices.contains(address) else { return 0 }
        return Float(bitPattern: cells[address].bits.load(ordering: .relaxed))
    }
    private func read(_ control: Control) -> Float { parameter(control.rawValue) }

    /// The host calls once before the block's timestamped MIDI events. In note-trigger mode
    /// the first held note sets the start; the tempo may still follow the host.
    public func follow(tempo: Double?, beat: Double?, moving: Bool) {
        hostTempo = tempo.flatMap { $0.isFinite && (1...999).contains($0) ? $0 : nil }
        hostMoving = moving
        updateMode()
        if moving, playMode == 1, let beat, beat.isFinite, abs(beat) < 1e12 {
            nextBeat = beat.truncatingRemainder(dividingBy: 8)
            if nextBeat < 0 { nextBeat += 8 }
        }
    }

    private func updateMode() {
        let next = Int(read(.trigger))
        guard next != playMode else { return }
        stop()
        clearHeld()
        playMode = next
    }

    private func clearHeld() {
        held.update(repeating: 0, count: 128)
        mapped.update(repeating: -1, count: 16 * 128)
        soundingCount.update(repeating: 0, count: 128)
        heldCount = 0
        rootFromMIDI = nil
        majorFromMIDI = nil
    }

    private func playedPitch(_ pitch: Int) -> Int {
        guard read(.keySource) == 0 else { return pitch }
        let root = Int(read(.root)), scale = scales[Int(read(.scale))]
        for distance in 0...6 {
            let below = pitch - distance, above = pitch + distance
            if below >= 0, scale.contains((below - root + 12) % 12) { return below }
            if above < 128, scale.contains((above - root + 12) % 12) { return above }
        }
        return pitch
    }

    private func playNote(channel: Int, pitch: Int, velocity: UInt8) {
        let index = 128 * channel + pitch
        let previous = Int(mapped[index])
        if previous >= 0 {
            soundingCount[previous] -= 1
            if soundingCount[previous] == 0 { synth.receive(status: 0x80, UInt8(previous), 0) }
            mapped[index] = -1
        }
        if velocity > 0 {
            let key = playedPitch(pitch)
            if soundingCount[key] == 0 { synth.receive(status: 0x90, UInt8(key), velocity) }
            soundingCount[key] += 1
            mapped[index] = Int16(key)
        }
    }

    public func receive(status: UInt8, _ data1: UInt8, _ data2: UInt8) {
        updateMode()
        let command = status & 0xF0
        guard data1 < 128, data2 < 128 else { return }
        if command == 0xB0 {
            if data1 == 74, read(.pulse) == 1 {
                pulseValue = Float(data2) / 127
                freshFrames = Int(sampleRate * 4)
            } else if data1 == 120 || data1 == 123 {
                clearHeld()
                stop()
            } else if playMode == 0, data1 != 74 {
                synth.receive(status: status, data1, data2)
            }
            return
        }
        if playMode == 0, command == 0xE0 || command == 0xD0 || command == 0xA0 {
            synth.receive(status: status, data1, data2)
            return
        }
        guard command == 0x90 || command == 0x80 else { return }
        if playMode == 0 {
            applyTuning()
            playNote(channel: Int(status & 15), pitch: Int(data1), velocity: command == 0x90 ? data2 : 0)
            return
        }
        let pitch = Int(data1), mask = UInt16(1) << (status & 15)
        if command == 0x90 && data2 > 0 {
            if held[pitch] & mask == 0 { heldCount += 1 }
            held[pitch] |= mask
        } else {
            if held[pitch] & mask != 0 { heldCount -= 1 }
            held[pitch] &= ~mask
        }
        // Hold the most recent key across silence for transport-driven playback.
        guard command == 0x90 && data2 > 0 else { return }
        var lowest = 128
        var classes = 0
        for note in 0..<128 where held[note] != 0 {
            lowest = min(note, lowest)
            classes |= 1 << (note % 12)
        }
        rootFromMIDI = lowest % 12
        majorFromMIDI = nil
        for root in 0..<12 {
            let fifth = (1 << root) | (1 << ((root + 7) % 12))
            for third in 3...4 where classes == fifth | (1 << ((root + third) % 12)) {
                rootFromMIDI = root
                majorFromMIDI = third == 4
                return
            }
        }
    }

    private func stop() {
        synth.reset()
        drums.reset()
        previousStep = -1
        sounding = SIMD4(repeating: -1)
        pulsePhase = 0
        running = false
        nextBeat = 0
        freshFrames = 0
        colour = 0
        smoothL = 0
        smoothR = 0
    }

    // Corner order: Self-observation, Meditation, Broken Beat, House. Interpolate the
    // four arrangements on the same grid so moving the pad never restarts the phrase.
    private func trigger(step: Int, x: Float, y: Float, root: Int, scale: Int) {
        let i = step % 16
        let observation = (1-x)*(1-y), meditation = x*(1-y), broken = (1-x)*y, house = x*y
        func strength(_ a: UInt16, _ b: UInt16, _ c: UInt16, _ d: UInt16) -> Float {
            let bit = UInt16(1) << i
            return (a & bit == 0 ? 0 : observation) + (b & bit == 0 ? 0 : meditation)
                + (c & bit == 0 ? 0 : broken) + (d & bit == 0 ? 0 : house)
        }
        let accent = strength(0x0001, 0x0001, 0x4925, 0x4445)
        if accent > 0.04 {
            for lane in 0..<4 where sounding[lane] >= 0 {
                synth.receive(status: 0x80, UInt8(sounding[lane]), 0)
                sounding[lane] = -1
            }
            // The quiet edge carries sustained chord tones, as in Studio's original
            // selfObservation and stillMeditation profiles. Both rhythmic worlds use shorter phrases.
            let bar = step / 16
            let quietDegree = bar * (x < 0.5 ? 3 : 1)
            let rhythmDegree = (step / 4 + bar * 2 + i % 4) % 7
            let degree = Int((Float(quietDegree) * (1-y) + Float(rhythmDegree) * y).rounded())
            for lane in 0..<4 {
                let weight = lane == 0 ? accent : accent * (1-y) * (lane == 3 ? 0.4*x : 0.64)
                guard weight > 0.04 else { continue }
                let index = degree + 2 * lane
                let pitch = UInt8(48 + root + scales[scale][index % 7] + 12 * (index / 7))
                synth.receive(status: 0x90, pitch, UInt8(20 + 66 * weight))
                sounding[lane] = Int16(pitch)
            }
        }
        let kick = strength(0, 0, 0x0441, 0x1111)
        let snare = strength(0, 0, 0x1010, 0x1010)
        let hat = strength(0, 0, 0x5254, 0x4444)
        if kick > 0.04 { drums.receive(status: 0x99, 36, UInt8(94*kick)) }
        if snare > 0.04 { drums.receive(status: 0x99, 38, UInt8(79*snare)) }
        if hat > 0.04 { drums.receive(status: 0x99, 42, UInt8(64*hat)) }
    }

    private func applyTuning() {
        let pitch = Double(read(.concertPitch))
        if pitch != tuning {
            tuning = pitch
            let cents = Float(1_200 * log2(pitch / 440))
            synth.retune(Temperament(cents: SIMD16(repeating: cents)))
        }
    }

    public func render(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, gain: Float) {
        guard frames > 0 else { return }
        updateMode()
        let live = playMode == 0
        let active = live ? synth.isSounding : (heldCount > 0 || (playMode == 1 && hostMoving))
        guard active else {
            if running { stop() }
            freshFrames = max(0, freshFrames - frames)
            left.update(repeating: 0, count: frames)
            right.update(repeating: 0, count: frames)
            return
        }
        running = true
        let beatsPerFrame = (hostTempo ?? Double(read(.tempo))) / (60 * sampleRate)
        let x = read(.x), y = read(.y), follows = read(.keySource) == 1
        let root = follows ? rootFromMIDI ?? Int(read(.root)) : Int(read(.root))
        let scale: Int
        if follows, let majorFromMIDI {
            scale = majorFromMIDI ? 1 : 0
        } else {
            scale = Int(read(.scale))
        }
        applyTuning()
        if read(.pulse) == 0 { freshFrames = 0 }
        let bpmRange = PulseScale.plausibleBeats
        let cyclePerFrame = (bpmRange.lowerBound + Double(pulseValue) * (bpmRange.upperBound - bpmRange.lowerBound))
            / (60 * sampleRate)
        var offset = 0
        while offset < frames {
            let grid = nextBeat * 4
            let boundary = Int(floor(grid + 1e-8))
            let step = boundary % 32
            if !live && step != previousStep {
                trigger(step: step, x: x, y: y, root: root, scale: scale)
                previousStep = step
            }
            let toNext = max(1, Int(ceil((Double(boundary + 1) - grid) / (4 * beatsPerFrame) - 1e-7)))
            let count = min(toNext, capacity, frames - offset)
            synth.render(frames: count, left: left + offset, right: right + offset, gain: 0.55)
            if !live { drums.render(frames: count, left: kitL, right: kitR, gain: 0.42) }
            for i in 0..<count {
                var target: Float = 0
                if freshFrames > 0 {
                    let rise = Float(abs(2 * pulsePhase - 1))
                    target = (0.25 + 0.75 * pulseValue) * rise * rise
                    pulsePhase += cyclePerFrame
                    if pulsePhase >= 1 { pulsePhase -= 1 }
                    freshFrames -= 1
                }
                colour += (target - colour) * glide
                let base = live ? neutralCutoff * (0.45 + 0.9 * x) : neutralCutoff
                let cutoff = base + (brightCutoff - base) * colour
                if live {
                    let drive = 1 + 4*y
                    let a = left[offset+i], b = right[offset+i]
                    left[offset+i] = a * drive / (1 + abs(a) * (drive-1))
                    right[offset+i] = b * drive / (1 + abs(b) * (drive-1))
                }
                smoothL += cutoff * (left[offset+i] + (live ? 0 : kitL[i]) - smoothL)
                smoothR += cutoff * (right[offset+i] + (live ? 0 : kitR[i]) - smoothR)
                left[offset+i] = smoothL * gain
                right[offset+i] = smoothR * gain
            }
            offset += count
            nextBeat = (nextBeat + Double(count) * beatsPerFrame).truncatingRemainder(dividingBy: 8)
        }
    }
}
