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
    /// the next two, half a travel away at most (a gain a quarter), farther than a Vary, and the
    /// same seed sets up the same pad.
    func testTheCornersAreTheSoundAndThreeVariationsOfIt() throws {
        var farthest: Float = 0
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
            for (index, row) in rows.enumerated() where EffectVariation.moves(row) {
                let reach = row.unit == .decibels ? EffectMorph.cornerAmount / 2 : EffectMorph.cornerAmount
                for corner in 1..<4 {
                    let step = abs(EffectVariation.curve(of: corners[corner][index], row) - EffectVariation.curve(of: sound[index], row))
                    XCTAssertLessThanOrEqual(step, reach + 1e-5, "\(effect.rawValue).\(row.identifier) corner \(corner)")
                    farthest = Swift.max(farthest, step)
                }
            }
        }
        XCTAssertGreaterThan(farthest, 0.4, "a corner lies about half a travel away, twice a Vary's step")
    }

    /// Each corner of the pad plays exactly its corner's numbers, and the playing sound's choices,
    /// switches and kept values everywhere.
    func testEachCornerOfThePadPlaysItsCornersNumbers() {
        for effect in StandardEffect.allCases {
            let rows = EffectKernel.parameters(for: effect)
            let corners = EffectMorph.corners(rows, sound: rows.map(\.defaultValue), seed: 5)
            for (corner, (x, y)) in [(Float(0), Float(0)), (1, 0), (0, 1), (1, 1)].enumerated() {
                let sound = EffectMorph.blend(rows, corners: corners, playing: corners[0], x: x, y: y)
                for (index, row) in rows.enumerated() {
                    let name = "\(effect.rawValue).\(row.identifier) corner \(corner)"
                    let expected = EffectVariation.moves(row) ? corners[corner][index] : corners[0][index]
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
        let centre = EffectMorph.blend(rows, corners: corners, playing: left, x: 0.5, y: 0.5)
        XCTAssertEqual(centre[frequency], (30 * 1_000).squareRoot(), accuracy: 0.01)
        XCTAssertEqual(centre[gain], 0, accuracy: 1e-5)
        let quarter = EffectMorph.blend(rows, corners: corners, playing: left, x: 0.25, y: 0.9)
        XCTAssertEqual(quarter[gain], -9, accuracy: 1e-4, "only x crosses from left to right here")
        // Up the pad the top corners take over: the top right alone is 1 kHz at full height.
        let rising = EffectMorph.blend(rows, corners: [left, left, left, right], playing: left, x: 1, y: 0.5)
        XCTAssertEqual(rising[frequency], (30 * 1_000).squareRoot(), accuracy: 0.01)
    }

    /// A choice, a switch and a kept value are the ones the effect plays now wherever the finger
    /// is: not the other corners' and not the bottom left's, which may hold what played before a
    /// choice, a Vary or a level set since the corners were made.
    func testChoicesSwitchesAndKeptValuesAreTheOnesPlayingNow() throws {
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
        var quieter = squashed
        quieter[output] = -12
        var hall = room
        hall[mode] = 1
        for (x, y) in [(Float(0), Float(0)), (1, 1), (0.7, 0.2), (0.5, 0.5)] {
            XCTAssertEqual(EffectMorph.blend(delay, corners: [own, other, other, other], playing: own, x: x, y: y)[pingPong], 0)
            XCTAssertEqual(EffectMorph.blend(delay, corners: [own, own, own, own], playing: other, x: x, y: y)[pingPong], 1)
            XCTAssertEqual(EffectMorph.blend(reverb, corners: [room, otherRoom, otherRoom, otherRoom], playing: hall,
                                             x: x, y: y)[mode], 1)
            XCTAssertEqual(EffectMorph.blend(squish, corners: [squashed, louder, louder, louder], playing: quieter,
                                             x: x, y: y)[output], -12, "a trim lowered since the corners were made stays low")
        }
    }

    /// A point outside the pad is read at its edge and a coordinate that is not finite as 0; a
    /// missing corner, or one of another length, plays the bottom-left sound.
    func testBadPointsAndCornersReadSafely() throws {
        let gain = try index("lowGain", in: rows)
        var left = rows.map(\.defaultValue), right = left
        // Inside the range, so a point read past the pad would blend past the corners.
        left[gain] = -6
        right[gain] = 6
        let corners = [left, right, left, right]
        XCTAssertEqual(EffectMorph.blend(rows, corners: corners, playing: left, x: 2, y: -1)[gain], 6, accuracy: 1e-5)
        XCTAssertEqual(EffectMorph.blend(rows, corners: corners, playing: left, x: -3, y: 0.5)[gain], -6, accuracy: 1e-5)
        let upward = [left, left, right, right]
        XCTAssertEqual(EffectMorph.blend(rows, corners: upward, playing: left, x: 0.5, y: 3)[gain], 6, accuracy: 1e-5,
                       "and above the pad")
        XCTAssertEqual(EffectMorph.blend(rows, corners: corners, playing: left, x: .nan, y: 0)[gain], -6, accuracy: 1e-5)
        XCTAssertEqual(EffectMorph.blend(rows, corners: upward, playing: left, x: 0, y: .infinity)[gain], -6, accuracy: 1e-5,
                       "a coordinate that is not finite is the bottom, not the top")
        XCTAssertEqual(EffectMorph.blend(rows, corners: [left], playing: left, x: 1, y: 1)[gain], -6, accuracy: 1e-5,
                       "the missing corners play the bottom left")
        XCTAssertEqual(EffectMorph.blend(rows, corners: [left, [1, 2], left, left], playing: left, x: 1, y: 0)[gain], -6,
                       accuracy: 1e-5)
        XCTAssertEqual(EffectMorph.blend(rows, corners: [], playing: [], x: 0.5, y: 0.5), rows.map(\.defaultValue),
                       "four corners that agree play exactly their sound")
        XCTAssertEqual(EffectMorph.blend([], corners: corners, playing: left, x: 0.5, y: 0.5), [])
    }
}
