import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelKernels

/// Every one of the kit's thirteen pieces hears its own tune, decay and level rows through the
/// kernel, sample for sample as the kit set directly. `testTheSoundRowsReachTheKitAndClamp`
/// hears only the kick; this one would catch a row that lands on the wrong piece. The pieces are
/// matched to their rows by an explicit table here, not by the order the kernel uses.
final class DrumKernelPieceRowsTests: XCTestCase {
    /// Row key, the piece it must reach, and a note that plays that piece.
    private static let pieces: [(key: String, piece: DrumKit.Piece, note: UInt8)] = [
        ("kick", .kick, 36), ("snare", .snare, 38), ("clap", .clap, 39), ("lowTom", .lowTom, 41),
        ("highTom", .highTom, 50), ("closedHat", .closedHat, 42), ("openHat", .openHat, 46), ("crash", .crash, 49),
        ("rim", .rim, 37), ("cowbell", .cowbell, 56), ("clave", .clave, 75), ("midTom", .midTom, 47), ("ride", .ride, 51),
    ]

    func testEveryPiecesRowsReachThatPieceAsTheKitSetDirectly() {
        let rows = InstrumentDevice.drums.parameters
        func address(_ key: String) -> Int { rows.firstIndex { $0.key.rawValue == key } ?? -1 }
        let kernel = DrumKernel(sampleRate: 48_000, maximumFrames: 4_096, level: 1)
        var kit = DrumKit(sampleRate: 48_000)
        // Note 37 plays the rim, 47 the mid tom and 51 the ride only where their rows say so.
        kernel.setParameter(address(SynthParameter.drumsSideStick.key.rawValue), 1)
        kernel.setParameter(address(SynthParameter.drumsMidTomNotes.key.rawValue), 1)
        kernel.setParameter(address(SynthParameter.drumsRideNotes.key.rawValue), 1)
        kit.setSideStick(.rim)
        kit.setMidTomNotes(.midTom)
        kit.setRideNotes(.ride)
        for (index, entry) in Self.pieces.enumerated() {
            // Distinct values for every piece, each strictly inside its row's range (tune −24…24,
            // decay 0.1…4, level 0…1) and none at a row's default, so a swapped or missing row
            // changes the sound: a value the kernel clamps, or one it would use without the row,
            // could not tell.
            let tune = Float(index * 3 - 16)
            let decay = Float(0.35) + Float(index) * Float(0.28)
            let level = Float(0.1) + Float(index) * Float(0.07)
            for (suffix, value) in [("tune", tune), ("decay", decay), ("level", level)] {
                let at = address("drums.\(entry.key).\(suffix)")
                XCTAssertGreaterThanOrEqual(at, 0, "drums.\(entry.key).\(suffix) is a row")
                kernel.setParameter(at, value)
            }
            kit.setSound(DrumKit.PieceSound(tune: tune, decay: decay, level: level), for: entry.piece)
        }
        for entry in Self.pieces {
            kernel.receive(status: 0x90, entry.note, 120)
            kit.noteOn(pitch: entry.note, velocity: 120)
        }

        var direct = [Float](repeating: 0, count: 4_800)
        direct.withUnsafeMutableBufferPointer { (buffer: inout UnsafeMutableBufferPointer<Float>) in
            kit.render(into: buffer)
        }
        XCTAssertEqual(render(kernel, frames: 4_800), direct, "all thirteen pieces play their own rows")
        XCTAssertGreaterThan(direct.map { abs($0) }.max() ?? 0, 0, "the reference is not silence")
    }

