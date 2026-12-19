import Foundation

/// Offline integrated-loudness targets for streaming, speech, broadcast and a loud club copy.
/// A target is a request. Report the measured result when holding the true-peak ceiling
/// precludes reaching it. No export choice raises the level of the live master.
/// Peak is the default and only lowers a mix if it exceeds the ceiling.
///
/// A device setting, never stored in the song (no format field). The raw values are what the device
/// keeps between launches: keep them as they are.
public enum ExportLoudness: String, CaseIterable, Sendable {
    case off
    case minus14 = "-14"
    case minus16 = "-16"
    case minus23 = "-23"
    case peak = "peak"
    case club = "-8"

    /// What an export does on a device where no one has chosen yet.
    public static let exportDefault = ExportLoudness.peak

    /// The true peak no target lets the file pass, in dBTP.
    public static let truePeakCeiling: Double = -1
    /// How close to its target, in LU, a file counts as brought there.
    public static let tolerance: Double = 0.5

    /// The integrated loudness the file is brought to, in LUFS; nil at Off.
    public var target: Double? {
        switch self {
        case .off: nil
        case .minus14: -14
        case .minus16: -16
        case .minus23: -23
        case .peak: nil
        case .club: -8
        }
    }

    /// Whether the export changes the mix at all; at Off it is copied as it plays.
    public var changesMix: Bool { self != .off }

    /// At Peak, the gain in dB that brings a mix measured at `truePeak` dBTP under the ceiling:
    /// 0 when it is there already or silent. Nil for every other choice.
    public func peakGain(forTruePeak truePeak: Double) -> Double? {
        guard self == .peak else { return nil }
        guard truePeak.isFinite, truePeak > Self.truePeakCeiling else { return 0 }
        return Self.truePeakCeiling - truePeak
    }

    /// The one gain in dB that every stem of a set takes, whatever the choice: the loudest stem's
    /// true peak brought to the ceiling, down only, never raised, never limited. With one gain the
    /// stems still add up to the mix, lowered as a whole, and a stem past full scale is not
    /// clipped in its file. 0 when every stem is at or under the ceiling, or the set is silent.
    public static func stemGain(truePeaks: [Double]) -> Double {
        let loudest = truePeaks.filter(\.isFinite).max() ?? -Double.infinity
        return ExportLoudness.peak.peakGain(forTruePeak: loudest) ?? 0
    }

    public var title: String {
        switch self {
        case .off: "Off"
        case .minus14: "−14 LUFS"
        case .minus16: "−16 LUFS"
        case .minus23: "−23 LUFS"
        case .peak: "Peak −1 dBTP"
        case .club: "Club −8 LUFS"
        }
    }

    /// Whether a file measured at `integrated` LUFS is on this target, within `tolerance`. Always
    /// at Off and at Peak, which have no loudness to reach; never for a reading that is not a number (silence).
    public func isReached(by integrated: Double) -> Bool {
        guard let target else { return true }
        return integrated.isFinite && Swift.abs(integrated - target) <= Self.tolerance
    }
}
