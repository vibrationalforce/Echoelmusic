import EchoelCore
import Foundation

/// A set is an archive in Files, never a giant in-memory song. All offsets are integer
/// sample frames, shared by every track. One consumer owns this object, off the audio thread.
public final class LiveSetArchive {
    public enum Failure: Error, Equatable { case invalidLayout, invalidBlock, closed, createFailed }
    public struct Layout: Codable, Equatable, Sendable {
        public let rate: Int
        /// Channel numbers on the interface, one-based, in the order written.
        public let inputs: [Int]
        public let stereo: Bool
        public let partFrames: Int
        public var bytesPerSecond: Int64 { Int64(rate) * Int64(inputs.count) * 4 }
        public var width: Int { stereo ? 2 : 1 }

        /// A single USB device can change rate or channel count while the disk
        /// worker prepares the folder. Never arm a tap against the previous format.
        public func matchesCheckedInput(sampleRate: Double?, channelCount: Int, checkedChannels: Int) -> Bool {
            sampleRate == Double(rate) && min(channelCount, 64) == checkedChannels &&
                inputs.allSatisfy { $0 <= checkedChannels }
        }

        /// Compare the original hardware count before applying the selection cap.
        public func matchesInspectedInput(sampleRate: Double?, channelCount: Int,
                                          inspectedChannelCount: Int) -> Bool {
            channelCount == inspectedChannelCount &&
                matchesCheckedInput(sampleRate: sampleRate, channelCount: channelCount,
                                    checkedChannels: min(inspectedChannelCount, 64))
        }

        public init(from decoder: Decoder) throws {
            let keys = try decoder.container(keyedBy: CodingKeys.self)
            let hz = try keys.decode(Int.self, forKey: .rate)
            let frames = try keys.decode(Int.self, forKey: .partFrames)
            try self.init(rate: hz, inputs: keys.decode([Int].self, forKey: .inputs),
                          stereo: keys.decode(Bool.self, forKey: .stereo), partSeconds: frames / max(1, hz))
            guard frames == partFrames else { throw Failure.invalidLayout }
        }

        public init(rate: Int, inputs: [Int], stereo: Bool, partSeconds: Int = 60) throws {
            guard (8_000...192_000).contains(rate), (1...60).contains(partSeconds),
                  (1...32).contains(inputs.count), inputs.allSatisfy({ (1...64).contains($0) }),
                  Set(inputs).count == inputs.count, !stereo || inputs.count.isMultiple(of: 2)
            else { throw Failure.invalidLayout }
            self.rate = rate
            self.inputs = inputs
            self.stereo = stereo
            partFrames = rate * partSeconds
        }
    }

    public struct Part: Codable, Sendable, Equatable {
        public let startFrame: Int64
        public let frames: Int
        public let files: [String]
    }

    public struct End: Codable, Sendable {
        public let frames: Int64
        public let parts: Int
        public let reason: String
    }

    public let folder: URL
    public let layout: Layout
    public private(set) var sealedFrames: Int64 = 0
    public private(set) var partCount = 0
    private var frameCount = 0
    private var expectedTrackBytes: UInt64 = 0
    private var tracks = [FileHandle]()
    // Track the open file itself. Reading attributes by path here could inspect a
    // different file after a move in Files. This runs only on the disk worker.
    private struct TrackMark: Equatable {
        let seconds: Int64
        let nanoseconds: Int64
        let device: UInt64
        let inode: UInt64
        let changedSeconds: Int64
        let changedNanoseconds: Int64

        init(_ file: FileHandle, size: UInt64) throws {
            var info = stat()
            guard fstat(file.fileDescriptor, &info) == 0,
                  info.st_size >= 0, UInt64(info.st_size) == size else { throw Failure.invalidBlock }
            #if canImport(Darwin)
            let stamp = info.st_mtimespec
            let changed = info.st_ctimespec
            #else
            let stamp = info.st_mtim
            let changed = info.st_ctim
            #endif
            seconds = Int64(stamp.tv_sec)
            nanoseconds = Int64(stamp.tv_nsec)
            device = UInt64(truncatingIfNeeded: info.st_dev)
            inode = UInt64(truncatingIfNeeded: info.st_ino)
            changedSeconds = Int64(changed.tv_sec)
            changedNanoseconds = Int64(changed.tv_nsec)
        }
    }
    private var marks = [TrackMark]()
    private var sealedMarks = [[TrackMark]]()
    // A transient comparison for accidental edits and repairs in this writer's
    // lifetime. Never serialize Swift's randomly seeded Hasher or use it for
    // authentication. Feed the original PCM on the disk worker only.
    private var payloads = [Hasher]()
    private var sealedPayloads = [[Int]]()

