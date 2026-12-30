import EchoelCore

/// Captured after the output graph stops. Reusing the same core preserves its voices and cursor.
/// A replacement core at a new rate receives the same point in song time before its first render.
public struct InputGraphPosition: Sendable {
    private var sample: Int64
    private var rate: Double
    public private(set) var playing: Bool
    public let document: Int

    public init(core: EngineCore, playing: Bool, document: Int = 0) {
        self.document = document
        sample = core.positionForGraphRestore
        rate = core.sampleRate
        // A count-in belongs to the old recording. A replacement core must stay at the cue
        // if the take ended before its downbeat.
        self.playing = playing && !core.countsIn
    }

    /// The same point in song time at `newRate`, rounded down as `TimeConversion.sample(at:)` rounds:
    /// a playhead one sample past the line it stood on would skip every note that starts there.
    public func frame(at newRate: Double) -> Int64 {
        newRate == rate ? sample : MusicalTime.integer((Double(sample) * newRate / rate).rounded(.down))
    }

    public mutating func seek(to frame: Int64, rate: Double) {
        sample = max(0, frame)
        self.rate = rate
    }

    public mutating func pause() { playing = false }

    public func restore(on core: EngineCore) {
        core.seek(toSample: frame(at: core.sampleRate))
        if playing { core.play() } else { core.pause() }
    }
}
