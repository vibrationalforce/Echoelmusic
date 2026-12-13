import Foundation

extension GenesisLandscape {
    /// A snapshot chosen by the musician. Audio-derived hits retain timing and dynamics.
    public struct Hit: Sendable, Equatable {
        public let frame: Int
        public let pitch: Int
        public let velocity: Int
        public init(frame: Int, pitch: Int, velocity: Int) {
            self.frame = frame
            self.pitch = pitch
            self.velocity = velocity
        }
    }

    public struct Loop: Sendable, Equatable {
        public let file: MediaFile
        public let hits: [Hit]
        public let bpm: Double?
        public let audibleInMono: Bool
        public init(file: MediaFile, hits: [Hit], bpm: Double?, audibleInMono: Bool = true) throws {
            guard file.kind == .audio, MediaFile.sampleRateRange.contains(file.sampleRate),
                  file.frameCount > 0, Double(file.frameCount) <= 30 * file.sampleRate,
                  hits.count <= 512, zip(hits, hits.dropFirst()).allSatisfy({ $0.frame < $1.frame }),
                  hits.allSatisfy({ (0..<file.frameCount).contains($0.frame)
                      && [36, 38, 42].contains($0.pitch) && (1...127).contains($0.velocity) }),
                  bpm == nil || BreakSlicing.usable(bpm) != nil else { throw Genesis.Failure.invalid }
            self.file = file
            self.hits = hits
            self.bpm = bpm
            self.audibleInMono = audibleInMono
        }
    }

    public enum Rhythm: Equatable, Sendable {
        case style(String)
        case slices(Loop)
        case drums(Loop)
    }

    public enum Flip: String, Sendable, CaseIterable {
        case original = "As played", rotate = "Rotate by a quarter", swap = "Swap halves"
    }

    public struct Effect: Equatable, Sendable {
        public let kind: StandardEffect
        public let data: Data
        public init(kind: StandardEffect, data: Data) {
            self.kind = kind
            self.data = data
        }
    }

    public struct Scene: Sendable, Equatable {
        public var part: Genesis.Part
        public var preset: String?
        public var blend: Double = 1
        public var rhythm: Rhythm?
        public var speed = Speed.straight
        public var flip = Flip.original
        public var fill = false
        public var drive = 0.5
        public var effects: [Effect] = []
        public init(part: Genesis.Part) { self.part = part }

        func validate(in project: Project, parts: [Genesis.Part], sound: GenesisSoundDNA?) throws {
            guard parts.contains(part), (0...1).contains(blend), (0...1).contains(drive),
                  effects.count <= 3, effects.allSatisfy({ [.chorus, .tape, .bitcrusher, .midSide].contains($0.kind)
                      && (1...16_384).contains($0.data.count) }) else { throw Genesis.Failure.invalid }
            if let preset {
                guard InstrumentPreset.all.contains(where: { $0.name == preset }),
                      sound?.state(for: part, layer: 0)?.locked != true else { throw Genesis.Failure.lockedSound }
            }
            if case let .slices(loop) = rhythm {
                try require(loop, in: project)
                guard loop.audibleInMono else { throw Genesis.Failure.silentSlices }
            }
            if case let .drums(loop) = rhythm { try require(loop, in: project) }
        }

        private func require(_ loop: Loop, in project: Project) throws {
            guard project.mediaFile(loop.file.id) == loop.file else { throw Genesis.Failure.changedAudio }
        }

        /// Interpolate continuous synthesis parameters. Switch discrete engine choices only
        /// at the destination, never interpolate a waveform index, a seed or a sample id.
        func layer(from original: Genesis.Layer) -> Genesis.Layer {
            guard let preset, let target = InstrumentPreset.all.first(where: { $0.name == preset }),
                  blend > 0 else { return original }
            if blend == 1 {
                return .init(preset: preset, values: target.values, level: original.level, pan: original.pan)
            }
            let a = InstrumentSettings(values: original.values), b = InstrumentSettings(values: target.values)
            var values = original.values
            for key: SynthParameter in [.attack, .decay, .release, .sustain, .resonance, .cutoff,
                                         .filterAmount, .filterDecay, .character, .level] {
                let x = a.value(key), y = b.value(key)
                let value = key.key == SynthParameter.cutoff.key
                    ? exp(log(x) * (1 - blend) + log(y) * blend) : x * (1 - blend) + y * blend
                values[key.key.rawValue] = min(key.range.upperBound, max(key.range.lowerBound, value))
            }
            return .init(preset: original.preset, values: values, level: original.level, pan: original.pan)
        }

        func rack(on id: TrackID) -> [Command] {
            effects.flatMap { effect -> [Command] in
                let insert = InsertID()
                return [.addInsert(track: id, id: insert, plugin: effect.kind.component, index: nil),
                        .setInsertState(track: id, insert, effect.data)]
            }
        }

