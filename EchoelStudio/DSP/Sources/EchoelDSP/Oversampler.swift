import Foundation

/// One side of a sound raised to four times the sample rate and brought back down, for a curve
/// that makes overtones: what it makes between half the sample rate and twice the sample rate is
/// filtered away on the way down instead of folding back into the sound.
///
/// Two halfband stages each way, linear phase and polyphase, the multiband clipper's design
/// (`MultibandClipper.design`): stage 1 (base ↔ 2×) with 99 taps, at least 76 dB of stopband from
/// 0.55 of the sample rate and ±0.0012 dB of ripple up to 0.45 of it; stage 2 (2× ↔ 4×) with
/// 23 taps. Up and down together sit `latencySamples` behind the input at every rate.
///
/// Owned by the render thread: `up`, then the curve on the four samples, then `down`, once per
/// sample. Nothing allocates after `init`.
final class Oversampler4 {
    /// The taps of the two stages, the multiband clipper's (`firstTaps`, `secondTaps`). Computed,
    /// like everything static here: nothing the render thread reads is made on first use.
    static var firstTaps: Int { 99 }
    static var secondTaps: Int { 23 }
    private static var firstHalf: Int { (firstTaps - 3) / 4 }
    private static var secondHalf: Int { (secondTaps - 3) / 4 }
    private static var firstSides: Int { 2 * firstHalf + 2 }
    private static var secondSides: Int { 2 * secondHalf + 2 }
    /// How far `down`'s result sits behind what `up` was given, in samples at the base rate.
    static var latencySamples: Int { 2 * firstHalf + secondHalf + 1 }

    private let firstSide: UnsafeMutablePointer<Float>
    private let secondSide: UnsafeMutablePointer<Float>
    private let storage: UnsafeMutablePointer<Float>
    private let storageCount: Int
    private let firstMiddle: Int
    private let secondMiddle: Int
    /// The six histories: up stage 1, up stage 2, down stage 2 (odd, even), down stage 1 (odd, even).
    private let histories: UnsafeMutablePointer<HalfbandHistory>
    private static var historyCount: Int { 6 }
    /// The last 4× sample of the sample before, the padding that makes the latency whole.
    private var carry: Float = 0

    init() {
        let first = Self.firstSides, second = Self.secondSides
        firstSide = .allocate(capacity: first)
        secondSide = .allocate(capacity: second)
        MultibandClipper.design(firstSide, taps: Self.firstTaps, beta: 7.6)
        MultibandClipper.design(secondSide, taps: Self.secondTaps, beta: 7.4)
        firstMiddle = Self.firstHalf
        secondMiddle = Self.secondHalf
        // Each history is a ring written twice over: twice its length.
        storageCount = 2 * (3 * first + 3 * second)
        storage = .allocate(capacity: storageCount)
        storage.initialize(repeating: 0, count: storageCount)
        histories = .allocate(capacity: Self.historyCount)
        var offset = 0
        for (index, length) in [first, second, second, second, first, first].enumerated() {
            (histories + index).initialize(to: HalfbandHistory(storage: storage + offset, length: length))
            offset += 2 * length
        }
    }

    deinit {
        firstSide.deallocate()
        secondSide.deallocate()
        histories.deinitialize(count: Self.historyCount)
        histories.deallocate()
        storage.deallocate()
    }

    /// Empties the filters.
    func reset() {
        storage.update(repeating: 0, count: storageCount)
        carry = 0
    }

    /// The four samples at four times the rate that one sample at the base rate becomes.
    @inline(__always)
    func up(_ input: Float) -> (Float, Float, Float, Float) {
        let first = histories, second = histories + 1
        first.pointee.push(input)
        let even = 2 * first.pointee.dot(firstSide)
        let odd = first.pointee.at(firstMiddle)
        second.pointee.push(even)
        let a0 = 2 * second.pointee.dot(secondSide), a1 = second.pointee.at(secondMiddle)
        second.pointee.push(odd)
        let a2 = 2 * second.pointee.dot(secondSide), a3 = second.pointee.at(secondMiddle)
        return (a0, a1, a2, a3)
    }

    /// The one sample at the base rate that four samples at four times the rate become.
    @inline(__always)
    func down(_ z0: Float, _ z1: Float, _ z2: Float, _ z3: Float) -> Float {
        // One 4× sample of padding (the last one of the sample before), then pairs.
        let odd2 = histories + 2, even2 = histories + 3, odd1 = histories + 4, even1 = histories + 5
        even2.pointee.push(carry)
        carry = z3
        odd2.pointee.push(z0)
        let w0 = odd2.pointee.dot(secondSide) + 0.5 * even2.pointee.at(secondMiddle)
        even2.pointee.push(z1)
        odd2.pointee.push(z2)
        let w1 = odd2.pointee.dot(secondSide) + 0.5 * even2.pointee.at(secondMiddle)
        even1.pointee.push(w0)
        odd1.pointee.push(w1)
        return odd1.pointee.dot(firstSide) + 0.5 * even1.pointee.at(firstMiddle)
    }
}
