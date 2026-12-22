import EchoelCore
import XCTest
@testable import EchoelKernels

/// The effects' Vary (`EffectVariation`): a seeded step inside each number's range that leaves an
/// effect's levels, its listening switches, the song's frame, its choices and switches alone.
final class EffectVariationTests: XCTestCase {
    private func defaults(_ effect: StandardEffect) -> (rows: [EffectParameter], values: [Float]) {
        let rows = EffectKernel.parameters(for: effect)
        return (rows, rows.map(\.defaultValue))
    }

    /// The same seed gives the same sound; another seed gives another one for every effect that
    /// has a sound to move.
    func testTheSameSeedGivesTheSameSoundAndAnotherSeedAnother() {
        for effect in StandardEffect.allCases {
            let (rows, values) = defaults(effect)
            let first = EffectVariation.vary(rows, values: values, amount: 0.3, seed: 7)
            XCTAssertEqual(EffectVariation.vary(rows, values: values, amount: 0.3, seed: 7), first, effect.rawValue)
            XCTAssertEqual(first.count, rows.count)
            XCTAssertNotEqual(EffectVariation.vary(rows, values: values, amount: 0.3, seed: 8), first, effect.rawValue)
            XCTAssertNotEqual(first, values, "\(effect.rawValue): Vary moves the sound")
        }
    }

    /// Every value stays in its range, a number moves at most the amount along its travel and a
    /// gain at most half of it, and a named choice or a switch keeps its value.
    func testEveryValueStaysInItsRangeAndMovesAtMostTheAmount() {
        for effect in StandardEffect.allCases {
            let (rows, values) = defaults(effect)
            for seed in UInt64(0)..<40 {
                let varied = EffectVariation.vary(rows, values: values, amount: 0.3, seed: seed)
                for (row, (before, after)) in zip(rows, zip(values, varied)) {
                    let name = "\(effect.rawValue).\(row.identifier) seed \(seed)"
                    XCTAssertTrue(row.range.contains(after), name)
                    switch row.unit {
                    case .choice, .boolean:
                        XCTAssertEqual(after, before, name)
                    case .seconds, .hertz, .decibels, .ratio, .amount:
                        let step = abs(EffectVariation.curve(of: after, row) - EffectVariation.curve(of: before, row))
                        XCTAssertLessThanOrEqual(step, (row.unit == .decibels ? 0.15 : 0.3) + 1e-5, name)
                    }
                }
            }
        }
    }

    /// At the largest amount, from every seed tried, what is not a number of the sound stays
    /// exactly as it was, even where it sits away from its default: levels, listening switches,
    /// the frame, choices and switches.
    func testWhatIsNotANumberOfTheSoundNeverMoves() {
        for effect in StandardEffect.allCases {
            let rows = EffectKernel.parameters(for: effect)
            // Away from the defaults: a third of the way along each range.
            let values = rows.map { $0.range.lowerBound + ($0.range.upperBound - $0.range.lowerBound) / 3 }
            for seed in UInt64(0)..<40 {
                let varied = EffectVariation.vary(rows, values: values, amount: 1, seed: seed)
                for (index, row) in rows.enumerated() where !EffectVariation.moves(row) {
                    XCTAssertEqual(varied[index], values[index], "\(effect.rawValue).\(row.identifier) seed \(seed)")
                }
            }
        }
    }

    /// Every parameter Vary keeps, by effect, so a new one gets its role on purpose: a new output,
    /// solo or key that is not on this list would move.
    func testTheKeptParametersAreExactlyThese() {
        var kept: [String] = []
        for effect in StandardEffect.allCases {
            for row in EffectKernel.parameters(for: effect) where EffectVariation.role(of: row) != .sound {
                kept.append("\(effect.rawValue).\(row.identifier)")
            }
        }
        XCTAssertEqual(kept, Self.kept)
    }

    /// Nothing moves at amount 0 or at an amount that is not finite, and an amount past 1 is 1.
    /// A value that is missing or not a number reads as the default, one past the range as its
    /// end, and an extra one is not read.
    func testNoAmountMovesNothingAndBadValuesReadAsTheDefault() {
        let rows = EffectKernel.parameters(for: .equalizer)
        let values = rows.map(\.defaultValue)
        XCTAssertEqual(EffectVariation.vary(rows, values: values, amount: 0, seed: 3), values)
        XCTAssertEqual(EffectVariation.vary(rows, values: values, amount: .nan, seed: 3), values)
        XCTAssertEqual(EffectVariation.vary(rows, values: values, amount: -1, seed: 3), values)
        XCTAssertEqual(EffectVariation.vary(rows, values: values, amount: .infinity, seed: 3), values)
        let deepmaster = EffectKernel.parameters(for: .deepmaster)
        XCTAssertEqual(EffectVariation.vary(deepmaster, values: deepmaster.map(\.defaultValue), amount: 5, seed: 3),
                       EffectVariation.vary(deepmaster, values: deepmaster.map(\.defaultValue), amount: 1, seed: 3),
                       "an amount past 1 is 1")
        var odd = values
        odd[0] = .nan
        odd[1] = .infinity
        odd[2] = 1_000
        XCTAssertEqual(EffectVariation.vary(rows, values: odd, amount: 0, seed: 3),
                       [rows[0].defaultValue, rows[1].defaultValue, rows[2].range.upperBound] + values.dropFirst(3))
        XCTAssertEqual(EffectVariation.vary(rows, values: [], amount: 0, seed: 3), values)
        XCTAssertEqual(EffectVariation.vary(rows, values: values + [5, 6], amount: 0, seed: 3), values)
        XCTAssertEqual(EffectVariation.vary([], values: values, amount: 1, seed: 3), [])
    }

