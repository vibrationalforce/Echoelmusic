import EchoelCore

/// The share of a mono signal's power in each output channel. Use the mixer's own
/// track gains at unity with the master centered. No song or audio session is needed.
public struct TrackPanPreview: Sendable {
    public let leftPower: Double
    public let rightPower: Double

    public init(pan: Double) {
        let (left, right) = EngineSnapshot.gains(track: MixerStrip(pan: pan), master: MixerStrip())
        leftPower = Double(left * left)
        rightPower = Double(right * right)
    }
}
