import Foundation

/// Groove and polymeter tools over canonical MIDI notes. All work happens before rendering:
/// the compiled playback plan, AUv3 instruments and MIDI export already consume these notes.
/// Nothing new is stored in the song file.
public extension StepEditing {
    struct Groove: Equatable, Sendable {
        public struct Hit: Equatable, Sendable {
            /// Delay inside one step, in ticks. An empty source cell has no effect on a target.
            public let delay: Tick
            public let velocity: Int
        }

        public let step: Tick
        public let cells: [Hit?]
        /// Normalize source dynamics around its own average; preserve the target's overall level.
        public let meanVelocity: Double

        public var hasTimingOrDynamics: Bool {
            cells.compactMap { $0 }.contains { $0.delay != 0 || Double($0.velocity) != meanVelocity }
        }
    }

    /// Read one pad's onset offsets and dynamics from its first cycle. One hit per grid cell is
    /// the groove source; additional ratchets in a cell are intentionally not a new groove cell.
    static func extractGroove(in clip: Clip, from pitch: Int, step: Tick,
                              cycleSteps: Int = 16) -> Groove? {
        guard clip.audio == nil, Note.pitchRange.contains(pitch), step > 0,
              (1...64).contains(cycleSteps) else { return nil }
        let (cycle, overflow) = Tick(cycleSteps).multipliedReportingOverflow(by: step)
        guard !overflow, cycle > 0, cycle <= clip.length else { return nil }

        var cells = [Groove.Hit?](repeating: nil, count: cycleSteps)
        for note in clip.notes where note.pitch == pitch && note.start >= 0 && note.start < cycle {
            let index = Int(note.start / step)
            guard cells[index] == nil else { continue }
            cells[index] = Groove.Hit(delay: note.start % step, velocity: note.velocity)
        }
        let hits = cells.compactMap { $0 }
        guard !hits.isEmpty else { return nil }
        let mean = Double(hits.reduce(0) { $0 + $1.velocity }) / Double(hits.count)
        guard mean > 0 else { return nil }
        return Groove(step: step, cells: cells, meanVelocity: mean)
    }

    /// Transfer groove to the other pads in this clip, with each original hit keeping its ID,
    /// pitch and beat. Dense cells (fills/retriggers) are not collapsed or shifted. Missing source
    /// cells do nothing. Applied with ProjectStore.perform as a single undoable note edit.
    static func applyGroove(_ groove: Groove, in clip: Clip, excluding sourcePitch: Int,
                            amount: Double = 1) -> Command? {
        guard clip.audio == nil, clip.length > 0, groove.step > 0,
              !groove.cells.isEmpty, groove.meanVelocity.isFinite, groove.meanVelocity > 0,
              amount.isFinite, amount > 0, amount <= 1 else { return nil }
        let targets = clip.notes.filter { $0.pitch != sourcePitch }
        var counts: [Int: [Tick: Int]] = [:]
        for note in targets {
            let cell = note.start / groove.step
            counts[note.pitch, default: [:]][cell, default: 0] += 1
        }

        var changes: [Note] = []
        for note in targets {
            let absoluteCell = note.start / groove.step
            guard counts[note.pitch]?[absoluteCell] == 1,
                  let hit = groove.cells[Int(absoluteCell % Tick(groove.cells.count))] else { continue }
            let originalDelay = note.start % groove.step
            let blendedDelay = (Double(originalDelay) +
                                (Double(hit.delay) - Double(originalDelay)) * amount).rounded()
            let safeDelay = min(groove.step - 1, max(Tick(0), Tick(blendedDelay)))
            let start = min(clip.length - 1, absoluteCell * groove.step + safeDelay)
            let velocityFactor = 1 + (Double(hit.velocity) / groove.meanVelocity - 1) * amount
            let value = (Double(note.velocity) * velocityFactor).rounded()
            var changed = note
            changed.start = start
            changed.velocity = min(Note.velocityRange.upperBound, max(Note.velocityRange.lowerBound, Int(value)))
            changed.length = min(note.length, clip.length - start)
            if changed != note { changes.append(changed) }
        }
        return changes.isEmpty ? nil : .updateNotes(clip.id, changes)
    }

    /// Materialize a pad's own N-step pattern through the clip, independently of other pads.
    /// Odd cycles (3, 5, 7...) make real polymeter while staying visible in the piano roll,
    /// available to MIDI export, and undoable without adding a parallel pattern engine.
    static func repeatLaneCycle(in clip: Clip, pitch: Int, cycleSteps: Int, step: Tick) -> [Command]? {
        guard clip.audio == nil, Note.pitchRange.contains(pitch), step > 0,
              (1...64).contains(cycleSteps) else { return nil }
        let (cycle, overflow) = Tick(cycleSteps).multipliedReportingOverflow(by: step)
        guard !overflow, cycle > 0, cycle < clip.length else { return nil }

        let existing = clip.notes.filter { $0.pitch == pitch }.sorted { $0.start < $1.start }
        let source = existing.filter { $0.start < cycle }
        guard !source.isEmpty else { return nil }

        var desired: [Note] = []
        var offset: Tick = 0
        while offset < clip.length {
            for original in source where original.start < clip.length - offset {
                var copy = original
                if offset > 0 { copy.id = NoteID() }
                copy.start = offset + original.start
                copy.length = min(original.length, cycle - original.start, clip.length - copy.start)
                desired.append(copy)
                // Bound an accidental 1-tick cycle, even if a future song length grows.
                guard desired.count <= 4096 else { return nil }
            }
            if clip.length - offset <= cycle { break }
            offset += cycle
        }

        // Re-applying an identical cycle must not replace note IDs just to do work.
        let same = existing.count == desired.count && zip(existing, desired).allSatisfy { old, new in
            old.pitch == new.pitch && old.start == new.start && old.length == new.length &&
                old.velocity == new.velocity && old.pitchBends == new.pitchBends
        }
        guard !same else { return nil }
        return [.removeNotes(clip.id, existing.map(\.id)), .addNotes(clip.id, desired)]
    }
}
