import EchoelCore
import XCTest
@testable import EchoelKernels

/// The XY pad's morph (`EffectMorph`): four corner sounds, the sound at a point between them, and
/// what a drag never moves.
final class EffectMorphTests: XCTestCase {
    private let rows = EffectKernel.parameters(for: .equalizer)

    private func index(_ identifier: String, in rows: [EffectParameter]) throws -> Int {
        try XCTUnwrap(rows.firstIndex { $0.identifier == identifier }, identifier)
    }

    /// The bottom left is the sound itself, the other three are its variations from the seed and
    /// the next two, half a travel away at most, and the same seed sets up the same pad.
    func testTheCornersAreTheSoundAndThreeVariationsOfIt() {
        for effect in StandardEffect.allCases {
            let rows = EffectKernel.parameters(for: effect)
            let sound = rows.map(\.defaultValue)
            let corners = EffectMorph.corners(rows, sound: sound, seed: 40)
            XCTAssertEqual(corners.count, 4)
            XCTAssertEqual(corners[0], sound, effect.rawValue)
            for corner in 1..<4 {
                XCTAssertEqual(corners[corner],
                               EffectVariation.vary(rows, values: sound, amount: EffectMorph.cornerAmount, seed: 40 + UInt64(corner - 1)),
                               "\(effect.rawValue) corner \(corner)")
            }
            XCTAssertEqual(EffectMorph.corners(rows, sound: sound, seed: 40), corners)
        }
    }

    /// Each corner of the pad plays exactly its corner's numbers, and the bottom left's choices,
    /// switches and kept values everywhere.
    func testEachCornerOfThePadPlaysItsCornersNumbers() {
        for effect in StandardEffect.allCases {
            let rows = EffectKernel.parameters(for: effect)
            let corners = EffectMorph.corners(rows, sound: rows.map(\.defaultValue), seed: 5)
            for (corner, (x, y)) in [(Float(0), Float(0)), (1, 0), (0, 1), (1, 1)].enumerated() {
                let sound = EffectMorph.blend(rows, corners: corners, x: x, y: y)
                for (index, row) in rows.enumerated() {
                    let name = "\(effect.rawValue).\(row.identifier) corner \(corner)"
                    let numberMoves = EffectVariation.role(of: row) == .sound && row.unit != .choice && row.unit != .boolean
                    let expected = numberMoves ? corners[corner][index] : corners[0][index]
                    XCTAssertEqual(sound[index], expected, name)
                }
            }
        }
    }

    /// Between the corners a number blends along its travel: a frequency along its logarithmic
    /// travel (30 Hz and 1 kHz meet at 173 Hz, not at 515), a gain along its linear one.
    func testANumberBlendsAlongItsTravel() throws {
        let frequency = try index("lowFrequency", in: rows)
        let gain = try index("lowGain", in: rows)
        var left = rows.map(\.defaultValue), right = left
        left[frequency] = 30
        right[frequency] = 1_000
        left[gain] = -18
        right[gain] = 18
        let corners = [left, right, left, right]
        let centre = EffectMorph.blend(rows, corners: corners, x: 0.5, y: 0.5)
        XCTAssertEqual(centre[frequency], (30 * 1_000).squareRoot(), accuracy: 0.01)
        XCTAssertEqual(centre[gain], 0, accuracy: 1e-5)
        let quarter = EffectMorph.blend(rows, corners: corners, x: 0.25, y: 0.9)
        XCTAssertEqual(quarter[gain], -9, accuracy: 1e-4, "only x crosses from left to right here")
        // Up the pad the top corners take over: the top right alone is 1 kHz at full height.
        let rising = EffectMorph.blend(rows, corners: [left, left, left, right], x: 1, y: 0.5)
        XCTAssertEqual(rising[frequency], (30 * 1_000).squareRoot(), accuracy: 0.01)
    }

    /// A choice, a switch and a kept value stay as the bottom-left sound has them wherever the
    /// finger is, even where the other corners hold others.
    func testChoicesSwitchesAndKeptValuesNeverMoveUnderADrag() throws {
        let delay = EffectKernel.parameters(for: .delay)
        let pingPong = try index("pingPong", in: delay)
        let own = delay.map(\.defaultValue)
        var other = own
        other[pingPong] = 1
        let reverb = EffectKernel.parameters(for: .reverb)
        let mode = try index("mode", in: reverb)
        let room = reverb.map(\.defaultValue)
        var otherRoom = room
        otherRoom[mode] = 2
        let squish = EffectKernel.parameters(for: .squish)
        let output = try index("output", in: squish)
        let squashed = squish.map(\.defaultValue)
        var louder = squashed
        louder[output] = 12
        for (x, y) in [(Float(1), Float(1)), (0.7, 0.2), (0.5, 0.5)] {
            XCTAssertEqual(EffectMorph.blend(delay, corners: [own, other, other, other], x: x, y: y)[pingPong], 0)
            XCTAssertEqual(EffectMorph.blend(reverb, corners: [room, otherRoom, otherRoom, otherRoom], x: x, y: y)[mode],
                           reverb[mode].defaultValue)
            XCTAssertEqual(EffectMorph.blend(squish, corners: [squashed, louder, louder, louder], x: x, y: y)[output], 0)
        }
    }

    /// A point outside the pad is read at its edge and a coordinate that is not a number as 0; a
    /// missing corner, or one of another length, plays the bottom-left sound.
    func testBadPointsAndCornersReadSafely() throws {
        let gain = try index("lowGain", in: rows)
        var left = rows.map(\.defaultValue), right = left
        // Inside the range, so a point read past the pad would blend past the corners.
        left[gain] = -6
        right[gain] = 6
        let corners = [left, right, left, right]
        XCTAssertEqual(EffectMorph.blend(rows, corners: corners, x: 2, y: -1)[gain], 6, accuracy: 1e-5)
        XCTAssertEqual(EffectMorph.blend(rows, corners: corners, x: -3, y: 0.5)[gain], -6, accuracy: 1e-5)
        XCTAssertEqual(EffectMorph.blend(rows, corners: [left, left, right, right], x: 0.5, y: 3)[gain], 6, accuracy: 1e-5,
                       "and above the pad")
        XCTAssertEqual(EffectMorph.blend(rows, corners: corners, x: .nan, y: .infinity)[gain], -6, accuracy: 1e-5)
        XCTAssertEqual(EffectMorph.blend(rows, corners: [left], x: 1, y: 1)[gain], -6, accuracy: 1e-5,
                       "the missing corners play the bottom left")
        XCTAssertEqual(EffectMorph.blend(rows, corners: [left, [1, 2], left, left], x: 1, y: 0)[gain], -6, accuracy: 1e-5)
        XCTAssertEqual(EffectMorph.blend(rows, corners: [], x: 0.5, y: 0.5), rows.map(\.defaultValue),
                       "four corners that agree play exactly their sound")
        XCTAssertEqual(EffectMorph.blend([], corners: corners, x: 0.5, y: 0.5), [])
    }
}