    private func checkOpenTracks() throws {
        guard tracks.count == marks.count, tracks.count == payloads.count,
              tracks.count == names.count, tracks.count == identities.count else { throw Failure.invalidBlock }
        for index in tracks.indices { try checkOpenTrack(index) }
    }

    private func checkOpenTrack(_ index: Int) throws {
        let track = tracks[index]
        let before = marks[index]
        let observed = try TrackMark(track, size: expectedTrackBytes)
        guard observed != before else { return }
        // The metadata timestamp can change without a write. Keep modification
        // time strict while writing, and never trust a restored modification
        // time alone. Use a separate reader so the writer's cursor never moves.
        guard observed.device == before.device, observed.inode == before.inode,
              observed.seconds == before.seconds, observed.nanoseconds == before.nanoseconds,
              let current, try Self.directoryIdentity(current) == writingIdentity else {
            throw Failure.invalidBlock
        }
        try checkFolder()
        let url = current.appendingPathComponent(names[index])
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              ProjectLibrary.identity(of: url) == identities[index] else { throw Failure.invalidBlock }
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        let prefix = header(frames: 0)
        guard try TrackMark(reader, size: expectedTrackBytes) == observed,
              try reader.read(upToCount: prefix.count) == prefix else { throw Failure.invalidBlock }
        let snapshot = payloads[index]
        try Self.verifyPCM(reader, bytes: Int(expectedTrackBytes) - prefix.count, expected: snapshot.finalize())
        guard try TrackMark(track, size: expectedTrackBytes) == observed,
              ProjectLibrary.identity(of: url) == identities[index] else { throw Failure.invalidBlock }
        marks[index] = observed
    }

    // Called only on the disk worker and only after an unexpected timestamp.
    // The part layout bounds the total, and each read is at most 64 KiB.
    private static func verifyPCM(_ reader: FileHandle, bytes: Int, expected: Int) throws {
        var checksum = Hasher()
        var remaining = bytes
        while remaining > 0 {
            guard let chunk = try reader.read(upToCount: min(remaining, 65_536)),
                  !chunk.isEmpty else { throw Failure.invalidBlock }
            chunk.withUnsafeBytes { bytes in checksum.combine(bytes: bytes) }
            remaining -= chunk.count
        }
        guard remaining == 0, checksum.finalize() == expected else { throw Failure.invalidBlock }
    }

    // Keep only file identities on this disk worker, never in the shared report.
    // Two pairs of a take normally have identical WAV headers and lengths.
    private typealias TrackIdentity = ProjectLibrary.PackageIdentity
    private var identities: [TrackIdentity] = []
    private var sealedTracks: [[TrackIdentity]] = []
    private var names = [String]()
    private var current: URL?
    private let folderIdentity: ProjectLibrary.PackageIdentity
    private var writingIdentity: ProjectLibrary.PackageIdentity?
    private enum State { case open, abandoned, finished }
    private var state = State.open
    private var staging: [Float]

    public init(folder: URL, layout: Layout) throws {
        // Recheck even a decoded layout, including the header size bounds.
        let checked = try Layout(rate: layout.rate, inputs: layout.inputs, stereo: layout.stereo,
                                 partSeconds: layout.partFrames / max(1, layout.rate))
        guard checked == layout else { throw Failure.invalidLayout }
        self.folder = folder
        self.layout = checked
        staging = Array(repeating: 0, count: 8_192 * checked.width)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        folderIdentity = try Self.directoryIdentity(folder)
        try Self.publish(checked, as: "layout.json", in: folder)
    }

