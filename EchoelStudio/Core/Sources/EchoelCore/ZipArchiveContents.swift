import Foundation

extension ZipArchive {
    /// Metadata for display only. Never resolve a member's path against the file system.
    public struct Member: Sendable, Equatable, Identifiable {
        public let path: String
        public let isDirectory: Bool
        /// Declared size. Listing an archive does not decompress or authenticate the payload.
        public let bytes: UInt64
        public var id: String { path }
    }

    public enum ListingError: Error, Equatable, Sendable {
        case malformed, unsupported, limit, unsafePath
    }

    /// A bounded, read-only view of a classic ZIP. Run on a worker, never on a render or UI
    /// thread. A broken or ambiguous entry rejects the whole list, never a partial success.
    public static func contents(of url: URL) throws -> [Member] {
        try measuredContents(of: url).members
    }

    /// Count file reads here, so the small-pack regression test never depends on wall time.
    static func measuredContents(of url: URL) throws -> (members: [Member], reads: Int) {
        try Task.checkCancellation()
        let file = try MediaFileCopy.input(url)
        defer { try? file.close() }
        let initial = try MediaFileCopy.snapshot(file)
        let size = initial.size
        guard size <= maximumSize else { throw ListingError.limit }
        guard size >= 22 else { throw ListingError.malformed }
        // The trailer can be followed by up to 65,535 bytes of archive comment.
        let start = size - min(size, 22 + 65_535)
        let reader = DirectoryReader(file: file)
        let tail = try reader.read(at: start, count: Int(size - start))
        var trailer: Int?
        for i in stride(from: tail.count - 22, through: 0, by: -1) where tail[i] == 0x50 {
            if tail.zip32(i) == 0x0605_4B50, i + 22 + tail.zip16(i + 20) == tail.count {
                guard trailer == nil else { throw ListingError.malformed }
                trailer = i
            }
        }
        guard let end = trailer else { throw ListingError.malformed }
        let count = tail.zip16(end + 10)
        let length = tail.zip32(end + 12)
        let offset = tail.zip32(end + 16)
        guard tail.zip32(end + 4) == 0, tail.zip16(end + 8) == count else { throw ListingError.unsupported }
        guard count <= 4_096, length <= 2 * 1_024 * 1_024 else { throw ListingError.limit }
        guard offset + length == start + UInt64(end), count > 0 || offset == 0 else { throw ListingError.malformed }
        let directory = try reader.read(at: offset, count: Int(length))
        let members = try reader.members(in: directory, count: count, before: offset)
        try Task.checkCancellation()
        try MediaFileCopy.confirm(file, at: url, was: initial)
        return (members, reader.reads)
    }

    private final class DirectoryReader {
        let file: FileHandle
        private(set) var reads = 0
        private var window = Data()
        private var base: UInt64 = 0
        private var remainingReadAhead = 512 * 1_024

        init(file: FileHandle) { self.file = file }

        // Coalesce nearby headers into one bounded read. Sparse layouts cannot cause unlimited
        // read-ahead, and large media still skip straight to the next header without decoding.
        func localBytes(at offset: UInt64, count: Int, before end: UInt64, nearby: Bool) throws -> Data {
            guard offset + UInt64(count) <= end else { throw ListingError.malformed }
            if offset >= base, offset + UInt64(count) <= base + UInt64(window.count) {
                let i = Int(offset - base)
                return window.subdata(in: i..<(i + count))
            }
            guard nearby, remainingReadAhead > 0 else { return try read(at: offset, count: count) }
            let amount = Int(min(end - offset, UInt64(min(16 * 1_024, remainingReadAhead + count))))
            remainingReadAhead -= amount - count
            base = offset
            window = try read(at: offset, count: amount)
            return window.prefix(count)
        }

        func read(at offset: UInt64, count: Int) throws -> Data {
            try file.seek(toOffset: offset)
            var data = Data()
            while data.count < count {
                try Task.checkCancellation()
                reads += 1
                guard let chunk = try file.read(upToCount: count - data.count), !chunk.isEmpty else {
                    throw ListingError.malformed
                }
                data.append(chunk)
            }
            return data
        }

