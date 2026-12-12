import EchoelCore
import EchoelDSP

extension PulseAnalyzer {
    /// The sample the camera publishes to a modulation route. Polling a stalled
    /// capture must never stamp the old estimate with a new capture time.
    public func cameraSample(at uptime: Double, epoch: UInt64, sequence: Int64) -> BodyChannel.Sample? {
        guard let captured = trustedMeasurementTime(at: uptime) else { return nil }
        return BodyChannel.Sample(source: .camera, epoch: epoch, sequence: sequence,
                                  capturedMilliseconds: Int64(captured * 1_000),
                                  value: PulseScale.normalized(beatsPerMinute: estimatedBPM),
                                  quality: PulseTrust.quality(confidence: confidence, autoStrength: autoStrength))
    }
}