        struct Bed {
            let name: String
            let file: MediaFile?
            let slices: [SampleSlice]
            let notes: [Note]
        }

        /// Expand a cycle into the exact insertion meter. Offsets scale, never the song clock.
        func bed(length: Tick, meter: TimeSignature) throws -> Bed? {
            guard let rhythm else { return nil }
            let quarter = MusicalTime.ticksPerQuarter
            var cycle: Tick
            var source: [Note] = []
            var slices: [SampleSlice] = []
            var sample: MediaFile?
            let name: String
            switch rhythm {
            case let .style(id):
                guard let guide = StyleLibrary.standard.guide(id), guide.meter.signature == meter,
                      let drums = guide.drums else { throw Genesis.Failure.meter }
                cycle = Tick(drums.bars) * MusicalTime.ticksPerBar(meter)
                name = guide.name
                for lane in drums.lanes {
                    guard let note = lane.note, let pitch = kitPitch(note) else { continue }
                    for (step, velocity) in try AgentTools.pattern(lane.steps).enumerated() {
                        guard let velocity else { continue }
                        source.append(Note(pitch: pitch, velocity: velocity, start: Tick(step) * drums.step.ticks,
                                           length: drums.step.ticks / 2))
                    }
                }
            case let .slices(loop), let .drums(loop):
                let file = loop.file
                let seconds = Double(file.frameCount) / file.sampleRate
                let beats = BreakSlicing.beats(forSeconds: seconds, bpm: loop.bpm)
                cycle = Tick(beats) * quarter
                if case .slices = rhythm {
                    name = "Slices"
                    sample = file
                    let starts = BreakSlicing.starts(onsets: loop.hits.map { Double($0.frame) / file.sampleRate },
                                                     frameCount: file.frameCount, sampleRate: file.sampleRate, bpm: loop.bpm)
                    slices = starts.map { SampleSlice(start: $0) }
                    source = BreakSlicing.pattern(starts: starts, frameCount: file.frameCount,
                                                  sampleRate: file.sampleRate, bpm: loop.bpm).notes
                } else {
                    name = "Drums"
                    let span = loop.bpm.map { seconds * $0 / 60 * Double(quarter) } ?? Double(cycle)
                    for hit in loop.hits {
                        let tick = Tick((Double(hit.frame) / Double(file.frameCount) * span).rounded())
                        if tick < cycle {
                            source.append(Note(pitch: hit.pitch, velocity: hit.velocity, start: tick, length: quarter / 8))
                        }
                    }
                }
            }
            cycle = Tick(Double(cycle) * speed.scale)
            guard !source.isEmpty, cycle > 0, length > 0 else { throw Genesis.Failure.noHits }
            let shift: Tick
            switch flip {
            case .original: shift = 0
            case .rotate: shift = cycle / 4
            case .swap: shift = cycle / 2
            }
            let fillLength = min(quarter, MusicalTime.ticksPerBar(meter) / 2)
            let end = fill ? length - fillLength : length
            var notes: [Note] = []
            var used: [Tick: Set<Int>] = [:]
            for hit in source {
                let offset = (Tick((Double(hit.start) * speed.scale).rounded()) + shift) % cycle
                let duration = max(1, Tick((Double(hit.length) * speed.scale).rounded()))
                let velocity = min(127, max(1, Int((Double(hit.velocity) * (0.65 + 0.7 * drive)).rounded())))
                for tick in stride(from: offset, to: end, by: Int(cycle)) {
                    guard used[tick, default: []].insert(hit.pitch).inserted else { continue }
                    notes.append(Note(pitch: hit.pitch, velocity: velocity, start: tick,
                                      length: min(duration, end - tick, cycle - offset)))
                    guard notes.count <= 4_096 else { throw Genesis.Failure.capacity }
                }
            }
            if fill {
                let steps = drive > 0.7 ? 8 : 4
                let pitches = slices.isEmpty ? [38, 50, 45, 38] : source.map(\.pitch)
                for index in 0..<steps {
                    let tick = end + Tick(index) * fillLength / Tick(steps)
                    let velocity = min(127, 48 + Int(25 * drive) + 52 * (index + 1) / steps)
                    notes.append(Note(pitch: pitches[index % pitches.count], velocity: velocity, start: tick,
                                      length: max(1, fillLength / Tick(steps))))
                }
            }
            guard !notes.isEmpty else { throw Genesis.Failure.noHits }
            notes.sort { $0.start == $1.start ? $0.pitch < $1.pitch : $0.start < $1.start }
            return Bed(name: name, file: sample, slices: slices, notes: notes)
        }
    }
}
