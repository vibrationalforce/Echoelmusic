import EchoelCore
import EchoelDSP

/// Binds the offline four-pad kit to the sampler proposal and the song session that produced it.
/// Building this value decodes nothing and opens no device. It copies bounded PCM into the
/// existing PreviewPlayer buffer shape off the main/render threads. The caller must pass an
/// exact decode of the proposal's source file, including its measured rate and frame count.
///
/// This is not a playback or save command. The returned buffer is for an isolated local monitor,
/// not Studio's shared post-preview stream tap. The prepared PCM may be used for a later explicit
/// media transaction, not regenerated at commit.
public struct WaterKitAudition: Sendable {
    public enum Failure: Error, Equatable, Sendable {
        case wrongSourceShape, couldNotAllocate
    }

    private let source: BreakSlicing.Draft
    private let generation: Int
    private let originalPCM: WaterKit.Draft
    private let buffers: [WaterKit.Role: SampleBuffer]

    public init(source: BreakSlicing.Draft, documentGeneration: Int,
                left: [Float], right: [Float]? = nil, decodedSampleRate: Double) throws {
        guard decodedSampleRate == source.file.sampleRate, left.count == source.file.frameCount,
              right == nil || right?.count == left.count else { throw Failure.wrongSourceShape }
        let kit = try WaterKit.prepare(left: left, right: right, sampleRate: decodedSampleRate, starts: source.starts)
        var made: [WaterKit.Role: SampleBuffer] = [:]
        for pad in kit.pads {
            try Task.checkCancellation()
            guard let copied = SampleBuffer(left: pad.left, right: pad.right, sampleRate: kit.sampleRate,
                                            rootPitch: UInt8(pad.role.midiNote)) else { throw Failure.couldNotAllocate }
            made[pad.role] = copied
        }
        self.source = source
        generation = documentGeneration
        originalPCM = kit
        buffers = made
    }

    public func matches(_ project: Project, documentGeneration: Int) -> Bool {
        generation == documentGeneration && source.matches(project)
    }

    /// Check at the point of enqueueing playback, not before a previous await. Returns an
    /// immutable playback buffer; PreviewPlayer may collapse identical channels but preserves
    /// the waveform of both sides. This method does not choose a route or start the audio graph.
    public func buffer(for role: WaterKit.Role, in project: Project, documentGeneration: Int) -> SampleBuffer? {
        guard matches(project, documentGeneration: documentGeneration) else { return nil }
        return buffers[role]
    }

    /// Exact pre-monitor PCM for all four roles. A future explicit insert must write these arrays,
    /// not re-run analysis or save the monitor's output (which applies its own gain and fades).
    /// The caller still owns file/undo atomicity, source-byte stability and session invalidation.
    public func prepared(in project: Project, documentGeneration: Int) -> WaterKit.Draft? {
        matches(project, documentGeneration: documentGeneration) ? originalPCM : nil
    }
}
