import Foundation
import XCTest
@testable import EchoelCore

final class MPEPerformanceTests: XCTestCase {
    func testEveryFourteenBitBendSurvivesItsMemberChannelAndTimestamp() throws {
        var capture = MPEPerformance()
        capture.receive(source: 7, frame: 0, status: 0x91, 69, 100)
        for value in 0..<16_384 {
            let member = UInt8(1 + value % 15)
            capture.receive(source: 7, frame: Int64(value * 25), status: 0xE0 | member,
                            UInt8(value & 127), UInt8(value >> 7))
        }
        let file = try XCTUnwrap(capture.file(from: 0, until: 409_600, sampleRate: 48_000))
        let messages = try MPEPerformance.messages(in: file)
        let bends = messages.filter { $0.status & 0xF0 == 0xE0 }
        XCTAssertEqual(bends.count, 16_384)
        for (expected, event) in bends.enumerated() {
            let value = Int(event.first) | (Int(event.second) << 7)
            guard event.tick == expected, value == expected, Int(event.status & 15) == 1 + expected % 15 else {
                XCTFail("Altered bend, channel or timestamp at index \(expected)")
                return
            }
        }
        XCTAssertEqual(messages.last?.status, 0x81)
        XCTAssertEqual(messages.last?.tick, 16_384)
    }

    func testAnOversizedUnsignedTrackLengthIsRejectedOnNarrowAndWideTargets() throws {
        var capture = MPEPerformance()
        capture.receive(source: 1, frame: 0, status: 0x91, 60, 100)
        var file = try XCTUnwrap(capture.file(from: 0, until: 10, sampleRate: 48_000))
        file.replaceSubrange(18..<22, with: [255, 255, 255, 255])
        XCTAssertThrowsError(try MPEPerformance.messages(in: file))
    }

    func testIndependentUnisonMembersHoldTheirBendPressureSlideAndRelease() throws {
        var capture = MPEPerformance()
        capture.receive(source: 2, frame: 0, status: 0xe1, 1, 64)
        capture.receive(source: 3, frame: 0, status: 0xe1, 99, 99)
        capture.receive(source: 2, frame: 0, status: 0x91, 60, 100)
        capture.receive(source: 2, frame: 0, status: 0x92, 60, 90)
        capture.receive(source: 2, frame: 25, status: 0xe1, 127, 95)
        capture.receive(source: 2, frame: 25, status: 0xe2, 0, 32)
        capture.receive(source: 2, frame: 25, status: 0xd1, 77, 0)
        capture.receive(source: 2, frame: 25, status: 0xd2, 33, 0)
        capture.receive(source: 2, frame: 25, status: 0xb1, 74, 63)
        capture.receive(source: 2, frame: 25, status: 0xb2, 74, 107)
        capture.receive(source: 2, frame: 50, status: 0x81, 60, 50)
        capture.receive(source: 3, frame: 75, status: 0x82, 60, 50)
        capture.receive(source: 2, frame: 75, status: 0xd2, 57, 0)
        let data = try XCTUnwrap(capture.file(from: 0, until: 100, sampleRate: 48_000))
        // Independently specified format-0 track bytes: delta times 0 / 1, 14-bit bends,
        // two-byte channel pressure, intact channels and release velocity. Stop ends only ch 3.
        let body: [UInt8] = [
            0, 255, 81, 3, 7, 161, 32,
            0, 225, 1, 64, 0, 145, 60, 100, 0, 146, 60, 90,
            1, 225, 127, 95, 0, 226, 0, 32, 0, 209, 77, 0, 210, 33,
            0, 177, 74, 63, 0, 178, 74, 107, 1, 129, 60, 50,
            1, 210, 57, 1, 130, 60, 0, 0, 255, 47, 0
        ]
        XCTAssertEqual(Array(data.prefix(18)), [77,84,104,100,0,0,0,6,0,0,0,1,3,192,77,84,114,107])
        XCTAssertEqual(Array(data[18..<22]), [0, 0, 0, UInt8(body.count)])
        XCTAssertEqual(Array(data.dropFirst(22)), body)
        let playback = try MPEPerformance.messages(in: data)
        XCTAssertEqual(playback.map(\.tick), [0,0,0,1,1,1,1,1,1,2,3,4])
        XCTAssertEqual(playback.map(\.status), [225,145,146,225,226,209,210,177,178,129,210,130])
        XCTAssertEqual(playback.last?.seconds, 4.0 / 1920)
        XCTAssertThrowsError(try MPEPerformance.messages(in: Data(data.dropLast())))
        var unsafe = data
        unsafe[30] = 0xf0
        XCTAssertThrowsError(try MPEPerformance.messages(in: unsafe))
    }

