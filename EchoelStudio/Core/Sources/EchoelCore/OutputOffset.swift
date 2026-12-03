import Foundation

/// How much later a pair of headphones plays than the device says (the founder's answer for week
/// 50: a calibration per pair of headphones — tapping along once to the speaker and once to the
/// headphones, the difference being the offset). Bluetooth headphones often report less output latency than they
/// have, so a take played to them lands late by the part the device did not report.
///
/// The musician taps along with a click, once on the device's own speaker and once on the
/// headphones. Each tap is passed as the playhead's position in beats at the touch — already
/// corrected by the latency the device reports — so a tap exactly on a click it heard on time
/// lands on a whole beat. Where the taps land after the beat is the lag; the speaker's lag is the
/// musician's own habit (most tap a little early), and the headphones' lag minus it is the part
/// the device did not report. A value type with the rules only: no clock, no audio, no storage.
public enum OutputOffset {
    /// Taps a lag needs before it counts.
    public static let minimumTaps = 8
    /// How early a tap may come before the click it belongs to, in seconds. Any later tap belongs
    /// to the click before it. The taps are already corrected by the reported latency, so only the
    /// unreported part plus the musician's habit has to fit into one beat minus this: a click
    /// between 60 and 100 BPM leaves room for an unreported half second and more.
    public static let anticipation = 0.15
    /// The offsets kept, in seconds. Below zero: headphones that report more latency than they
    /// have. Above: what Bluetooth and AirPlay leave unreported.
    public static let range: ClosedRange<Double> = -0.25...2

    /// The widest spread (interquartile range, in seconds) of steady taps; wider is a guess. Tapping
    /// scatters more the longer the beat, so the limit grows with it: 40 ms, or 6 % of the beat if
    /// that is more (ANNAHME: the share is a starting value for a device to decide).
    public static func maximumSpread(secondsPerBeat: Double) -> Double {
        Swift.max(0.04, 0.06 * secondsPerBeat)
    }

    /// The median lag of the taps behind the click, in seconds, or nil when there are too few taps,
    /// the beat length is no positive number, or the taps scatter too much to say.
    /// `beatPositions` are the playhead positions in beats at each tap; `secondsPerBeat` the click's.
    public static func lag(beatPositions: [Double], secondsPerBeat: Double) -> Double? {
        guard secondsPerBeat.isFinite, secondsPerBeat > anticipation * 2 else { return nil }
        let lags = beatPositions.compactMap { position -> Double? in
            guard position.isFinite else { return nil }
            var after = (position - position.rounded(.down)) * secondsPerBeat
            if after >= secondsPerBeat - anticipation { after -= secondsPerBeat }
            return after
        }.sorted()
        guard lags.count >= minimumTaps else { return nil }
        let spread = quantile(lags, 0.75) - quantile(lags, 0.25)
        guard spread <= maximumSpread(secondsPerBeat: secondsPerBeat) else { return nil }
        return quantile(lags, 0.5)
    }

    /// The headphones' offset: their lag minus the speaker's, within `range`. A difference that is
    /// no number is zero.
    public static func offset(speakerLag: Double, headphonesLag: Double) -> Double {
        let difference = headphonesLag - speakerLag
        guard difference.isFinite else { return 0 }
        return Swift.min(Swift.max(difference, range.lowerBound), range.upperBound)
    }

    /// Linear interpolation between the closest ranks of sorted, non-empty values.
    private static func quantile(_ sorted: [Double], _ q: Double) -> Double {
        let rank = q * Double(sorted.count - 1)
        let low = Int(rank.rounded(.down))
        let high = Swift.min(low + 1, sorted.count - 1)
        return sorted[low] + (sorted[high] - sorted[low]) * (rank - Double(low))
    }
}

/// The offsets measured on this device, one per output (kept on the device, never in a song): the
/// key is the output's identity as the app names it, the value the offset in seconds.
public struct OutputOffsetBook: Codable, Equatable, Sendable {
    /// More outputs than any musician owns; a new one beyond it is not kept.
    public static let capacity = 32

    public private(set) var offsets: [String: Double] = [:]

    public init() {}

    /// The offset of an output, zero when it was never measured.
    public func offset(for output: String) -> Double { offsets[output] ?? 0 }

    /// Keeps an offset, clamped to `OutputOffset.range`. An empty key, a value that is no number,
    /// and a new output beyond `capacity` change nothing and return false.
    @discardableResult
    public mutating func set(_ offset: Double, for output: String) -> Bool {
        guard !output.isEmpty, offset.isFinite else { return false }
        guard offsets[output] != nil || offsets.count < Self.capacity else { return false }
        offsets[output] = Swift.min(Swift.max(offset, OutputOffset.range.lowerBound), OutputOffset.range.upperBound)
        return true
    }

    /// Forgets an output's offset.
    public mutating func remove(_ output: String) { offsets[output] = nil }

    /// A stored book with a key or value no `set` would keep loses those entries (a file edited by
    /// hand, or from a later version with other rules) rather than failing to load: a value that
    /// is no number, and a missing `offsets`, count as nothing measured.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let stored = (try? container.decodeIfPresent([String: StoredNumber].self, forKey: .offsets)) ?? [:]
        for key in stored.keys.sorted() {
            if let value = stored[key]?.value { set(value, for: key) }
        }
    }

    /// One stored value: a number, or nothing when it is anything else.
    private struct StoredNumber: Decodable {
        let value: Double?

        init(from decoder: any Decoder) throws {
            value = try? decoder.singleValueContainer().decode(Double.self)
        }
    }
}
