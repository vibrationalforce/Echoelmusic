import Foundation

/// Marks Studio's newly encoded, non-fragmented MP4 as a monoscopic, full-sphere
/// equirectangular movie (Google Spherical Video V2). Media chunks do not move.
public enum SphericalVideoMetadata {
    public enum MovieError: LocalizedError {
        case unsupportedLayout
        public var errorDescription: String? {
            "The exported movie does not contain a supported full-width 2:1 video track."
        }
    }

    private static func uint(_ bytes: Data, at offset: Int, count: Int) -> UInt64 {
        bytes[offset..<(offset + count)].reduce(0) { ($0 << 8) | UInt64($1) }
    }

    private static func box(_ type: String, _ content: Data) -> Data {
        var size = UInt32(content.count + 8).bigEndian
        return withUnsafeBytes(of: &size) { Data($0) } + Data(type.utf8) + content
    }

    // Each full-box payload begins with zero version and flags. Zero projection bounds
    // cover the full sphere; the initial view faces the centre of the authored image.
    private static let projection: Data = {
        let header = box("svhd", Data(repeating: 0, count: 4) + Data("Echoelmusic\0".utf8))
        let pose = box("prhd", Data(repeating: 0, count: 16))
        let sphere = box("equi", Data(repeating: 0, count: 20))
        return box("st3d", Data(repeating: 0, count: 5)) + box("sv3d", header + box("proj", pose + sphere))
    }()

    /// Rebuild only the movie header's sample-description path. Other box payloads are
    /// copied verbatim, including audio descriptions, timing tables and chunk offsets.
    private static func rebuild(_ data: Data, depth: Int, marked: inout Int) throws -> Data {
        let path = ["trak", "mdia", "minf", "stbl", "stsd"]
        var offset = 0
        var result = Data()
        while offset < data.count {
            guard data.count - offset >= 8 else { throw MovieError.unsupportedLayout }
            guard let size = Int(exactly: uint(data, at: offset, count: 4)),
                  size >= 8, size <= data.count - offset else { throw MovieError.unsupportedLayout }
            let end = offset + size
            let type = String(decoding: data[(offset + 4)..<(offset + 8)], as: UTF8.self)
            let start = offset + 8
            if depth < path.count, type == path[depth] {
                let prefix = type == "stsd" ? 8 : 0
                guard end - start >= prefix else { throw MovieError.unsupportedLayout }
                let children = try rebuild(data.subdata(in: (start + prefix)..<end), depth: depth + 1, marked: &marked)
                result += box(type, data.subdata(in: start..<(start + prefix)) + children)
            } else if depth == path.count, ["avc1", "avc3", "hvc1", "hev1"].contains(type) {
                guard end - start >= 78 else { throw MovieError.unsupportedLayout }
                let width = uint(data, at: start + 24, count: 2), height = uint(data, at: start + 26, count: 2)
                guard height > 0, width == height * 2 else { throw MovieError.unsupportedLayout }
                var child = start + 78
                var sample = data.subdata(in: start..<child)
                while child < end {
                    guard end - child >= 8 else { throw MovieError.unsupportedLayout }
                    guard let length = Int(exactly: uint(data, at: child, count: 4)),
                          length >= 8, length <= end - child else { throw MovieError.unsupportedLayout }
                    let name = String(decoding: data[(child + 4)..<(child + 8)], as: UTF8.self)
                    if name != "st3d", name != "sv3d" { sample += data[child..<(child + length)] }
                    child += length
                }
                result += box(type, sample + projection)
                marked += 1
            } else {
                result += data[offset..<end]
            }
            offset = end
        }
        return result
    }

    /// Call only on the newly created export before offering the file for sharing.
    /// Video/audio payloads are skipped by seeking, including 64-bit media-data boxes.
    public static func markNewExport(at url: URL) throws {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        let length = try file.seekToEnd()
        var offset: UInt64 = 0
        var movie: (offset: UInt64, end: UInt64, content: Data)?
        while offset < length {
            try file.seek(toOffset: offset)
            guard let header = try file.read(upToCount: 8), header.count == 8 else { throw MovieError.unsupportedLayout }
            let type = String(decoding: header[4..<8], as: UTF8.self)
            var size = uint(header, at: 0, count: 4)
            var headerSize: UInt64 = 8
            if size == 1 {
                guard let extra = try file.read(upToCount: 8), extra.count == 8 else { throw MovieError.unsupportedLayout }
                size = uint(extra, at: 0, count: 8)
                headerSize = 16
            } else if size == 0 {
                // A trailing size-to-EOF media box cannot be followed with another movie header.
                guard type == "moov" else { throw MovieError.unsupportedLayout }
                size = length - offset
            }
            guard size >= headerSize, size <= length - offset, type != "moof" else { throw MovieError.unsupportedLayout }
            if type == "moov" {
                guard movie == nil, size <= 64 * 1024 * 1024,
                      let payload = try file.read(upToCount: Int(size - headerSize)), payload.count == Int(size - headerSize)
                else { throw MovieError.unsupportedLayout }
                movie = (offset, offset + size, payload)
            }
            offset += size
        }
        guard let movie else { throw MovieError.unsupportedLayout }
        var marked = 0
        let replacement = try box("moov", rebuild(movie.content, depth: 0, marked: &marked))
        guard marked > 0 else { throw MovieError.unsupportedLayout }
        if movie.end == length {
            try file.seek(toOffset: movie.offset)
            try file.write(contentsOf: replacement)
            try file.truncate(atOffset: movie.offset + UInt64(replacement.count))
        } else {
            try file.seek(toOffset: length)
            try file.write(contentsOf: replacement)
            try file.seek(toOffset: movie.offset + 4)
            try file.write(contentsOf: Data("free".utf8))
        }
    }
}