    func testDisconnectAndStopEndOnlyTheChosenSourceAndReleaseSustain() throws {
        var capture = MPEPerformance()
        capture.receive(source: 7, frame: 0, status: 0x91, 60, 95)
        capture.receive(source: 7, frame: 25, status: 0xb1, 64, 127)
        capture.disconnected(4, at: 50)
        let stop = try XCTUnwrap(capture.file(from: 0, until: 75, sampleRate: 48_000))
        XCTAssertEqual(try MPEPerformance.messages(in: stop).map(\.status), [0x91,0xb1,0x81,0xb1])
        capture.disconnected(7, at: 75)
        let unplug = try XCTUnwrap(capture.file(from: 0, until: 100, sampleRate: 48_000))
        let ends = try MPEPerformance.messages(in: unplug).filter { $0.tick == 3 }
        XCTAssertEqual(ends.count, 32)
        XCTAssertTrue(ends.contains { $0.status == 0xb1 && $0.first == 123 })
        XCTAssertEqual(try MPEPerformance.messages(in: unplug).last?.tick, 3)
    }

    func testUndoRemovesOriginalFromShareAndRedoFindsItAgain() async throws {
        try await MainActor.run {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let library = ProjectLibrary(directory: root)
            let original = library.newURL(for: "Original")
            let store = ProjectStore(project: Project(tempo: 120))
            let track = TrackID(), clip = ClipID()
            try store.perform(.addTrack(id: track, name: "Controller", kind: .instrument, index: nil))
            try store.perform(.createClip(track: track, id: clip, name: "Take 1", length: 3840))
            try library.write(store.project, to: original)
            var capture = MPEPerformance()
            capture.receive(source: 42, frame: 0, status: 0x91, 60, 100)
            let file = try XCTUnwrap(capture.file(from: 0, until: 100, sampleRate: 48_000))
            try MPEPerformance.save(file, for: clip, in: original)
            store.undo()
            let undoShare = library.newURL(for: "Undone")
            _ = try ProjectLibrary.shareableCopy(of: store.project, mediaIn: original, at: undoShare)
            XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(MPEPerformance.url(for: clip, in: undoShare)).path))
            store.redo()
            let redoShare = library.newURL(for: "Restored")
            _ = try ProjectLibrary.shareableCopy(of: store.project, mediaIn: original, at: redoShare)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(MPEPerformance.url(for: clip, in: redoShare))), file)
        }
    }

    func testLegacySongAndCleanShareOnlyCarryAnExistingClipsTake() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ProjectLibrary(directory: root)
        let origin = library.newURL(for: "Recorded")
        var song = Project(tempo: 120)
        let track = TrackID(), clip = ClipID()
        try Command.addTrack(id: track, name: "MPE", kind: .instrument, index: nil).apply(to: &song)
        try Command.createClip(track: track, id: clip, name: "Take 1", length: 3840).apply(to: &song)
        try library.write(song, to: origin)
        let before = try ProjectCodec.encode(song)
        XCTAssertEqual(MPEPerformance.savedClips(in: song, package: origin), [])
        var take = MPEPerformance()
        XCTAssertNil(try take.file(from: 0, until: 100, sampleRate: 48_000))
        take.receive(source: 0, frame: 0, status: 0x91, 64, 100)
        let file = try XCTUnwrap(take.file(from: 0, until: 100, sampleRate: 48_000))
        try MPEPerformance.save(file, for: clip, in: origin)
        let orphan = ClipID()
        try MPEPerformance.save(file, for: orphan, in: origin)
        let share = library.newURL(for: "Shared")
        XCTAssertEqual(try ProjectLibrary.shareableCopy(of: song, mediaIn: origin, at: share), [])
        let secondLibrary = ProjectLibrary(directory: root.appendingPathComponent("Imported"))
        let adopted = try secondLibrary.adopt(share)
        let adoptedFile = try XCTUnwrap(MPEPerformance.url(for: clip, in: adopted))
        XCTAssertEqual(try MPEPerformance.messages(in: Data(contentsOf: adoptedFile)),
                       try MPEPerformance.messages(in: file))
        let reopened = try library.read(share)
        XCTAssertEqual(try ProjectCodec.encode(reopened), before)
        XCTAssertEqual(MPEPerformance.savedClips(in: reopened, package: share), [clip])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(MPEPerformance.url(for: clip, in: share))), file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(MPEPerformance.url(for: orphan, in: share)).path))
    }
}