    /// Interleaved float frames in layout order. A block can span any number of boundaries.
    /// On any write error this instance becomes unusable; the last complete part is left alone.
    public func write(_ samples: UnsafeBufferPointer<Float>) throws {
        guard state == .open else { throw Failure.closed }
        let count = layout.inputs.count
        guard samples.count.isMultiple(of: count) else { throw Failure.invalidBlock }
        let frames = samples.count / count
        var position = 0
        do {
            while position < frames {
                if current == nil { try beginPart() }
                let length = min(frames - position, layout.partFrames - frameCount, 8_192)
                let width = layout.width
                // Another file handle can truncate a partial WAV without moving
                // our cursor. Writing at the old offset would silently zero-fill
                // the gap and restore the expected final size. Check every lane
                // before advancing any of them, entirely on the disk worker.
                // A changed mtime is a hard stop. A changed ctime alone requires
                // checking the bytes written so far before any more are appended.
                try checkOpenTracks()
                let byteCount = length * width * MemoryLayout<Float>.size
                for track in tracks.indices {
                    let first = position * count + track * width
                    for frame in 0..<length {
                        let src = first + frame * count
                        staging[frame * width] = samples[src]
                        if width == 2 { staging[2 * frame + 1] = samples[src + 1] }
                    }
                    // Apple silicon and supported CI hosts are little-endian.
                    try staging.withUnsafeBytes { bytes in
                        try checkOpenTrack(track)
                        let block = UnsafeRawBufferPointer(rebasing: bytes[..<byteCount])
                        try tracks[track].write(contentsOf: block)
                        payloads[track].combine(bytes: block)
                    }
                    marks[track] = try TrackMark(tracks[track], size: expectedTrackBytes + UInt64(byteCount))
                }
                expectedTrackBytes += UInt64(byteCount)
                frameCount += length
                position += length
                if frameCount == layout.partFrames { try seal() }
            }
        } catch {
            abandon()
            throw error
        }
    }

    public func finish(reason: String) throws {
        guard state == .open else { throw Failure.closed }
        do {
            if current != nil { try seal() }
            // A previously sealed pair may have moved in Files while later parts
            // were recording. Keep the final audio but never certify a broken set.
            if partCount > 0 { try verifyStructure(expectedReason: nil) }
            try checkFolder()
            let end = End(frames: sealedFrames, parts: partCount, reason: reason)
            try Self.publish(end, as: "end.json", in: folder)
            state = .finished
        } catch {
            abandon()
            throw error
        }
    }

    /// Reopen only this writer's own files on its worker after closing. The writer's
    /// counts, layout and generated names are authoritative, never paths from JSON.
    /// Only a timestamp change after sealing needs a bounded PCM reread.
    /// This does not establish sound or clock quality.
    public func verifyClosedFiles(expectedReason: String) throws {
        guard state == .finished, current == nil, partCount > 0 else { throw Failure.closed }
        try verifyStructure(expectedReason: expectedReason)
    }

    // Before publication there is no end manifest. A requested post-close
    // inspection independently reopens everything, including the stop reason.
    private func verifyStructure(expectedReason: String?) throws {
        try checkFolder()
        let manager = FileManager.default
        let decoder = JSONDecoder()
        func read<T: Decodable>(_ type: T.Type, at file: URL) throws -> T {
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { throw Failure.invalidBlock }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            guard let bytes = try handle.read(upToCount: 65_537), bytes.count <= 65_536,
                  try handle.seekToEnd() == UInt64(bytes.count) else { throw Failure.invalidBlock }
            return try decoder.decode(type, from: bytes)
        }
        let stored = try read(Layout.self, at: folder.appendingPathComponent("layout.json"))
        guard sealedTracks.count == partCount, sealedMarks.count == partCount,
              sealedPayloads.count == partCount, stored == layout else { throw Failure.invalidBlock }
        if let expectedReason {
            let end = try read(End.self, at: folder.appendingPathComponent("end.json"))
            guard end.frames == sealedFrames, end.parts == partCount,
                  end.reason == expectedReason else { throw Failure.invalidBlock }
        }
        let entries = try manager.contentsOfDirectory(atPath: folder.path)
        guard !entries.contains(where: { $0.hasSuffix(".partial") }),
              entries.filter({ $0.hasPrefix("Part-") }).count == partCount else { throw Failure.invalidBlock }
        let files = stride(from: 0, to: layout.inputs.count, by: layout.width).map { trackName(at: $0) }
        var position: Int64 = 0
        for number in 1...partCount {
            let dir = folder.appendingPathComponent(String(format: "Part-%06d", number), isDirectory: true)
            let info = try dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else { throw Failure.invalidBlock }
            let part = try read(Part.self, at: dir.appendingPathComponent("part.json"))
            let frames = Int(min(Int64(layout.partFrames), sealedFrames - position))
            guard frames > 0, part.startFrame == position, part.frames == frames,
                  part.files == files else { throw Failure.invalidBlock }
            // These parts were already sealed, even on the first pass before end.json.
            // A metadata-only touch in Files need not invalidate an otherwise intact set.
            try verifyTracks(in: dir, files: files, frames: frames, expected: sealedTracks[number - 1],
                             recorded: sealedMarks[number - 1], sealedChecks: sealedPayloads[number - 1])
            position += Int64(frames)
        }
        guard position == sealedFrames else { throw Failure.invalidBlock }
    }

