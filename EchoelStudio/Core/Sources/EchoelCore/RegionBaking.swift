import Foundation

/// What a region's bake did (W3): pitch correction — toward the song's key, and notes moved by
/// hand (the pitch editor) — a granular texture, or both in that order, rendered off the render
/// thread into a new file of the song. The region
/// plays that file; this record keeps the file it was baked from and the settings, so the bake can
/// be opened again with the same values, baked anew from the original, or reverted.
///
/// Stored as the region's optional `bake` (added inside format 4, 2026-11-04). The baked file
/// starts at frame `sourceOffset` of `source` and runs frame for frame with it, at its rate, so a
/// region on the baked file at `offset` plays what the original plays at `sourceOffset + offset`
/// — a trim or a split of a baked region reverts to the same stretch of the original.
public struct RegionBaking: Codable, Equatable, Sendable {
    /// The file the bake was made from.
    public var source: MediaID
    /// The frame of `source` the baked file's first frame came from.
    public var sourceOffset: Int
    public var pitchCorrection: PitchCorrection?
    public var texture: GrainTexture?

    public init(source: MediaID, sourceOffset: Int, pitchCorrection: PitchCorrection? = nil, texture: GrainTexture? = nil) {
        self.source = source
        self.sourceOffset = sourceOffset
        self.pitchCorrection = pitchCorrection
        self.texture = texture
    }

    /// Notes pulled toward the nearest pitch of the song's key and scale, in its tone system, then
    /// the notes the pitch editor moved, each by its own cents. At strength 0 only the moves sound.
    public struct PitchCorrection: Codable, Equatable, Sendable {
        /// How much of the correction applies, 0 … 1 (shown as a percentage).
        public var strength: Double
        /// Seconds the voice takes to arrive at its note, 0 … 0.5; 0 snaps.
        public var retune: Double
        /// The pitch editor's moved notes (added inside format 5, 2026-12-04), rising and apart;
        /// nil for none. An earlier build ignores them: it plays the baked file, and a bake made
        /// again there moves no note.
        public var notes: [NoteMove]?

        public static let strengthRange: ClosedRange<Double> = 0...1
        public static let retuneRange: ClosedRange<Double> = 0...0.5

        public init(strength: Double = 1, retune: Double = 0.04, notes: [NoteMove]? = nil) {
            self.strength = strength
            self.retune = retune
            self.notes = notes
        }

        public var isValid: Bool {
            strength.isFinite && Self.strengthRange.contains(strength) && retune.isFinite && Self.retuneRange.contains(retune)
                && NoteMove.fit(notes ?? [])
        }

        /// Whether every moved note ends inside an original of `frameCount` frames; for valid
        /// notes, which rise, the last one tells.
        public func notesEnd(within frameCount: Int) -> Bool {
            guard let last = notes?.last else { return true }
            let (end, overflow) = last.start.addingReportingOverflow(last.length)
            return !overflow && end <= frameCount
        }
    }

    /// One note of the original moved in pitch, its timing kept: frames `start ..< start + length`
    /// of `source` sound `cents` higher or lower.
    public struct NoteMove: Codable, Equatable, Sendable {
        /// The note's first frame in the original file.
        public var start: Int
        /// Its frames, at least one.
        public var length: Int
        /// How far it moves, in cents, never 0.
        public var cents: Double

        /// An octave either way: the farthest the bake's pitch shifter moves a voice.
        public static let centsRange: ClosedRange<Double> = -1_200...1_200
        /// The most notes one bake moves: far more than a take holds.
        public static let maximum = 10_000

        public init(start: Int, length: Int, cents: Double) {
            self.start = start
            self.length = length
            self.cents = cents
        }

        public var isValid: Bool {
            start >= 0 && length > 0 && start <= Int.max - length
                && cents.isFinite && cents != 0 && Self.centsRange.contains(cents)
        }

        /// The part of this move inside a selected stretch of the original after trimming or splitting.
        public func intersection(with frames: Range<Int>) -> NoteMove? {
            guard isValid else { return nil }
            let first = Swift.max(start, frames.lowerBound), last = Swift.min(start + length, frames.upperBound)
            guard last > first else { return nil }
            return NoteMove(start: first, length: last - first, cents: cents)
        }

