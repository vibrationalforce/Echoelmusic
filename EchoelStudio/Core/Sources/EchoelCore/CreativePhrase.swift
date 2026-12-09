/// Original, deterministic rhythm and melody for a chord sketch. No model, device, file,
/// project mutation or render-thread work. Timing is in the song's integer ticks.
public enum CreativePhrase {
    public enum Feel: String, CaseIterable, Sendable {
        case sparse = "Sparse", balanced = "Balanced", driving = "Driving"
    }

    public struct Event: Equatable, Sendable {
        public let pitch: Int
        public let velocity: Int
        public let start: Tick
        public let length: Tick
    }

    public struct Parts: Equatable, Sendable {
        public let bass: [Event]
        public let melody: [Event]
        public let drums: [Event]
        public let length: Tick
    }

    /// Each chord lists its root first, then its pitch classes. The scale may contain any
    /// number of pitch classes; tuning and swing are left to normal playback. 16 bars at most.
    public static func make(chords: [[Int]], scale: [Int], meter: TimeSignature,
                            seed: UInt64, feel: Feel) -> Parts? {
        let allowed = Set(scale)
        guard meter.isValid, (1...16).contains(chords.count), !allowed.isEmpty,
              allowed.allSatisfy({ (0...11).contains($0) }),
              chords.allSatisfy({ !$0.isEmpty && $0.count <= 12 && $0.allSatisfy(allowed.contains) }) else { return nil }
        let beatTicks = MusicalTime.ticksPerBeat(meter)
        let barTicks = MusicalTime.ticksPerBar(meter)
        let beats = meter.numerator
        var bass: [Event] = [], melody: [Event] = [], drums: [Event] = []
        var previousPitch = 72
        let scalePitches = (60...83).filter { allowed.contains($0 % 12) }
        for (bar, chord) in chords.enumerated() {
            let start = Tick(bar) * barTicks
            let chordSet = Set(chord)
            let chordPitches = scalePitches.filter { chordSet.contains($0 % 12) }
            guard let root = chord.first, !chordPitches.isEmpty else { return nil }
            let kickBeats = (0..<beats).filter { beat in
                switch feel {
                case .sparse: beat == 0 || (beats >= 4 && beat == beats / 2)
                case .balanced: beat % 2 == 0
                case .driving: true
                }
            }
            for (index, beat) in kickBeats.enumerated() {
                let offset = Tick(beat) * beatTicks
                let next = index + 1 < kickBeats.count ? Tick(kickBeats[index + 1]) * beatTicks : barTicks
                let accent = beat == 0 ? 108 : 96
                drums.append(Event(pitch: 36, velocity: accent, start: start + offset,
                                   length: max(1, beatTicks / 4)))
                // One editable bass note for each actual kick, with the same onset and accent.
                bass.append(Event(pitch: 36 + root, velocity: accent, start: start + offset,
                                  length: max(1, min(next - offset, beatTicks * 3 / 4))))
            }
            let subdivisions = feel == .driving ? 2 : 1
            let stepTicks = beatTicks / Tick(subdivisions)
            for beat in 0..<beats {
                let offset = Tick(beat) * beatTicks
                if beat > 0 && (feel == .sparse ? beat == beats / 2 : beat % 2 == 1) {
                    drums.append(Event(pitch: 38, velocity: 92, start: start + offset, length: max(1, beatTicks / 4)))
                }
                for subdivision in 0..<subdivisions {
                    let onset = start + offset + Tick(subdivision) * stepTicks
                    let strong = subdivision == 0
                    let hash = ArpPattern.mix(seed &+ UInt64(bar) &* 0x9E37_79B9 &+ UInt64(beat * 2 + subdivision))
                    if feel != .sparse || beat % 2 == 0 {
                        drums.append(Event(pitch: 42, velocity: strong ? 69 : 54 + Int(hash % 13),
                                           start: onset, length: max(1, stepTicks / 4)))
                    }
                    let melodicHit = feel == .sparse ? beat == 0 || (beats >= 4 && beat == beats / 2)
                        : (feel == .balanced ? true : strong || hash % 3 != 0)
                    guard melodicHit else { continue }
                    let pool = beat == 0 && strong ? chordPitches : scalePitches
                    // A small seed-driven contour, then the nearest playable note; tie breaks low.
                    let intervals = [-5, -3, -2, 2, 3, 5]
                    let target = min(83, max(60, previousPitch + intervals[Int(hash % UInt64(intervals.count))]))
                    let different = pool.filter { $0 != previousPitch }
                    let candidates = different.isEmpty ? pool : different
                    guard let pitch = candidates.min(by: { a, b in
                        let da = abs(a - target), db = abs(b - target)
                        return da == db ? a < b : da < db
                    }) else { return nil }
                    let duration = feel == .sparse ? min(barTicks - (onset - start), beatTicks * 3 / 2) : stepTicks * 3 / 4
                    melody.append(Event(pitch: pitch, velocity: strong ? 82 + Int(hash % 9) : 69 + Int(hash % 9),
                                        start: onset, length: max(1, duration)))
                    previousPitch = pitch
                }
            }
        }
        drums.sort { a, b in a.start == b.start ? a.pitch < b.pitch : a.start < b.start }
        return Parts(bass: bass, melody: melody, drums: drums, length: Tick(chords.count) * barTicks)
    }
}
