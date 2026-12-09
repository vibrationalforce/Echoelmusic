import Foundation

/// Experimental fractional-delay reference, single owner. Allocates once at init;
/// process has constant work, no locks, no framework calls or array COW.
/// Linear interpolation is deliberately a baseline, not a production Doppler resampler.
/// Create/destroy outside the callback; only that owner may setTarget/process/reset.
public final class AcousticTravelDelay {
    public let sampleRate: Double
    public let maximumSeconds: Double
    public let maximumSlew: Double
    private let ring: UnsafeMutablePointer<Float>
    private let capacity: Int
    private var write = 0
    public private(set) var delaySamples: Double
    private var target: Double

    public init?(sampleRate: Double, maximumSeconds: Double = 2, initialSeconds: Double = 0,
                 maximumSlew: Double = 0.15) {
        guard sampleRate.isFinite, (8_000...192_000).contains(sampleRate),
              maximumSeconds.isFinite, (0.001...2).contains(maximumSeconds),
              initialSeconds.isFinite, (0...maximumSeconds).contains(initialSeconds),
              maximumSlew.isFinite, (0.001...0.25).contains(maximumSlew) else { return nil }
        self.sampleRate = sampleRate
        self.maximumSeconds = maximumSeconds
        self.maximumSlew = maximumSlew
        capacity = Int(ceil(maximumSeconds * sampleRate)) + 2
        ring = .allocate(capacity: capacity)
        ring.initialize(repeating: 0, count: capacity)
        delaySamples = initialSeconds * sampleRate
        target = delaySamples
    }
    deinit { ring.deinitialize(count: capacity); ring.deallocate() }
    @discardableResult public func setTarget(seconds: Double) -> Bool {
        guard seconds.isFinite, (0...maximumSeconds).contains(seconds) else { return false }
        target = seconds * sampleRate
        return true
    }
    /// Call outside a render callback. Discards history and starts at the target.
    public func reset() {
        ring.update(repeating: 0, count: capacity)
        write = 0
        delaySamples = target
    }
    @inline(__always) public func process(_ input: Float) -> Float {
        delaySamples += min(max(target - delaySamples, -maximumSlew), maximumSlew)
        ring[write] = input.isFinite ? input : 0
        let integral = Int(delaySamples)
        let fraction = delaySamples - Double(integral)
        var a = write - integral
        if a < 0 { a += capacity }
        let b = a == 0 ? capacity - 1 : a - 1
        let result = Float(Double(ring[a]) * (1 - fraction) + Double(ring[b]) * fraction)
        write += 1
        if write == capacity { write = 0 }
        return result
    }
}