        /// Moved notes that are each valid, rising and apart — none starts before the one before
        /// it ends — and no more than `maximum`; an empty list is none.
        public static func fit(_ notes: [NoteMove]) -> Bool {
            guard notes.count <= maximum else { return false }
            var end = 0
            for note in notes {
                guard note.isValid, note.start >= end else { return false }
                end = note.start + note.length
            }
            return true
        }

        /// The pitch editor's list as a bake's notes for an original of `frameCount` frames: the
        /// notes that move (not 0 cents, a number), their cents held to `centsRange`, in order of
        /// their start, each shortened to begin where the one before it ends and to end inside the
        /// original, a note left with no frame dropped, at most `maximum`. Nil when no note moves.
        /// What it returns passes `fit` and ends within `frameCount`.
        public static func fitted(_ list: [NoteMove], within frameCount: Int) -> [NoteMove]? {
            var notes: [NoteMove] = []
            var end = 0
            for note in list.sorted(by: { $0.start < $1.start }) where note.cents.isFinite && note.cents != 0 {
                guard notes.count < maximum else { break }
                let first = Swift.max(note.start, end)
                let (stop, overflow) = note.start.addingReportingOverflow(Swift.max(note.length, 0))
                let last = Swift.min(overflow ? frameCount : stop, frameCount)
                guard last > first else { continue }
                let cents = Swift.min(Swift.max(note.cents, centsRange.lowerBound), centsRange.upperBound)
                notes.append(NoteMove(start: first, length: last - first, cents: cents))
                end = last
            }
            return notes.isEmpty ? nil : notes
        }
    }

    /// A cloud of short grains read around the moment they play.
    public struct GrainTexture: Codable, Equatable, Sendable {
        /// Grain length in seconds, 0.01 … 0.5.
        public var size: Double
        /// 0 … 1: from half a grain at once to three and a half.
        public var density: Double
        /// How far around its moment a grain may read, in seconds, 0 … 0.5.
        public var scatter: Double
        /// Transposition in semitones, −24 … 24.
        public var pitch: Double
        /// The grains' random sequence, 0 … 4294967295: the same seed gives the same texture.
        public var seed: Int

        public static let sizeRange: ClosedRange<Double> = 0.01...0.5
        public static let densityRange: ClosedRange<Double> = 0...1
        public static let scatterRange: ClosedRange<Double> = 0...0.5
        public static let pitchRange: ClosedRange<Double> = -24...24
        public static let seedRange: ClosedRange<Int> = 0...Int(UInt32.max)

        public init(size: Double = 0.08, density: Double = 0.5, scatter: Double = 0.05, pitch: Double = 0, seed: Int = 1) {
            self.size = size
            self.density = density
            self.scatter = scatter
            self.pitch = pitch
            self.seed = seed
        }

        public var isValid: Bool {
            func inside(_ value: Double, _ range: ClosedRange<Double>) -> Bool { value.isFinite && range.contains(value) }
            return inside(size, Self.sizeRange) && inside(density, Self.densityRange) && inside(scatter, Self.scatterRange)
                && inside(pitch, Self.pitchRange) && Self.seedRange.contains(seed)
        }
    }

    /// At least one edit, each inside its ranges, and a first frame inside a file.
    public var isValid: Bool {
        guard pitchCorrection != nil || texture != nil, sourceOffset >= 0 else { return false }
        return (pitchCorrection?.isValid ?? true) && (texture?.isValid ?? true)
    }
}

extension AudioRegion {
    /// The original this region plays, bake or not: the file and the frame of it at `offset`.
    public var original: (media: MediaID, offset: Int) {
        guard let bake else { return (media, offset) }
        return (bake.source, bake.sourceOffset + offset)
    }
}

extension Project {
    /// Whether `region`'s bake names an audio file of the song that holds the region's stretch.
    func bakeFits(_ region: AudioRegion) -> Bool {
        guard let bake = region.bake else { return true }
        guard bake.isValid, let source = mediaFile(bake.source), source.kind == .audio,
              bake.pitchCorrection?.notesEnd(within: source.frameCount) ?? true else { return false }
        let (first, overflow) = bake.sourceOffset.addingReportingOverflow(region.offset)
        return !overflow && first >= 0 && region.length <= source.frameCount - first
    }
}