    /// At its defaults the kernel plays the clap on note 37, as it always did; the side stick's
    /// row puts the rim there, and back.
    func testNote37IsTheClapUntilTheSideStickRowSaysRim() {
        let rows = InstrumentDevice.drums.parameters
        let sideStick = rows.firstIndex { $0.key == SynthParameter.drumsSideStick.key } ?? -1
        XCTAssertGreaterThan(sideStick, 0)
        /// A note on a new kernel whose row was set to each of `values` in turn, each applied to the
        /// kit before the next: a value set and replaced before anything applies it never reaches
        /// the kit, so [1, 0] unapplied would be a fresh kernel and could not test the way back.
        func hit(_ note: UInt8, sideStick values: [Float] = []) -> [Float] {
            let kernel = DrumKernel(sampleRate: 48_000, maximumFrames: 4_096, level: 1)
            for value in values {
                kernel.setParameter(sideStick, value)
                kernel.commitParameters()
            }
            kernel.receive(status: 0x90, note, 120)
            return render(kernel, frames: 2_400)
        }
        let clap = hit(39)
        XCTAssertEqual(hit(37), clap, "the clap, sample for sample")
        XCTAssertNotEqual(hit(37, sideStick: [1]), clap, "the rim")
        XCTAssertEqual(hit(39, sideStick: [1]), clap, "39 stays the clap")
        XCTAssertEqual(hit(37, sideStick: [1, 0]), clap, "and back: Rim, then Clap again on the same kernel")
    }

    /// At its defaults the kernel plays the high tom on notes 47 and 48, as it always did; the
    /// mid tom's row puts the mid tom on both, and back, while 50 stays the high tom.
    func testNotes47And48AreTheHighTomUntilTheirRowSaysMidTom() {
        let row = InstrumentDevice.drums.parameters.firstIndex { $0.key == SynthParameter.drumsMidTomNotes.key } ?? -1
        XCTAssertGreaterThan(row, 0)
        let high = hit(50, row: row)
        XCTAssertEqual(hit(47, row: row), high, "the high tom, sample for sample")
        XCTAssertEqual(hit(48, row: row), high)
        let mid = hit(47, row: row, values: [1])
        XCTAssertNotEqual(mid, high, "the mid tom")
        XCTAssertEqual(hit(48, row: row, values: [1]), mid, "48 plays the mid tom too")
        XCTAssertEqual(hit(50, row: row, values: [1]), high, "50 stays the high tom")
        XCTAssertEqual(hit(47, row: row, values: [1, 0]), high, "and back: Mid Tom, then High Tom again on the same kernel")
    }

    /// At its defaults the kernel plays the crash on notes 51 and 59 and nothing on 53, as it always
    /// did; the ride's row puts the ride on all three, and back, while 49 stays the crash.
    func testNotes51And59AreTheCrashUntilTheirRowSaysRide() {
        let row = InstrumentDevice.drums.parameters.firstIndex { $0.key == SynthParameter.drumsRideNotes.key } ?? -1
        XCTAssertGreaterThan(row, 0)
        let crash = hit(49, row: row)
        XCTAssertEqual(hit(51, row: row), crash, "the crash, sample for sample")
        XCTAssertEqual(hit(59, row: row), crash)
        XCTAssertEqual(hit(53, row: row).map { abs($0) }.max(), 0, "53 plays nothing")
        let ride = hit(51, row: row, values: [1])
        XCTAssertNotEqual(ride, crash, "the ride")
        XCTAssertGreaterThan(ride.map { abs($0) }.max() ?? 0, 0)
        XCTAssertEqual(hit(53, row: row, values: [1]), ride, "the bell note plays the ride")
        XCTAssertEqual(hit(59, row: row, values: [1]), ride)
        XCTAssertEqual(hit(49, row: row, values: [1]), crash, "49 stays the crash")
        XCTAssertEqual(hit(51, row: row, values: [1, 0]), crash, "and back: Ride, then Crash again on the same kernel")
    }

    /// A note on a new kernel whose row `row` was set to each of `values` in turn, each applied
    /// before the next, as `testNote37IsTheClapUntilTheSideStickRowSaysRim` does.
    private func hit(_ note: UInt8, row: Int, values: [Float] = []) -> [Float] {
        let kernel = DrumKernel(sampleRate: 48_000, maximumFrames: 4_096, level: 1)
        for value in values {
            kernel.setParameter(row, value)
            kernel.commitParameters()
        }
        kernel.receive(status: 0x90, note, 120)
        return render(kernel, frames: 2_400)
    }

    private func render(_ kernel: DrumKernel, frames: Int) -> [Float] {
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        left.withUnsafeMutableBufferPointer { (l: inout UnsafeMutableBufferPointer<Float>) in
            right.withUnsafeMutableBufferPointer { (r: inout UnsafeMutableBufferPointer<Float>) in
                guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                kernel.render(frames: frames, left: lp, right: rp, gain: 1)
            }
        }
        return left
    }
}