    /// Reopen the named tracks on the disk worker. The original handles can still
    /// accept writes after a track has disappeared or been replaced in Files.
    private func verifyTracks(in dir: URL, files: [String], frames: Int, expected: [TrackIdentity],
                              recorded: [TrackMark], sealedChecks: [Int]?) throws {
        guard files.count == expected.count, files.count == recorded.count,
              sealedChecks == nil || sealedChecks?.count == files.count else { throw Failure.invalidBlock }
        let prefix = header(frames: frames)
        let size = UInt64(prefix.count + frames * layout.width * 4)
        for index in files.indices {
            let name = files[index]
            let identity = expected[index]
            let url = dir.appendingPathComponent(name)
            let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { throw Failure.invalidBlock }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let observed = try TrackMark(handle, size: size)
            guard observed.device == recorded[index].device, observed.inode == recorded[index].inode,
                  ProjectLibrary.identity(of: url) == identity,
                  try handle.read(upToCount: prefix.count) == prefix else { throw Failure.invalidBlock }
            if observed != recorded[index] {
                // During the final header check any mismatch is fatal. For a sealed
                // track, compare all PCM before accepting a different timestamp.
                guard let sealedChecks else { throw Failure.invalidBlock }
                try Self.verifyPCM(handle, bytes: Int(size) - prefix.count, expected: sealedChecks[index])
            }
            guard try TrackMark(handle, size: size) == observed,
                  ProjectLibrary.identity(of: url) == identity else { throw Failure.invalidBlock }
        }
    }

    private func trackName(at offset: Int) -> String {
        let suffix = layout.stereo ? "-\(layout.inputs[offset + 1])" : ""
        return "In-\(layout.inputs[offset])\(suffix).wav"
    }

    private func abandon() {
        for track in tracks { try? track.close() }
        tracks.removeAll()
        state = .abandoned
    }

    // Files can move a live archive or substitute a directory while the open WAV
    // handles still refer to the original files. Check on the disk worker at boundaries.
    private static func directoryIdentity(_ url: URL) throws -> ProjectLibrary.PackageIdentity {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              let identity = ProjectLibrary.identity(of: url) else { throw Failure.createFailed }
        return identity
    }

    private func checkFolder() throws {
        guard try Self.directoryIdentity(folder) == folderIdentity else { throw Failure.createFailed }
    }