        func members(in data: Data, count: Int, before directory: UInt64) throws -> [Member] {
            var position = 0
            var members: [Member] = []
            var paths: [String: Bool] = [:]
            var extraBudget = 2 * 1_024 * 1_024
            var ranges: [Range<UInt64>] = []
            var total: UInt64 = 0
            for _ in 0..<count {
                try Task.checkCancellation()
                guard position + 46 <= data.count, data.zip32(position) == 0x0201_4B50 else { throw ListingError.malformed }
                let flags = data.zip16(position + 8)
                let method = data.zip16(position + 10)
                let packed = data.zip32(position + 20)
                let bytes = data.zip32(position + 24)
                let length = data.zip16(position + 28)
                let nameStart = position + 46
                let next = nameStart + length + data.zip16(position + 30) + data.zip16(position + 32)
                guard length <= 1_024, total + bytes <= maximumSize else { throw ListingError.limit }
                guard next <= data.count, method != 0 || packed == bytes else { throw ListingError.malformed }
                // Classic single-disk store/deflate. Only encoding, deflate level and descriptor flags.
                guard method == 0 || method == 8, flags & ~0x080E == 0, method == 8 || flags & 6 == 0,
                      data.zip16(position + 34) == 0,
                      bytes < maximumSize, packed < maximumSize else { throw ListingError.unsupported }
                let name = data[nameStart..<(nameStart + length)]
                let mode = data.zip16(position + 40) & 0xF000
                let member = try checkedMember(name, mode: mode, bytes: bytes)
                let key = member.path.lowercased() + "/"
                guard paths.updateValue(member.isDirectory, forKey: key) == nil else { throw ListingError.unsafePath }
                try checkExtras(data, at: nameStart + length, count: data.zip16(position + 30))

                // Check the local header as well: a safe-looking directory can hide a different name.
                let local = data.zip32(position + 42)
                guard local + 30 + UInt64(length) <= directory else { throw ListingError.malformed }
                let header = try localBytes(at: local, count: 30 + length, before: directory, nearby: packed < 4096)
                let extra = header.zip16(28)
                let last = local + UInt64(header.count + extra) + packed
                guard last <= directory, header.zip32(0) == 0x0403_4B50,
                      header.zip16(6) == flags, header.zip16(8) == method,
                      header.zip16(26) == length, header.dropFirst(30) == name else { throw ListingError.malformed }
                if extra > 0 {
                    guard extra <= extraBudget else { throw ListingError.limit }
                    extraBudget -= extra
                    let block = try localBytes(at: local + UInt64(header.count), count: extra,
                                               before: directory, nearby: false)
                    try checkExtras(block, at: 0, count: extra)
                }
                let fields = data[(position + 16)..<(position + 28)]
                if flags & 8 == 0 {
                    guard header[14..<26] == fields else { throw ListingError.malformed }
                    ranges.append(local..<last)
                } else {
                    // With streaming writers the CRC and sizes are in a trailing descriptor.
                    guard last + 12 <= directory, header[14..<26].allSatisfy({ $0 == 0 }) || header[14..<26] == fields
                    else { throw ListingError.malformed }
                    let descriptor = try localBytes(at: last, count: Int(min(directory - last, 16)),
                                                    before: directory, nearby: true)
                    if descriptor.prefix(12) == fields {
                        ranges.append(local..<(last + 12))
                    } else {
                        guard descriptor.count == 16, descriptor.zip32(0) == 0x0807_4B50,
                              descriptor.dropFirst(4) == fields else { throw ListingError.malformed }
                        ranges.append(local..<(last + 16))
                    }
                }
                total += bytes
                members.append(member)
                position = next
            }
            guard position == data.count else { throw ListingError.malformed }
            // Sorting with a trailing slash puts a file immediately before its first descendant.
            let ordered = paths.keys.sorted()
            for (parent, child) in zip(ordered, ordered.dropFirst()) where paths[parent] == false && child.hasPrefix(parent) {
                throw ListingError.unsafePath
            }
            var boundary: UInt64 = 0
            for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                guard range.lowerBound >= boundary else { throw ListingError.malformed }
                boundary = range.upperBound
            }
            return members
        }

        // An alternate Unicode path or a ZIP64 size/offset can disagree with the displayed fields.
        private func checkExtras(_ data: Data, at start: Int, count: Int) throws {
            var i = start
            let end = start + count
            while i < end {
                guard i + 4 <= end else { throw ListingError.malformed }
                let tag = data.zip16(i)
                guard tag != 0x7075, tag != 0x0001 else { throw ListingError.unsupported }
                i += 4 + data.zip16(i + 2)
                guard i <= end else { throw ListingError.malformed }
            }
        }

        private func checkedMember(_ name: Data, mode: Int, bytes: UInt64) throws -> Member {
            guard let text = String(data: name, encoding: .utf8) else { throw ListingError.unsupported }
            let folder = text.hasSuffix("/")
            let path = folder ? String(text.dropLast()) : text
            guard mode == 0 || mode == (folder ? 0x4000 : 0x8000), !folder || bytes == 0 else {
                throw ListingError.unsafePath
            }
            // In an ASCII path each slash is one Character. Reuse the writer's checks directly.
            if path.utf8.allSatisfy({ $0 < 128 }) {
                guard ZipArchive.isValidName(path), !path.contains(":") else { throw ListingError.unsafePath }
                guard path.utf8.lazy.filter({ $0 == 47 }).count < 64 else { throw ListingError.limit }
                return Member(path: path, isDirectory: folder, bytes: bytes)
            }
            // Split on the slash scalar. A combining mark after a slash must not hide a ".." part
            // by turning the separator into a multi-scalar Character.
            let parts = path.unicodeScalars.split(separator: "/", maxSplits: 64, omittingEmptySubsequences: false)
            guard parts.count <= 64 else { throw ListingError.limit }
            guard !path.isEmpty, parts.allSatisfy({ ZipArchive.isValidName(String($0)) }),
                  !path.unicodeScalars.contains(where: { $0 == ":" || $0 == "\\" }),
                  path.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
                throw ListingError.unsafePath
            }
            return Member(path: path, isDirectory: folder, bytes: bytes)
        }
    }
}

// Callers check each complete fixed-size record before reading its fields.
private extension Data {
    func zip16(_ i: Int) -> Int { Int(self[i]) | (Int(self[i + 1]) << 8) }
    func zip32(_ i: Int) -> UInt64 { UInt64(zip16(i)) | (UInt64(zip16(i + 2)) << 16) }
}
