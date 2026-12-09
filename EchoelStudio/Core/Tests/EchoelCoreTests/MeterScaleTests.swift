import Foundation
import XCTest
@testable import EchoelCore

/// A song file or a MIDI file may carry many time signature changes. Checking them costs time in
/// proportion to their number, not its square: a crafted file with a few hundred thousand
/// changes on successive bar lines must neither freeze opening a song nor importing a MIDI file.
final class MeterScaleTests: XCTestCase {
    private static let count = 20_000
    /// Generous for a debug build on a slow runner; the quadratic check took minutes at this count.
    private static let budget: TimeInterval = 5

    /// 1/32 and 2/32 in turn, each change on the bar line the one before it ends.
    private static func alternating(_ count: Int) -> [TimeSignatureChange] {
        var changes: [TimeSignatureChange] = []
        changes.reserveCapacity(count)
        var tick: Tick = 0
        var current = TimeSignature(1, 32)
        for index in 0..<count {
            tick += MusicalTime.ticksPerBar(current)
            current = index % 2 == 0 ? TimeSignature(2, 32) : TimeSignature(1, 32)
            changes.append(TimeSignatureChange(tick: tick, signature: current))
        }
        return changes
    }

    func testManyMeterChangesValidateInLinearTime() throws {
        let changes = Self.alternating(Self.count)
        let start = Date()
        try Project.validateMeter(signature: TimeSignature(1, 32), changes: changes)
        XCTAssertLessThan(Date().timeIntervalSince(start), Self.budget)
        let map = MeterMap(signature: TimeSignature(1, 32), changes: changes)
        XCTAssertEqual(map.segments.count, Self.count + 1)
    }

    /// The linear check still refuses what the old one refused.
    func testTheLinearCheckStillRefusesAChangeOffABarLine() {
        var changes = Self.alternating(10)
        let last = changes[9]
        changes[9] = TimeSignatureChange(tick: last.tick + 1, signature: last.signature)
        XCTAssertThrowsError(try Project.validateMeter(signature: TimeSignature(1, 32), changes: changes))
        XCTAssertThrowsError(try Project.validateMeter(signature: .common, changes: [
            TimeSignatureChange(tick: MusicalTime.ticksPerBar(.common), signature: TimeSignature(7, 8)),
            TimeSignatureChange(tick: MusicalTime.ticksPerBar(.common) + MusicalTime.ticksPerBar(.common), signature: .common),
        ]), "4/4 then 7/8: one bar of 4/4 later is not a 7/8 bar line")
        XCTAssertNoThrow(try Project.validateMeter(signature: .common, changes: [
            TimeSignatureChange(tick: MusicalTime.ticksPerBar(.common), signature: TimeSignature(7, 8)),
            TimeSignatureChange(tick: MusicalTime.ticksPerBar(.common) + 2 * MusicalTime.ticksPerBar(TimeSignature(7, 8)),
                                signature: .common),
        ]))
    }

    /// A type-0 MIDI file at 960 ticks per quarter: the signature events, then one note if asked.
    private static func midiFile(_ changes: [TimeSignatureChange], first: TimeSignature, note: Bool) -> Data {
        var track: [UInt8] = []
        func variable(_ value: Int64) {
            var bytes: [UInt8] = [UInt8(value & 0x7F)]
            var rest = value >> 7
            while rest > 0 { bytes.insert(UInt8(rest & 0x7F) | 0x80, at: 0); rest >>= 7 }
            track += bytes
        }
        func signature(_ signature: TimeSignature) {
            let power = UInt8(signature.denominator.trailingZeroBitCount)
            track += [0xFF, 0x58, 0x04, UInt8(signature.numerator), power, 24, 8]
        }
        variable(0); signature(first)
        var previous: Tick = 0
        for change in changes {
            variable(change.tick - previous); signature(change.signature)
            previous = change.tick
        }
        if note {
            variable(0); track += [0x90, 60, 100]
            variable(120); track += [0x80, 60, 0]
        }
        variable(0); track += [0xFF, 0x2F, 0x00]
        func be32(_ value: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) } }
        let header: [UInt8] = Array("MThd".utf8) + be32(6) + [0, 0, 0, 1, 0x03, 0xC0]
        return Data(header + Array("MTrk".utf8) + be32(track.count) + track)
    }

    func testAMIDIFileWithManyMeterChangesImportsInLinearTime() throws {
        let changes = Self.alternating(Self.count)
        let start = Date()
        let content = try MIDIFileImport.read(Self.midiFile(changes, first: TimeSignature(1, 32), note: true))
        XCTAssertLessThan(Date().timeIntervalSince(start), Self.budget)
        XCTAssertEqual(content.timeSignature, TimeSignature(1, 32))
        XCTAssertEqual(content.timeSignatureChanges, changes)
    }

    func testAMIDIFileOfOnlyMeterChangesIsRefusedQuickly() {
        let changes = Self.alternating(Self.count)
        let start = Date()
        XCTAssertThrowsError(try MIDIFileImport.read(Self.midiFile(changes, first: TimeSignature(1, 32), note: false)))
        XCTAssertLessThan(Date().timeIntervalSince(start), Self.budget)
    }

    /// The import keeps dropping a repeat of the signature already playing, and an event off a bar line.
    func testTheImportStillDropsRepeatsAndOffBarEvents() throws {
        let bar = MusicalTime.ticksPerBar(.common)
        let changes = [
            TimeSignatureChange(tick: bar, signature: .common),              // repeat: dropped
            TimeSignatureChange(tick: 2 * bar, signature: TimeSignature(3, 4)),
            TimeSignatureChange(tick: 2 * bar + 100, signature: .common),     // off the 3/4 bar line: dropped
            TimeSignatureChange(tick: 2 * bar + MusicalTime.ticksPerBar(TimeSignature(3, 4)), signature: .common),
        ]
        let content = try MIDIFileImport.read(Self.midiFile(changes, first: .common, note: true))
        XCTAssertEqual(content.timeSignatureChanges, [changes[1], changes[3]])
    }
}
