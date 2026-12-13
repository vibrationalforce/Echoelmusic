import EchoelCore
import EchoelDSP
import EchoelKernels

/// Offline only: the isolated built-in sketch, not the live project's engine, plugins or output.
/// The result uses the existing PreviewPlayer and is never part of recording or export.
public enum SketchAudition {
    public static let sampleRate: Double = 48_000
    public static let maximumSeconds = 12
    public static let maximumFrames = 576_000
    /// The most tracks an isolated sketch may hold: Genesis writes up to five parts, the Field sketch five.
    public static let maximumTracks = 8

    /// A single off-main-actor worker, shared across views. Cancellation is checked before and
    /// after the bounded synchronous render; a running render is not interrupted mid-block.
    public actor Worker {
        public func render(_ song: Project, arrangementSwingOrigin: Tick = 0) -> SampleBuffer? {
            guard !Task.isCancelled else { return nil }
            let result = SketchAudition.render(song, arrangementSwingOrigin: arrangementSwingOrigin)
            return Task.isCancelled ? nil : result
        }
    }
    public static let worker = Worker()

    public static func render(_ song: Project, arrangementSwingOrigin: Tick = 0) -> SampleBuffer? {
        guard (1...maximumTracks).contains(song.tracks.count), song.tracks.allSatisfy({
            $0.kind == .instrument && ($0.instrument.device == .synth || $0.instrument.device == .drums)
                && $0.regions.isEmpty && $0.placements.count == 1 && $0.sends.isEmpty
                && $0.placements.first?.start == 0 && $0.output == nil
        }), song.masterInserts.isEmpty, song.media.isEmpty, song.automation.isEmpty, song.modRoutes.isEmpty else { return nil }
        var effects: [TrackID: [any HostedProcessor]] = [:]
        var tail = 0.25
        for track in song.tracks where !track.inserts.isEmpty {
            guard song.tracks.count == 5, track.inserts.count == 1, track.instrument.device == .synth,
                  let insert = track.inserts.first, let delay = SketchDelay(insert: insert, sampleRate: sampleRate) else { return nil }
            effects[track.id] = [delay]
            tail = max(tail, delay.seconds + 0.25)
        }
        // Inserts only in the Field sketch's shape: two delay paths among five tracks.
        guard effects.isEmpty || effects.count == 2 else { return nil }
        let fixed = OfflineRender.fixedFrameCount(song, sampleRate: sampleRate, tailSeconds: tail,
                                                  arrangementSwingOrigin: arrangementSwingOrigin)
        guard fixed > 0 else { return nil }
        let count = Int(min(Int64(maximumFrames), fixed))
        let rendered = OfflineRender.render(song, sampleRate: sampleRate, tailSeconds: 0,
                                            ringOutSeconds: 0, effects: effects, frameCount: count,
                                            arrangementSwingOrigin: arrangementSwingOrigin)
        guard rendered.frameCount == count, rendered.right.count == count else { return nil }
        return listenable(rendered)
    }

    /// The rendered sketch as a buffer safe to play, or nil. Every sample must be finite: the
    /// render's peak skips a NaN level (`max(peak, NaN)` keeps `peak`), so a finite peak alone
    /// does not prove the buffer holds no NaN. Never normalizes a quiet result up; only
    /// attenuates peaks above 0.85 for safe isolated listening.
    static func listenable(_ rendered: OfflineRender.Result) -> SampleBuffer? {
        guard rendered.peak.isFinite, rendered.peak > 0,
              rendered.left.allSatisfy(\.isFinite), rendered.right.allSatisfy(\.isFinite) else { return nil }
        let gain: Float = rendered.peak > 0.85 ? 0.85 / rendered.peak : 1
        return SampleBuffer(left: rendered.left.map { $0 * gain }, right: rendered.right.map { $0 * gain },
                            sampleRate: rendered.sampleRate)
    }
}

/// Private static delay adapter for an isolated preview. Uses the actual standard EffectKernel
/// and decodes the very state committed to the project. No automation/sends are accepted here.
private final class SketchDelay: HostedProcessor, @unchecked Sendable {
    let sampleRate: Double
    let insert: InsertID?
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    let isBypassed = false
    let seconds: Double
    private let kernel: EffectKernel

    init?(insert: Insert, sampleRate: Double) {
        guard insert.plugin == StandardEffect.delay.component, !insert.isBypassed,
              insert.keyInput == nil, let state = insert.state else { return nil }
        let parameters = EffectKernel.parameters(for: .delay)
        let stored = StandardEffectSettings.values(in: state, for: .delay)
        guard stored.count == parameters.count else { return nil }
        let values = parameters.map { parameter in stored.first { $0.address == parameter.address }?.value ?? parameter.defaultValue }
        let byName = Dictionary(uniqueKeysWithValues: zip(parameters.map(\.identifier), values))
        guard let time = byName["time"], (0.001...2).contains(time), byName["feedback"] == 0,
              byName["mix"] == 1, byName["pingPong"] == 0 else { return nil }
        self.sampleRate = sampleRate; self.insert = insert.id; seconds = Double(time)
        kernel = EffectKernel(effect: .delay, sampleRate: sampleRate, values: values)
    }
    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}
    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        kernel.process(left: left, right: right, frames: frames)
    }
}
