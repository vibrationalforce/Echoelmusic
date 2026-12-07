import CoreMIDI
import Darwin
import EchoelCore
import Foundation
import Synchronization

/// This file is compiled only into the disposable simulator app. CoreMIDI delivers
/// the input to Studio's real port and the saved file to a separate native receiver.
@MainActor enum OriginalMIDI2Acceptance {
    struct Receipt: Codable {
        let capturedEvents: Int
        let replayedEvents: Int
        let groups: [Int]
        let inputOffsetsFrames: [Int64]
        let replayOffsetsFrames: [Int64]
        let maximumTimingErrorFrames: Int64
        let midi1ReceiverPackets: Int
    }

    private struct Received: Sendable {
        let time: UInt64
        let first: UInt32
        let second: UInt32
    }

    static func run(in root: URL) async throws -> Receipt {
        func check(_ pass: Bool, _ why: String) throws {
            if !pass { throw NSError(domain: "OriginalMIDI2Acceptance", code: 1, userInfo: [NSLocalizedDescriptionKey: why]) }
        }
        let tag = UUID().uuidString
        let name = "Echoel MIDI2 sink " + tag
        let oldName = "Echoel MIDI1 sink " + tag
        let received = Mutex<[Received]>([])
        let downconverted = Mutex(0)
        var client = MIDIClientRef(), source = MIDIEndpointRef(), sink = MIDIEndpointRef(), oldSink = MIDIEndpointRef()
        try check(MIDIClientCreateWithBlock("Echoel MIDI2 acceptance" as CFString, &client) { _ in } == noErr, "Create client")
        defer { MIDIClientDispose(client) }
        try check(MIDISourceCreateWithProtocol(client, ("Echoel native source " + tag) as CFString, ._2_0, &source) == noErr, "Create input")
        let nativeStatus = MIDIDestinationCreateWithProtocol(client, name as CFString, ._2_0, &sink) { @Sendable list, _ in
            for packet in list.unsafeSequence() {
                let words = Array(MIDIEventPacket.WordCollection(packet))
                for i in stride(from: 0, to: words.count - words.count % 2, by: 2) {
                    let event = Received(time: packet.pointee.timeStamp, first: words[i], second: words[i + 1])
                    received.withLock { $0.append(event) }
                }
            }
        }
        try check(nativeStatus == noErr, "Create native receiver")
        let oldStatus = MIDIDestinationCreateWithProtocol(client, oldName as CFString, ._1_0, &oldSink) { @Sendable _, _ in
            downconverted.withLock { $0 += 1 }
        }
        try check(oldStatus == noErr, "Create MIDI 1 control receiver")

        let store = ProjectStore(project: Project(tempo: 139))
        let engine = AudioEngine()
        let input = MIDIInput(router: engine.live, store: store, engine: engine, writer: ParameterWriter(store: store, engine: engine))
        input.setMIDI2(true)
        input.start()
        engine.mpe.start()
        defer {
            engine.mpe.stopOriginal()
            input.setMIDI2(false)
        }
        var nativeID = MIDIUniqueID(), oldID = MIDIUniqueID()
        guard MIDIObjectGetIntegerProperty(sink, kMIDIPropertyUniqueID, &nativeID) == noErr,
              MIDIObjectGetIntegerProperty(oldSink, kMIDIPropertyUniqueID, &oldID) == noErr,
              let destination = engine.mpe.midi2Destinations.first(where: { $0.id == nativeID }),
              let old = engine.mpe.destinations.first(where: { $0.id == oldID }) else {
            throw NSError(domain: "OriginalMIDI2Acceptance.endpointDiscovery", code: 2)
        }
        try check(!engine.mpe.midi2Destinations.contains(old), "MIDI 1 was offered for native replay")
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        let ticksPerFrame = 1e9 * Double(tb.denom) / (48_000 * Double(tb.numer))
        let data: [(frame: Int64, words: [UInt32])] = [
            (0, [0x4592_3c01, 0x9234_5678, 0x4592_4300, 0x8abc_0000, 0x4792_3c00, 0x8def_0000]),
            (1057, [0x4562_3c00, 0x8123_4567, 0x45a2_4300, 0x1234_abcd, 0x4702_3c4a, 0xe123_0055]),
            (2849, [0x4582_3c01, 0x2345_abcd, 0x4582_4300, 0x3456_0000, 0x4782_3c00, 0x4567_0000])
        ]
        func inject() throws {
            let origin = mach_absolute_time() + UInt64(96 * ticksPerFrame)
            for group in data {
                var words = group.words
                var list = MIDIEventList()
                let when = origin + UInt64((Double(group.frame) * ticksPerFrame).rounded())
                let status = withUnsafeMutablePointer(to: &list) { pointer in
                    let first = MIDIEventListInit(pointer, ._2_0)
                    _ = MIDIEventListAdd(pointer, MemoryLayout<MIDIEventList>.size, first, when, words.count, &words)
                    return MIDIReceivedEventList(source, pointer)
                }
                try check(status == noErr, "Send native input")
            }
        }
        engine.live.startCapture(keepingMPE: false)
        try inject()
        try await Task.sleep(for: .milliseconds(155))
        try check(engine.live.stopCapture().performance == nil, "Original written with recording disabled")
        engine.live.startCapture(keepingMPE: true)
        try inject()
        try await Task.sleep(for: .milliseconds(155))
        guard let take = engine.live.stopCapture().performance,
              let file = try take.midi2.file(until: take.frames) else {
            throw NSError(domain: "OriginalMIDI2Acceptance.capture", code: 3)
        }
        let sequence = try MIDI2Performance.read(file)
        let expected = data.flatMap(\.words)
        let offsets = data.flatMap { entry in Array(repeating: entry.frame, count: entry.words.count / 2) }
        try check(sequence.events.flatMap { [$0.first, $0.second] } == expected, "Saved packet bits or ordering changed")
        guard let first = sequence.events.first else { throw CocoaError(.fileReadCorruptFile) }
        let captured = sequence.events.map { $0.frame - first.frame }
        try check(zip(offsets, captured).allSatisfy { abs($0 - $1) <= 1 }, "Capture timestamps changed")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("original.midi2")
        try file.write(to: url, options: .atomic)
        engine.mpe.auditionOriginal(url, on: old, format: .midi2)
        try check(!engine.mpe.isAuditioningOriginal, "Native data accepted by MIDI 1 audition")
        engine.mpe.auditionOriginal(url, on: destination, format: .midi2)
        for _ in 0..<250 where engine.mpe.isAuditioningOriginal { try await Task.sleep(for: .milliseconds(8)) }
        try check(!engine.mpe.isAuditioningOriginal, "Playback timeout")
        try await Task.sleep(for: .milliseconds(100))
        let played = received.withLock { $0 }
        try check(played.flatMap { [$0.first, $0.second] } == expected, "Independent receiver packet mismatch")
        guard let start = played.first?.time, start > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let replay = played.map { Int64(((Double($0.time) - Double(start)) / ticksPerFrame).rounded()) }
        let error = zip(replay, captured).map { abs($0 - $1) }.max() ?? .max
        try check(error <= 1, "Receiver timing differs by \\(error) frames")
        let midi1Count = downconverted.withLock { $0 }
        try check(midi1Count == 0, "Secondary MIDI 1 receiver got data")
        return Receipt(capturedEvents: sequence.events.count, replayedEvents: played.count, groups: [5,7],
                       inputOffsetsFrames: captured, replayOffsetsFrames: replay, maximumTimingErrorFrames: error,
                       midi1ReceiverPackets: midi1Count)
    }
}