extension MPEPerformanceTests {
    func testStopReleasesOnlyOutstandingHoldsOnTheirOriginalChannels() throws {
        var take = MPEPerformance()
        take.receive(source: 1, frame: 0, status: 0xb0, 66, 64)
        take.receive(source: 2, frame: 0, status: 0xbf, 69, 127)
        take.receive(source: 1, frame: 25, status: 0x91, 60, 90)
        take.receive(source: 1, frame: 50, status: 0xb1, 64, 127)
        take.receive(source: 1, frame: 50, status: 0xb1, 66, 127)
        take.receive(source: 1, frame: 50, status: 0xb1, 69, 127)
        take.receive(source: 1, frame: 75, status: 0xb1, 66, 63)
        take.receive(source: 1, frame: 75, status: 0xbf, 69, 127)
        take.receive(source: 1, frame: 75, status: 0xbf, 121, 0)
        let file = try XCTUnwrap(take.file(from: 0, until: 100, sampleRate: 48_000))
        let stop = try MPEPerformance.messages(in: file).filter { $0.tick == 4 }
        XCTAssertEqual(stop.map { [$0.status, $0.first, $0.second] },
                       [[0x81, 60, 0], [0xb0, 66, 0], [0xb1, 64, 0], [0xb1, 69, 0]])
    }

    func testStopUsesPlaybackOrderForLateNoteAndPedalMessages() throws {
        var take = MPEPerformance()
        take.receive(source: 7, frame: 0, status: 0x91, 60, 95)
        take.receive(source: 7, frame: 75, status: 0x91, 60, 96)
        take.receive(source: 7, frame: 75, status: 0xb0, 64, 127)
        take.receive(source: 7, frame: 25, status: 0x81, 60, 5)
        take.receive(source: 7, frame: 25, status: 0xb0, 64, 0)
        let file = try XCTUnwrap(take.file(from: 0, until: 100, sampleRate: 48_000))
        let events = try MPEPerformance.messages(in: file)
        XCTAssertEqual(events.map(\.tick), [0, 1, 1, 3, 3, 4, 4])
        XCTAssertEqual(events.map(\.status), [0x91, 0x81, 0xb0, 0x91, 0xb0, 0x81, 0xb0])
    }

    func testFirstDisconnectSealsOriginalAndNoQueuedStrikeFollowsCleanup() throws {
        var take = MPEPerformance()
        take.receive(source: 7, frame: 0, status: 0x91, 60, 95)
        take.disconnected(1, at: 25)
        take.receive(source: 7, frame: 50, status: 0xb0, 66, 127)
        take.receive(source: 7, frame: 50, status: 0xbf, 69, 127)
        take.receive(source: 7, frame: 150, status: 0x9f, 64, 90)
        take.disconnected(7, at: 75)
        take.receive(source: 7, frame: 25, status: 0x91, 70, 127)
        take.disconnected(7, at: 100)
        let file = try XCTUnwrap(take.file(from: 0, until: 200, sampleRate: 48_000))
        let events = try MPEPerformance.messages(in: file)
        XCTAssertEqual(events.last?.tick, 3)
        XCTAssertFalse(events.contains { $0.status == 0x91 && $0.first == 70 })
        let stop = events.filter { $0.tick == 3 }
        XCTAssertEqual(stop.first?.status, 0x9f)
        XCTAssertEqual(stop.filter { $0.first == 123 }.count, 16)
        XCTAssertTrue(stop.contains { $0.status == 0xb0 && $0.first == 66 && $0.second == 0 })
        XCTAssertTrue(stop.contains { $0.status == 0xbf && $0.first == 69 && $0.second == 0 })
    }

