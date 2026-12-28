import EchoelCore
import EchoelDSP
import Foundation

/// A proposal for a loaded, unsliced sample. Both auditions strike the same key on a separate
/// sampler, with the same envelope and song tuning. Nothing is written or played by measuring.
public struct SampleTuning: Sendable {
    public let reading: SamplePitch.Reading
    public let before: SampleBuffer
    public let after: SampleBuffer
    public let correction: Double
    private let target: MediaBrowser.SampleTarget
    private let original: InstrumentSettings
    private let context: MusicalContext
    private let source: SampleBuffer

    /// A written lane could override the values just accepted. Leave that choice to the musician.
    public static func hasTuningLane(_ track: TrackID, in project: Project) -> Bool {
        [SynthParameter.samplerRoot, .samplerFine].contains { row in
            project.automation(for: ParameterAddress(.track(track), row.key))?.points.isEmpty == false
        }
    }

    /// Off the main and render threads. Calibration always removes the source's deviation from
    /// twelve equal steps at A = 440. The sampler then applies the project's temperament just once.
    public static func measure(_ buffer: SampleBuffer, track: Track, context: MusicalContext,
                               generation: Int) -> SampleTuning? {
        guard let target = MediaBrowser.SampleTarget(track: track, generation: generation),
              track.instrument.sample != nil, track.instrument.slices == nil, buffer.rootPitch == 60,
              (8_000...384_000).contains(buffer.sampleRate), !Task.isCancelled,
              let reading = SamplePitch.reading(of: buffer), !Task.isCancelled else { return nil }
        let correction = Swift.max(-50, Swift.min(50, -reading.cents))
        let temperament = Temperament(context)
        let note = UInt8(reading.note)
        let original = track.instrument
        var tuned = original
        tuned.values[SynthParameter.samplerRoot.key.rawValue] = Double(note)
        tuned.values[SynthParameter.samplerFine.key.rawValue] = correction
        // A single scratch block for both auditions, prepared before starting either voice.
        var right = [Float](repeating: 0, count: 4_096)
        guard let before = render(buffer, settings: original, temperament: temperament, note: note, right: &right),
              let after = render(buffer, settings: tuned, temperament: temperament, note: note, right: &right) else { return nil }
        return SampleTuning(reading: reading, before: before, after: after, correction: correction,
                            target: target, original: original, context: context, source: buffer)
    }

    /// Refuse a stale preview even after opening another copy of a document, changing the tuning,
    /// replacing the decoded file, a manual adjustment or setting up automation.
    public func matches(_ project: Project, generation: Int, buffer: SampleBuffer?) -> Bool {
        source === buffer && target.matches(project, generation: generation) && context == project.context
            && project.track(target.track)?.instrument == original && !Self.hasTuningLane(target.track, in: project)
    }

    /// Submit these together with ProjectStore.perform so Undo restores both previous values.
    public func commands(in project: Project, generation: Int, buffer: SampleBuffer?) -> [Command] {
        guard matches(project, generation: generation, buffer: buffer) else { return [] }
        var changes = [Command]()
        if original.value(.samplerRoot) != Double(reading.note) {
            changes += MediaBrowser.rootCommands(reading.note, on: target.track)
        }
        if abs(original.value(.samplerFine) - correction) > 0.0001 {
            changes.append(.setInstrumentParameter(target.track, key: SynthParameter.samplerFine.key.rawValue,
                                                   value: correction))
        }
        return changes
    }

    private static func render(_ input: SampleBuffer, settings: InstrumentSettings,
                               temperament: Temperament, note: UInt8, right: inout [Float]) -> SampleBuffer? {
        let rate = 48_000.0
        let kernel = SamplerKernel(sampleRate: rate, maximumFrames: right.count)
        kernel.assign(input)
        kernel.retune(temperament)
        for (index, row) in InstrumentDevice.sampler.parameters.enumerated() {
            kernel.setParameter(index, Float(settings.value(row)))
        }
        kernel.receive(status: 0x90, note, 127)
        let count = Int(rate * SamplePitch.analysedSeconds)
        let block = kernel.maximumFrames
        return try? SampleBuffer(capacity: count, sampleRate: rate) { output in
            right.withUnsafeMutableBufferPointer { scratch in
                guard let left = output.baseAddress, let other = scratch.baseAddress else { return 0 }
                var offset = 0
                while offset < count, kernel.isSounding {
                    guard !Task.isCancelled else { return 0 }
                    let n = Swift.min(count - offset, block)
                    kernel.render(frames: n, left: left + offset, right: other, gain: 1)
                    offset += n
                }
                return offset
            }
        }
    }
}
