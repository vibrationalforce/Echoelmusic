import EchoelCore
import EchoelDSP
import EchoelKernels
import Foundation

extension ResonanceSound {
    /// An isolated, cancellable worker render. Only public musical choices can enter.
    /// No song snapshot, sensor, audio input, attention selection or route to a peer.
    public static func prepare(_ pace: EchoelResonance.Pace,
                               music: EchoelResonance.Accompaniment?) -> Data? {
        guard !Task.isCancelled else { return nil }
        guard let music else { return loop(pace) }
        guard music.valid, let instrument = music.arc.settings else { return nil }
        let rate = Double(Self.rate)
        let count = Int(pace.period * rate)
        let cents = Float(1_200 * log2(Double(music.tuning) / 440))
        let tuning = Temperament(cents: SIMD16(repeating: cents))
        let start = AcousticArc.Position(instrument.value(.morphX), instrument.value(.morphY))
        var patch = SynthPatch(instrument)
        var synth = PolySynth(patch: patch, voiceCount: 3, sampleRate: Float(rate))
        synth.setTemperament(tuning)

        // Ring at the phrase's own pitches. A separate pair of body peaks stays fixed
        // under retuning. This is feed-forward colouring, not a fully coupled harp.
        let chord = [50, 57, 62, 64, 65, 69].map { Double(tuning.frequency(of: $0)) }
        guard let ringing = HarmonicResonator.prepare(frequencies: chord, sampleRate: rate,
                                                       decay: 1.65, spread: 0.76),
              let body = HarmonicResonator.prepare(frequencies: [152.2, 168.5], sampleRate: rate,
                                                   decay: 0.38, spread: 0.18) else { return nil }
        let strings = HarmonicResonator(tuning: ringing, mix: 1, drive: 3.2)
        let box = HarmonicResonator(tuning: body, mix: 1, drive: 1.3)
        let pitch: [UInt8] = [50, 57, 64, 69, 65, 62, 57]
        let velocity: [UInt8] = [76, 80, 77, 85, 72, 74, 63]
        let rise = pace == .short ? 3.0 : 4.0
        let fall = pace.period - rise
        let onset = [0.06, 0.36 * rise, 0.74 * rise, rise,
                     rise + 0.22 * fall, rise + 0.48 * fall, rise + 0.71 * fall]
        var mono = [Float](repeating: 0, count: count)
        var left = mono, right = mono
        var cursor = 0
        for i in pitch.indices {
            if i > 0 { synth.noteOff(pitch: pitch[i - 1]) }
            cursor = Int((onset[i] * rate).rounded())
            synth.noteOn(pitch: pitch[i], velocity: velocity[i])
            let limit = i == pitch.count - 1 ? count : Int((onset[i + 1] * rate).rounded())
            while cursor < limit {
                guard !Task.isCancelled else { return nil }
                let end = min(limit, cursor + 64)
                let position = music.arc.position(from: start, wave: pace.amplitude(at: Double(cursor) / rate),
                                                  depth: music.depth)
                patch.morphX = Float(position.x)
                patch.morphY = Float(position.y)
                synth.setPatch(patch)
                mono[cursor..<end].withUnsafeMutableBufferPointer { synth.render(into: $0) }
                cursor = end
            }
        }
        var peak: Float = 0
        for i in 0..<count {
            if i.isMultiple(of: 512), Task.isCancelled { return nil }
            let t = Double(i) / rate
            let wave = Float(pace.amplitude(at: t))
            let pan = Float(0.13 * sin(2 * Double.pi * t / pace.period))
            let v = mono[i]
            let (a, b) = strings.process(v, v)
            let (l, r) = box.process(v, v)
            let end = min(1, Double(count - 1 - i) / (rate * 0.32))
            let fade = Float(0.5 - 0.5 * cos(Double.pi * end))
            let volume = (0.58 + 0.42 * wave) * fade
            left[i] = volume * (v * (1 - pan) + 0.43 * a + 0.19 * l)
            right[i] = volume * (v * (1 + pan) + 0.43 * b + 0.19 * r)
            guard left[i].isFinite, right[i].isFinite else { return nil }
            peak = max(peak, abs(left[i]), abs(right[i]))
        }
        guard peak > 0, !Task.isCancelled else { return nil }
        // One gain for both channels preserves image and dynamics. The player also starts at 0.5.
        let gain = min(2, 0.078 / peak)
        for i in 0..<count {
            left[i] *= gain
            right[i] *= gain
        }
        return WAVFile.data(left: left, right: right, sampleRate: rate, bitDepth: .sixteen)
    }
}