    /// A frequency moves along its logarithmic travel: from the top of the EQ's low band (1 kHz,
    /// range 30 Hz … 1 kHz) a quarter of the travel down is about 416 Hz. A linear step of a
    /// quarter could not reach below 757 Hz.
    func testAFrequencyMovesAlongItsLogarithmicTravel() throws {
        let rows = EffectKernel.parameters(for: .equalizer)
        let band = try XCTUnwrap(rows.firstIndex { $0.identifier == "lowFrequency" })
        XCTAssertEqual(rows[band].range, 30...1_000)
        var values = rows.map(\.defaultValue)
        values[band] = 1_000
        let reached = (UInt64(0)..<64).map { EffectVariation.vary(rows, values: values, amount: 0.25, seed: $0)[band] }
        let lowest = try XCTUnwrap(reached.min())
        XCTAssertLessThan(lowest, 600, "a step along the logarithmic travel")
        XCTAssertGreaterThanOrEqual(lowest, 1_000 * powf(30 / 1_000, 0.25) * 0.999)
        // A gain moves along its linear travel, half as far: the EQ's low gain, −18 … 18, by at
        // most 4.5 dB.
        let gain = try XCTUnwrap(rows.firstIndex { $0.identifier == "lowGain" })
        let gains = (UInt64(0)..<64).map { EffectVariation.vary(rows, values: values, amount: 0.25, seed: $0)[gain] }
        XCTAssertLessThanOrEqual(gains.map(abs).max() ?? 99, 4.5 + 1e-4)
        XCTAssertGreaterThan(gains.map(abs).max() ?? 0, 3, "the steps reach most of the way")
    }

    /// A time and a ratio move along their logarithmic travel as a frequency does: from the top of
    /// every such range, a quarter step reaches below where a linear quarter could, and never past
    /// the logarithmic quarter.
    func testATimeAndARatioMoveAlongTheirLogarithmicTravel() {
        var checked: Set<String> = []
        for effect in StandardEffect.allCases {
            let rows = EffectKernel.parameters(for: effect)
            for (index, row) in rows.enumerated() where EffectVariation.moves(row) && EffectVariation.isLogarithmic(row) {
                let low = row.range.lowerBound, high = row.range.upperBound
                var values = rows.map(\.defaultValue)
                values[index] = high
                let lowest = (UInt64(0)..<64).map { EffectVariation.vary(rows, values: values, amount: 0.25, seed: $0)[index] }.min() ?? high
                let name = "\(effect.rawValue).\(row.identifier)"
                XCTAssertLessThan(lowest, high - 0.25 * (high - low), name)
                XCTAssertGreaterThanOrEqual(lowest, high * powf(low / high, 0.25) * 0.999, name)
                checked.insert("\(row.unit)")
            }
        }
        XCTAssertEqual(checked, ["seconds", "hertz", "ratio"], "every logarithmic unit is checked")
    }

    private static let kept: [String] = [
        "compressor.makeup", "limiter.gain", "limiter.ceiling",
        "pitchCorrection.key", "pitchCorrection.scale", "pitchCorrection.tuning", "pitchCorrection.reference",
        "harmonizer.key", "harmonizer.scale",
        "transientDesigner.output", "midSide.midGain", "midSide.sideGain", "multibandCompressor.makeup",
        "multibandClipper.inputGain", "multibandClipper.ceiling", "deEsser.listen", "squish.output",
        "deepmaster.input", "deepmaster.consoleDrive", "deepmaster.tapeAutoGain", "deepmaster.glueMakeup",
        "deepmaster.muMakeup", "deepmaster.bandAutoGain",
        "deepmaster.subSolo", "deepmaster.bassSolo", "deepmaster.lowMidsSolo", "deepmaster.bodySolo",
        "deepmaster.presenceBandSolo", "deepmaster.airBandSolo", "deepmaster.ceiling", "deepmaster.output",
        "deepmaster.push", "deepmaster.vinyl", "deepmaster.discTrim",
        "deepmaster.linkedMode", "deepmaster.linkedTarget", "deepmaster.linkedReference",
        "deepmaster.linkedGain", "deepmaster.linkedResponse",
        "envelopeFollower.gain", "harmonics.output", "whirltool.freeze", "tubeStage.input", "tubeStage.output",
        "granularFreeze.freeze",
        "busCompressor.makeup", "tubeEQ.output", "valveCompressor.makeup", "consoleChannel.output",
        "multibandLimiter.ceiling", "liveEQ.output",
        "deepmasterLive.input", "deepmasterLive.consoleDrive", "deepmasterLive.tapeAutoGain",
        "deepmasterLive.glueMakeup", "deepmasterLive.muMakeup", "deepmasterLive.bandAutoGain",
        "deepmasterLive.subSolo", "deepmasterLive.bassSolo", "deepmasterLive.lowMidsSolo",
        "deepmasterLive.bodySolo", "deepmasterLive.presenceBandSolo", "deepmasterLive.airBandSolo",
        "deepmasterLive.ceiling", "deepmasterLive.output", "deepmasterLive.push",
        "deepmasterLive.vinyl", "deepmasterLive.discTrim",
        "deepmasterLive.linkedMode", "deepmasterLive.linkedTarget", "deepmasterLive.linkedReference",
        "deepmasterLive.linkedGain", "deepmasterLive.linkedResponse",
    ]
}