    /// Publish complete JSON by a same-directory move. An existing manifest is a
    /// collision, never permission to replace it with this recording's counts.
    private static func publish<T: Encodable>(_ value: T, as name: String, in directory: URL) throws {
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        try JSONEncoder().encode(value).write(to: temporary, options: .withoutOverwriting)
        do {
            try FileManager.default.moveItem(at: temporary, to: directory.appendingPathComponent(name))
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    private func beginPart() throws {
        try checkFolder()
        let url = folder.appendingPathComponent("Writing-\(partCount + 1).partial", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        writingIdentity = try Self.directoryIdentity(url)
        current = url
        let prefix = header(frames: 0)
        expectedTrackBytes = UInt64(prefix.count)
        for offset in stride(from: 0, to: layout.inputs.count, by: layout.width) {
            let name = trackName(at: offset)
            let path = url.appendingPathComponent(name)
            try prefix.write(to: path, options: .withoutOverwriting)
            guard let identity = ProjectLibrary.identity(of: path) else { throw Failure.createFailed }
            let track = try FileHandle(forWritingTo: path)
            identities.append(identity)
            tracks.append(track)
            try track.seek(toOffset: expectedTrackBytes)
            marks.append(try TrackMark(track, size: expectedTrackBytes))
            payloads.append(Hasher())
            names.append(name)
        }
    }

    /// The entire folder is promoted after every channel has exactly the same number
    /// of frames and a final header. A killed process leaves an identifiable partial.
    private func seal() throws {
        guard let current, frameCount > 0 else { throw Failure.createFailed }
        let prefix = header(frames: frameCount)
        try checkOpenTracks()
        for index in tracks.indices {
            let track = tracks[index]
            try track.seek(toOffset: 0)
            try checkOpenTrack(index)
            try track.write(contentsOf: prefix)
            try track.synchronize()
            marks[index] = try TrackMark(track, size: expectedTrackBytes)
            try track.close()
        }
        // Validate before the rename and counter update, also for short recordings
        // that do not request the final two-hour archive inspection.
        try checkFolder()
        guard try Self.directoryIdentity(current) == writingIdentity else { throw Failure.createFailed }
        try verifyTracks(in: current, files: names, frames: frameCount, expected: identities,
                         recorded: marks, sealedChecks: nil)
        let part = Part(startFrame: sealedFrames, frames: frameCount, files: names)
        try Self.publish(part, as: "part.json", in: current)
        let final = folder.appendingPathComponent(String(format: "Part-%06d", partCount + 1), isDirectory: true)
        try FileManager.default.moveItem(at: current, to: final)
        sealedPayloads.append(payloads.map { $0.finalize() })
        payloads.removeAll(keepingCapacity: true)
        sealedMarks.append(marks)
        marks = []
        sealedTracks.append(identities)
        identities = []
        sealedFrames += Int64(frameCount)
        partCount += 1
        self.current = nil
        writingIdentity = nil
        frameCount = 0
        tracks.removeAll(keepingCapacity: true)
        names.removeAll(keepingCapacity: true)
    }

    /// WAVE_FORMAT_IEEE_FLOAT (18-byte fmt with cbSize = 0) and fact sample count.
    private func header(frames: Int) -> Data {
        var data = Data()
        func ascii(_ text: String) { data.append(contentsOf: text.utf8) }
        func little<T: FixedWidthInteger>(_ number: T) {
            withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) }
        }
        let block = layout.width * 4
        let payload = UInt32(frames * block)
        ascii("RIFF")
        little(UInt32(50) + payload)
        ascii("WAVEfmt ")
        little(UInt32(18))
        little(UInt16(3))
        little(UInt16(layout.width))
        little(UInt32(layout.rate))
        little(UInt32(layout.rate * block))
        little(UInt16(block))
        little(UInt16(32))
        little(UInt16(0))
        ascii("fact")
        little(UInt32(4))
        little(UInt32(frames))
        ascii("data")
        little(payload)
        return data
    }
}

extension LiveSetArchive {
    /// Immutable measurements from a drained take. No file names, hardware identifiers,
    /// input labels, error descriptions or audio can enter the shared text.
    public struct Receipt: Sendable {
        public enum Stop: String, Sendable {
            case user = "User Stop"
            case interruption = "Interrupted"
            case storage = "Storage check failed"
            case stalled = "Input stalled"
            case inputFault = "Input fault"
            case unknown = "Unconfirmed stop"
        }

        let rate: Int
        let channels: Int
        let stereo: Bool
        let partFrames: Int
        let parts: Int
        let captured: Int64
        let saved: Int64
        let stop: Stop
        public let verified: Bool

        public var framesMatch: Bool { saved > 0 && captured == saved }

        public var passed: Bool {
            verified && stop == .user && framesMatch && saved >= Int64(rate) * 7_200 &&
                Int64(parts) == (saved - 1) / Int64(partFrames) + 1
        }

        public var report: String {
            let seconds = saved / Int64(rate)
            let duration = String(format: "%02lld:%02lld:%02lld", seconds / 3_600, seconds / 60 % 60, seconds % 60)
            return """
            Echoelmusic · USB Live Set
            2 h capture and closure check · \(passed ? "Passed" : "Not passed")
            \(verified ? "Saved" : "Written") duration · \(duration) (whole seconds)
            \(rate) Hz · \(channels) inputs · \(stereo ? "Stereo pairs" : "Mono")
            Frames per channel · \(captured) captured · \(saved) \(verified ? "saved" : "written, unverified")
            \(parts) parts · \(stop.rawValue)
            Manifests, WAV headers, sizes and offsets · \(verified ? "Verified" : "Failed")
            Audio content and hardware clock accuracy were not checked.
            """
        }
    }

    /// Call on the disk worker after finish and the final input drain. A failed
    /// inspection still produces a diagnostic without claiming a completed test.
    public func receipt(capturedFrames: Int64, stop: Receipt.Stop, expectedReason: String) -> Receipt {
        let verified: Bool
        do {
            try verifyClosedFiles(expectedReason: expectedReason)
            verified = true
        } catch {
            verified = false
        }
        return Receipt(rate: layout.rate, channels: layout.inputs.count, stereo: layout.stereo,
                       partFrames: layout.partFrames, parts: partCount, captured: capturedFrames,
                       saved: sealedFrames, stop: stop, verified: verified)
    }
}