    func testDisconnectAtEventCapacityDoesNotDiscardTheOriginal() throws {
        var take = MPEPerformance()
        take.receive(source: 7, frame: 0, status: 0x91, 60, 95)
        for i in 1..<MPEPerformance.maximumEvents {
            take.receive(source: 7, frame: Int64(i), status: 0xd1, UInt8(i & 127), 0)
        }
        let end = Int64(MPEPerformance.maximumEvents)
        take.disconnected(7, at: end)
        let file = try XCTUnwrap(take.file(from: 0, until: end, sampleRate: 48_000))
        let events = try MPEPerformance.messages(in: file)
        XCTAssertEqual(events.count, MPEPerformance.maximumEvents + 32)
        XCTAssertEqual(events.first?.status, 0x91)
        XCTAssertEqual(events.last?.status, 0xbf)
        XCTAssertEqual(events.last?.first, 123)
    }
}

extension MPEPerformanceTests {
    func testOneReleaseAfterTwoIdenticalStrikesStillNeedsANoteOffAtStop() throws {
        var take = MPEPerformance()
        take.receive(source: 1, frame: 0, status: 0x91, 60, 120)
        take.receive(source: 1, frame: 25, status: 0x91, 60, 100)
        take.receive(source: 1, frame: 50, status: 0x91, 60, 0)
        take.receive(source: 1, frame: 50, status: 0x92, 60, 100)
        take.receive(source: 1, frame: 75, status: 0xb2, 123, 0)
        let file = try XCTUnwrap(take.file(from: 0, until: 100, sampleRate: 48_000))
        let stop = try MPEPerformance.messages(in: file).filter { $0.tick == 4 }
        XCTAssertEqual(stop.map { [$0.status, $0.first, $0.second] }, [[0x81, 60, 0]])
    }

    func testExcessiveRetriggersUseBoundedCleanupOnOnlyTheAffectedChannel() throws {
        var take = MPEPerformance()
        for i in 0..<129 { take.receive(source: 7, frame: Int64(i), status: 0x9f, 60, 95) }
        take.receive(source: 7, frame: 150, status: 0x92, 65, 92)
        let file = try XCTUnwrap(take.file(from: 0, until: 200, sampleRate: 48_000))
        let stop = try MPEPerformance.messages(in: file).filter { $0.tick == 8 }
        XCTAssertEqual(stop.map { [$0.status, $0.first, $0.second] }, [[0x82, 65, 0], [0xbf, 123, 0]])
    }

    func testFullOriginalWithEveryKeyAndPedalReadsBackButAnExtraEventIsRejected() throws {
        var take = MPEPerformance()
        take.receive(source: 7, frame: 0, status: 0x91, 60, 95)
        for channel in UInt8(0)...15 {
            for pitch in UInt8(0)...127 where channel != 1 || pitch != 60 {
                take.receive(source: 7, frame: 0, status: 0x90 | channel, pitch, 100)
            }
            for cc: UInt8 in [64, 66, 69] {
                take.receive(source: 7, frame: 0, status: 0xb0 | channel, cc, 64)
            }
        }
        let releases = 16 * (128 + 3)
        for _ in releases..<MPEPerformance.maximumEvents {
            take.receive(source: 7, frame: 25, status: 0xd1, 80, 0)
        }
        var file = try XCTUnwrap(take.file(from: 0, until: 50, sampleRate: 48_000))
        let messages = try MPEPerformance.messages(in: file)
        XCTAssertEqual(messages.count, MPEPerformance.maximumEvents + releases)
        XCTAssertEqual(messages.filter { $0.tick == 2 }.count, releases)
        file.insert(contentsOf: [0, 0xd1, 0], at: file.count - 4)
        var length = UInt32(file.count - 22).bigEndian
        withUnsafeBytes(of: &length) { file.replaceSubrange(18..<22, with: $0) }
        XCTAssertThrowsError(try MPEPerformance.messages(in: file))
        take.receive(source: 7, frame: 50, status: 0xd1, 0, 0)
        XCTAssertThrowsError(try take.file(from: 0, until: 50, sampleRate: 48_000))
    }
}
