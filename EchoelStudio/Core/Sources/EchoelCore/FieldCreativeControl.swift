import Foundation

/// Pure adapter for existing, consented normalized control readings. No sensor ownership,
/// diagnostic meaning, new clock, persistence or network. A lost source contributes zero.
public enum FieldCreativeControl {
    /// The caller sets freshness according to the actual sensor's latency; confidence is
    /// a source-quality measure, never inferred from emotion or health status.
    public static func contribution(value: Double?, confidence: Double, ageSeconds: Double,
                                    maximumAge: Double, depth: Double, bipolar: Bool,
                                    enabled: Bool) -> Double {
        guard enabled, let value, (0...1).contains(value), value.isFinite,
              confidence.isFinite, (0.65...1).contains(confidence),
              ageSeconds.isFinite, maximumAge.isFinite, maximumAge > 0,
              (0...maximumAge).contains(ageSeconds), depth.isFinite, (-1...1).contains(depth) else { return 0 }
        return (bipolar ? 2 * value - 1 : value) * confidence * depth
    }
    /// Bound a sum of contributions to a conservative user-controlled virtual Mach range.
    public static func flowMach(base: Double, contributions: [Double]) -> Double {
        let base = base.isFinite ? min(0.8, max(-0.8, base)) : 0
        let total = contributions.reduce(base) { sum, value in
            sum + (value.isFinite ? min(1, max(-1, value)) : 0)
        }
        return min(0.8, max(-0.8, total))
    }
    /// Time-based exponential smoothing in the supported virtual Mach interval.
    public static func smooth(current: Double, target: Double, dt: Double, timeConstant: Double = 0.15) -> Double {
        let c = current.isFinite ? min(0.8, max(-0.8, current)) : 0
        guard target.isFinite, dt.isFinite, dt >= 0, timeConstant.isFinite, timeConstant > 0 else { return c }
        let a = -expm1(-dt / timeConstant)
        let t = min(0.8, max(-0.8, target))
        return c + a * (t - c)
    }
}
