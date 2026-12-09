import Foundation
import XCTest
@testable import EchoelCore

final class MIDI2PerformanceTests: XCTestCase {
    func testIndependentGroupsUnisonsAndFullWidthValuesAtOriginalFrames() throws {
        var take = MIDI2Performance()
        take.receive(source: 2, frame: 0, first: 0x4fb2_4a00, second: 0xffff)
        take.receive(source: 1, frame: 1, first: 0x4132_0102, second: 0x7654_3210)
        take.receive(source: 1, frame: 7, first: 0x4192_4533, second: 0xabcd_0123)
        take.receive(source: 1, frame: 7, first: 0x4792_4500, second: 0x7654_0000)
        take.receive(source: 3, frame: 7, first: 0x4792_4500, second: 0x3300_0000)
        take.receive(source: 1, frame: 152, first: 0x4762_4500, second: 0x8123_4567)
        take.receive(source: 1, frame: 151, first: 0x4112_454a, second: 0xdef0_a432)
        take.receive(source: 1, frame: 152, first: 0x47a2_4500, second: 0x7fff_0001)
        take.receive(source: 1, frame: 200, first: 0x4182_4533, second: 0x2345_abcd)
        take.receive(source: 1, frame: 200, first: 0x4782_4500, second: 0xabcd_0000)
        let file = try XCTUnwrap(take.file(until: 2_200_098))
        let clip = try MIDI2Performance.read(file)
        XCTAssertEqual(clip.endFrame, 2_200_098)
        XCTAssertEqual(clip.events.map(\.frame), [1, 7, 7, 151, 152, 152, 200, 200])
        XCTAssertEqual(clip.events.map(\.first), [0x41320102, 0x41924533, 0x47924500, 0x4112454a, 0x47624500, 0x47a24500, 0x41824533, 0x47824500])
        XCTAssertEqual(clip.events.map(\.second), [0x76543210, 0xabcd0123, 0x76540000, 0xdef0a432, 0x81234567, 0x7fff0001, 0x2345abcd, 0xabcd0000])
        XCTAssertEqual(file.prefix(16), Data([83,77,70,50,67,76,73,80,0,64,0,0,0,48,93,192]))
    }

    func testDisconnectStopsOnlyTheOriginalSourceAtItsLastTimeAndSealsTheTake() throws {
        var take = MIDI2Performance()
        take.receive(source: 4, frame: 7, first: 0x4291_4000, second: 0x3456_0000)
        take.receive(source: 4, frame: 7, first: 0x42b1_4200, second: 0x8000_0000)
        take.disconnected(9, at: 8)
        take.disconnected(4, at: 19)
        take.receive(source: 4, frame: 22, first: 0x42e1_0000, second: 0x8567_1234)
        let file = try XCTUnwrap(take.file(until: 50))
        let clip = try MIDI2Performance.read(file)
        XCTAssertEqual(clip.endFrame, 50)
        XCTAssertEqual(clip.events.map(\.frame), [7, 7, 19, 19])
        XCTAssertEqual(clip.events.suffix(2).map(\.first), [0x4281_4000, 0x42b1_4200])
        XCTAssertEqual(clip.events.suffix(2).map(\.second), [0,0])
    }

    func testRejectsTruncatedOversizedReservedSysexChangedTimingAndTrailingData() throws {
        var take = MIDI2Performance()
        take.receive(source: 1, frame: 0, first: 0x4192_4500, second: 0x8000_0000)
        let file = try XCTUnwrap(take.file(until: 4))
        for offset in [0, 13, 46, 76, 80] {
            var bad = file
            bad[offset] = 0x50
            XCTAssertThrowsError(try MIDI2Performance.read(bad))
        }
        XCTAssertThrowsError(try MIDI2Performance.read(file.dropLast()))
        XCTAssertThrowsError(try MIDI2Performance.read(file + Data([0,0,0,0])))
        XCTAssertThrowsError(try MIDI2Performance.read(Data(count: MPEPerformance.maximumBytes + 4)))
        var noStrike = MIDI2Performance()
        noStrike.receive(source: 1, frame: 3, first: 0x4172_4500, second: .max)
        noStrike.receive(source: 1, frame: 3, first: 0x21e2_1001, second: .max)
        XCTAssertNil(try noStrike.file(until: 10))
    }

    func testBoundedCaptureFailsWithoutSavingAPartialOriginalAndDanglingNotesCannotBeAuditioned() throws {
        var take = MIDI2Performance()
        take.receive(source: 1, frame: 0, first: 0x4090_3000, second: 0x8000_0000)
        var openVoice = try XCTUnwrap(take.file(until: 100))
        // Remove the recorder's DCS + 64-bit note off before the final DCS + End of Clip.
        openVoice.removeSubrange((openVoice.count - 32)..<(openVoice.count - 20))
        XCTAssertThrowsError(try MIDI2Performance.read(openVoice))
        for frame in 1...MPEPerformance.maximumEvents {
            take.receive(source: 1, frame: Int64(frame), first: 0x40a0_3000, second: UInt32(frame))
        }
        XCTAssertThrowsError(try take.file(until: Int64(MPEPerformance.maximumEvents)))
    }

    func testRenameTempoUndoAndCleanShareUseOnlyTheClipID() async throws {
        try await MainActor.run {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let library = ProjectLibrary(directory: root)
            let original = library.newURL(for: "Original")
            let store = ProjectStore(project: Project(tempo: 93))
            let track = TrackID(), clip = ClipID()
            try store.perform(.addTrack(id: track, name: "Input", kind: .instrument, index: nil))
            try store.perform(.createClip(track: track, id: clip, name: "Take 1", length: 3840))
            var take = MIDI2Performance()
            take.receive(source: 1, frame: 197, first: 0x4f90_3c01, second: 0x9876_cdef)
            let file = try XCTUnwrap(take.file(until: 1000))
            try library.write(store.project, to: original)
            try MPEPerformance.save(file, for: clip, in: original, format: .midi2)
            store.undo()
            let clean = library.newURL(for: "Undo")
            _ = try ProjectLibrary.shareableCopy(of: store.project, mediaIn: original, at: clean)
            XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(MPEPerformance.url(for: clip, in: clean, format: .midi2)).path))
            store.redo()
            try store.perform(.renameClip(clip, name: "New title"))
            try store.perform(.setTempo(bpm: 143))
            let share = library.newURL(for: "Share")
            _ = try ProjectLibrary.shareableCopy(of: store.project, mediaIn: original, at: share)
            let opened = try library.read(share)
            XCTAssertEqual(opened.clip(clip)?.name, "New title")
            XCTAssertEqual(MPEPerformance.savedClips(in: opened, package: share, format: .midi2), [clip])
            XCTAssertEqual(MPEPerformance.savedClips(in: opened, package: share), [])
            let saved = try Data(contentsOf: XCTUnwrap(MPEPerformance.url(for: clip, in: share, format: .midi2)))
            XCTAssertEqual(saved, file)
            XCTAssertEqual(try MIDI2Performance.read(saved).events.first?.frame, 197)
        }
    }
}
