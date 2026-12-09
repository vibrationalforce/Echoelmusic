import EchoelCore

/// Captured after the output graph stops. Reusing the same core preserves its voices and cursor.
/// A replacement core at a new rate receives the same point in song time before its first render.
public struct InputGraphPosition: Sendable {
    private let sample: Int64
    private let rate: Double
    public let playing: Bool

    public init(core: EngineCore, playing: Bool) {
        sample = core.positionSample
        rate = core.sampleRate
        // A count-in belongs to the old recording. A replacement core must stay at the cue
        // if the take ended before its downbeat.
        self.playing = playing && !core.countsIn
    }

    public func restore(on core: EngineCore) {
        let frame = core.sampleRate == rate ? sample : MusicalTime.integer((Double(sample) * core.sampleRate / rate).rounded())
        core.seek(toSample: frame)
        if playing { core.play() } else { core.pause() }
    }
}
