/// One clip's musical position, independent of the UI's refresh rate. Re-entering the
/// view, skipping display frames or seeking backwards must not restart its indicator.
public struct SessionLoopPosition: Sendable, Equatable {
    public let fraction: Double
    public let bar: Tick
    public let beat: Tick
    public let bars: Tick

    public init?(heard: Double, origin: Tick, length: Tick, meter: MeterMap) {
        guard heard.isFinite, (1...MusicalTime.maximumTick).contains(length) else { return nil }
        // Match the negative-pass floor used by both the audio and note schedulers.
        let span = Double(length)
        let remainder = (heard - Double(origin)).truncatingRemainder(dividingBy: span)
        let offset = remainder < 0 ? remainder + span : remainder
        fraction = Swift.min(offset / span, Double(1).nextDown)
        let position = TimelineGeometry.position(at: Swift.min(Tick(offset), length - 1), meter: meter)
        bar = position.bar
        beat = position.beat
        bars = meter.bar(at: length - 1) + 1
    }
}
