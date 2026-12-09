/// Normalized corner controls in reading order. Positive Y moves toward the top.
public enum EffectPad {
    public static func weights(x: Double, y: Double) -> [Double] {
        let u = x.isFinite ? min(1, max(0, x)) : 0.5
        let v = y.isFinite ? min(1, max(0, y)) : 0.5
        return [(1 - u) * v, u * v, (1 - u) * (1 - v), u * (1 - v)]
    }
}
