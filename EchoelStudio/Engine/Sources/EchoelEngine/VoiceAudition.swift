import EchoelCore
import EchoelDSP
import EchoelKernels

extension SketchAudition.Worker {
    /// Dry, isolated built-in parts only, serialized with all other sketch auditions.
    public func renderVoice(_ song: Project) -> SampleBuffer? {
        guard !Task.isCancelled, (1...5).contains(song.tracks.count), song.tracks.allSatisfy({
            $0.kind == .instrument && ($0.instrument.device == .synth || $0.instrument.device == .drums)
                && $0.regions.isEmpty && $0.placements.count == 1 && $0.placements.first?.start == 0
                && $0.sends.isEmpty && $0.inserts.isEmpty && $0.output == nil
        }), song.masterInserts.isEmpty, song.media.isEmpty, song.automation.isEmpty, song.modRoutes.isEmpty else { return nil }
        let rate = SketchAudition.sampleRate
        let frames = OfflineRender.fixedFrameCount(song, sampleRate: rate, tailSeconds: 0.25)
        guard frames > 0 else { return nil }
        let count = Int(min(Int64(SketchAudition.maximumFrames), frames))
        let rendered = OfflineRender.render(song, sampleRate: rate, tailSeconds: 0,
                                            ringOutSeconds: 0, effects: [:], frameCount: count)
        guard !Task.isCancelled, rendered.frameCount == count, rendered.right.count == count else { return nil }
        return SketchAudition.listenable(rendered)
    }
}
