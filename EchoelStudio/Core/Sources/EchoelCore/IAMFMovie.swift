import Foundation

/// Local, nonfragmented MP4. Only accepts the current EchoelEngine FOA/LPCM layout
/// and a normalized video-only AVC file. No codecs, rendering or network on this path.
public enum IAMFMovie {
    public enum Failure: String, Error, LocalizedError {
        case local = "Use regular local input files and a new .mp4 output."
        case size = "The movie exceeds the supported sample or metadata limits."
        case audio = "Expected an intact EchoelStudio Simple FOA IAMF stream, 48 kHz, 24-bit PCM."
        case trim = "Trimmed IAMF needs an edit list. Render complete 960-sample units for this preset."
        case video = "Expected one intact H.264 video track with a 48 kHz timeline and no trimming."
        case timing = "Check duration, zero start and constant presentation spacing in whole 48 kHz ticks."
        public var errorDescription: String? { rawValue }
    }

    private static let rate = 48_000, frame = 960, strideIA = 4 * (3 + 960 * 3)

    /// Pure planning only. Use BEFORE rendering, explicitly extending picture and audio to the
    /// same boundary. Never strip a trim flag or discard an audible tail from an existing file.
    public static func plan(audioSamples: Int, pictureFrames: Int, fps: Int) throws
        -> (audioSamples: Int, pictureFrames: Int) {
        guard (1...2_000_000_000).contains(audioSamples), (1...1_000_000).contains(pictureFrames),
              [24, 25, 30, 48, 50, 60].contains(fps) else { throw Failure.timing }
        let step = rate / fps
        var a = frame, b = step
        while b != 0 { (a, b) = (b, a % b) }
        let period = frame / a * step
        let end = max(audioSamples, pictureFrames * step)
        let count = ((end + period - 1) / period) * period
        guard count / step <= 1_000_000 else { throw Failure.size }
        return (count, count / step)
    }

    private static func u16(_ i: Int) -> Data { Data([UInt8(truncatingIfNeeded: i >> 8), UInt8(truncatingIfNeeded: i)]) }
    private static func u32(_ i: Int) -> Data { u16(i >> 16) + u16(i) }
    private static func text(_ s: String) -> Data { Data(s.utf8) }
    private static func box(_ type: String, _ d: Data) -> Data { u32(8 + d.count) + text(type) + d }
    private static func full(_ type: String, _ d: Data) -> Data { box(type, u32(0) + d) }
    private static func leb(_ i: Int) -> Data {
        var n = i, data = Data()
        repeat {
            let b = UInt8(n & 127)
            n >>= 7
            data.append(n > 0 ? b | 128 : b)
        } while n > 0
        return data
    }
    private static func number(_ d: Data, _ i: Int) throws -> Int {
        guard let value = Int(exactly: try uint(d, i, 4)) else { throw Failure.size }
        return value
    }

    private static func uint(_ d: Data, _ pos: Int, _ width: Int) throws -> UInt64 {
        guard pos >= 0, pos <= d.count - width else { throw Failure.video }
        return d[pos..<(pos + width)].reduce(0) { ($0 << 8) | UInt64($1) }
    }

    private static func u64(_ i: UInt64) -> Data {
        var big = i.bigEndian
        return withUnsafeBytes(of: &big) { Data($0) }
    }

    /// Keep only sample tables and a single compressed picture or audio unit in memory.
    /// No whole-file mapping, including for large exports and short reads.
    private final class Input {
        let handle: FileHandle
        let size: UInt64
        private var position: UInt64 = 0

        init(_ url: URL) throws {
            let info = try url.resourceValues(forKeys: [.isRegularFileKey])
            guard info.isRegularFile == true else { throw Failure.local }
            let file = try FileHandle(forReadingFrom: url)
            do {
                size = try file.seekToEnd()
                try file.seek(toOffset: 0)
                guard size > 0 else { throw Failure.local }
                handle = file
            } catch {
                try? file.close()
                throw error
            }
        }

        deinit { try? handle.close() }

        func read(at offset: UInt64, count: Int) throws -> Data {
            guard count > 0, count <= 32 * 1024 * 1024, offset <= size,
                  UInt64(count) <= size - offset else { throw Failure.size }
            if position != offset { try handle.seek(toOffset: offset) }
            guard var data = try handle.read(upToCount: count), !data.isEmpty else { throw Failure.local }
            while data.count < count {
                guard let block = try handle.read(upToCount: count - data.count), !block.isEmpty else {
                    throw Failure.local
                }
                data.append(block)
            }
            position = offset + UInt64(count)
            return data
        }
    }

    /// This is deliberately an adapter to IAMFExport.header, not a general IAMF parser.
    /// Require the declared mapping and gains. Preserve both labels and measured Q8 values.
    private static func audioConfig(_ d: Data) throws -> Data {
        let config: [UInt8] = [
            248, 6, 105, 97, 109, 102, 0, 0, 0, 15, 0, 105, 112, 99, 109, 192, 7, 0, 0, 1, 24, 0, 0, 187, 128,
            8, 16, 0, 32, 0, 4, 0, 1, 2, 3, 0, 0, 4, 4, 0, 1, 2, 3, 16
        ]
        guard d.count > 85, d.starts(with: config) else { throw Failure.audio }
        var i = config.count
        let first = Int(d[i])
        i += 1
        var length = first & 127
        if first >= 128 {
            guard d[i] == 1 || d[i] == 2 else { throw Failure.audio }
            length += Int(d[i]) << 7
            i += 1
        }
        let end = i + length
        guard length >= 35, end < d.count else { throw Failure.audio }
        func expect(_ pattern: [UInt8]) throws {
            guard i + pattern.count <= end, d[i..<(i + pattern.count)].elementsEqual(pattern) else { throw Failure.audio }
            i += pattern.count
        }
        func label() throws -> Data {
            guard let stop = d[i..<end].firstIndex(of: 0), (1...102).contains(stop - i),
                  String(data: d[i..<stop], encoding: .utf8) != nil else { throw Failure.audio }
            defer { i = stop + 1 }
            return Data(d[i..<stop])
        }
        try expect([0, 1, 101, 110, 0])
        let name = try label()
        try expect([1, 1, 0])
        guard try label() == name else { throw Failure.audio }
        try expect([0, 0, 101, 128, 247, 2, 128, 0, 0, 100, 128, 247, 2, 128, 0, 0, 1, 128, 0])
        guard i + 4 == end else { throw Failure.audio }
        return Data(d.prefix(end))
    }

    private static func audioUnits(_ input: Input, _ config: Data) throws -> Int {
        let body = input.size - UInt64(config.count)
        let count = body / UInt64(strideIA)
        if body % UInt64(strideIA) != 0 {
            // End trimming adds LEB128 bytes to each plane of the final unit.
            let start = UInt64(config.count) + (count > 0 ? count - 1 : 0) * UInt64(strideIA)
            let first = try input.read(at: start, count: 1)
            if first[0] & 2 != 0 { throw Failure.trim }
            throw Failure.audio
        }
        guard count > 0, count <= UInt64(2_000_000_000 / frame) else { throw Failure.size }
        return Int(count)
    }

    private static func checkUnit(_ data: Data) throws {
        for plane in 0..<4 {
            let i = plane * (strideIA / 4)
            if data[i] & 2 != 0 { throw Failure.trim }
            guard data[i] == UInt8((6 + plane) << 3), data[i + 1] == 192,
                  data[i + 2] == 22 else { throw Failure.audio }
        }
    }

    /// Parse top-level sizes separately. The media payload may have a 64-bit length,
    /// start before moov, span several mdat boxes or contain alignment padding.
    private static func container(_ input: Input) throws -> (Boxes, [Range<UInt64>]) {
        var offset: UInt64 = 0
        var movie: Boxes?, media: [Range<UInt64>] = []
        var count = 0
        while offset < input.size {
            let remaining = input.size - offset
            guard remaining >= 8, count < 1024 else { throw Failure.video }
            let header = try input.read(at: offset, count: 8)
            let key = String(decoding: header[4..<8], as: UTF8.self)
            var size = try uint(header, 0, 4)
            var head: UInt64 = 8
            if size == 1 {
                guard remaining >= 16 else { throw Failure.video }
                size = try uint(input.read(at: offset + 8, count: 8), 0, 8)
                head = 16
            } else if size == 0, key == "mdat" {
                size = remaining
            }
            guard size >= head, size <= remaining else { throw Failure.video }
            let span = (offset + head)..<(offset + size)
            switch key {
            case "moov":
                guard movie == nil, !span.isEmpty, size - head <= 32 * 1024 * 1024 else { throw Failure.video }
                let data = try input.read(at: span.lowerBound, count: Int(size - head))
                movie = try Boxes(data, 0..<data.count)
            case "mdat":
                if !span.isEmpty { media.append(span) }
            case "ftyp", "free", "wide", "skip", "uuid":
                break
            default:
                throw Failure.video
            }
            offset += size
            count += 1
        }
        guard let movie, !media.isEmpty, movie.entries["mvex"] == nil else { throw Failure.video }
        return (movie, media)
    }

    private struct Boxes {
        let data: Data
        let entries: [String: Range<Int>]
        init(_ data: Data, _ range: Range<Int>, allowTerminator: Bool = false) throws {
            var i = range.lowerBound, table = [String: Range<Int>]()
            guard i >= 0, range.upperBound <= data.count else { throw Failure.video }
            while i < range.upperBound {
                // Some QuickTime image descriptions end in a zero extension word.
                if allowTerminator, range.upperBound - i == 4, try number(data, i) == 0 { break }
                guard range.upperBound - i >= 8 else { throw Failure.video }
                let n = try number(data, i)
                guard n >= 8, n <= range.upperBound - i, table.count < 64 else { throw Failure.video }
                let key = String(decoding: data[(i + 4)..<(i + 8)], as: UTF8.self)
                if key == "free" || key == "wide" || key == "skip" {
                    i += n
                    continue
                }
                guard table[key] == nil else { throw Failure.video }
                table[key] = i..<(i + n)
                i += n
            }
            self.data = data
            self.entries = table
        }
        func range(_ key: String) throws -> Range<Int> {
            guard let r = entries[key] else { throw Failure.video }
            return r
        }
        func children(_ key: String) throws -> Boxes {
            let r = try range(key)
            return try Boxes(data, (r.lowerBound + 8)..<r.upperBound)
        }
        func get(_ key: String) throws -> Data {
            let r = try range(key)
            guard r.count <= 16_777_216 else { throw Failure.size }
            return data.subdata(in: r)
        }
    }

    /// Accept v0/v1 headers from AVAssetWriter. An edit is removable only when it
    /// maps exactly the full track at unit rate starting at media time zero.
    private static func headers(_ movie: Boxes, _ track: Boxes, _ mdia: Boxes, _ duration: Int) throws
        -> (Data, Data, Data) {
        var mv = try movie.get("mvhd"), tk = try track.get("tkhd")
        let md = try mdia.get("mdhd"), handler = try mdia.get("hdlr")
        func version(_ box: Data, size: Int) throws -> Int {
            guard box.count >= size, box[8] <= 1, box.count == size + Int(box[8]) * 12 else { throw Failure.video }
            return Int(box[8])
        }
        let vm = try version(mv, size: 108), vt = try version(tk, size: 92), vd = try version(md, size: 32)
        let m = 20 + 8 * vm, t = 20 + 8 * vt, d = 20 + 8 * vd
        guard try number(md, d) == rate, try number(tk, t) == 1,
              handler.count >= 32, handler[16..<20] == text("vide") else { throw Failure.video }
        let scale = try number(mv, m)
        guard scale == 600 || scale == rate else { throw Failure.timing }
        let scaled = UInt64(duration) * UInt64(scale)
        let ticks = scaled / UInt64(rate)
        guard scaled % UInt64(rate) == 0, try uint(md, d + 4, 4 + 4 * vd) == UInt64(duration),
              try uint(mv, m + 4, 4 + 4 * vm) == ticks, try uint(tk, t + 8, 4 + 4 * vt) == ticks else {
            throw Failure.timing
        }
        if track.entries["edts"] != nil {
            let edits = try track.children("edts")
            let list = try edits.get("elst")
            guard edits.entries.count == 1, list.count >= 28, list[8] <= 1,
                  list.count == 28 + Int(list[8]) * 8, try uint(list, 9, 3) == 0,
                  try number(list, 12) == 1 else { throw Failure.timing }
            let width = 4 + Int(list[8]) * 4
            guard try uint(list, 16, width) == ticks, try uint(list, 16 + width, width) == 0,
                  try number(list, 16 + width * 2) == 65536 else { throw Failure.timing }
        }
        // Normalize only the outer clock. Keep all media DTS, PTS and timing tables intact.
        mv.replaceSubrange(m..<(m + 4), with: u32(rate))
        mv.replaceSubrange((m + 4)..<(m + 8 + 4 * vm), with: vm == 0 ? u32(duration) : u64(UInt64(duration)))
        mv.replaceSubrange((mv.count - 4)..<mv.count, with: u32(3))
        tk.replaceSubrange((t + 8)..<(t + 12 + 4 * vt), with: vt == 0 ? u32(duration) : u64(UInt64(duration)))
        return (mv, tk, md + handler)
    }

    private static func checkDescription(_ desc: Data, _ minf: Boxes) throws {
        let ref = try minf.children("dinf").get("dref")
        guard ref.count == 28, try number(ref, 12) == 1, try number(ref, 16) == 12,
              ref[20..<24] == text("url ") || ref[20..<24] == text("alis"),
              try number(ref, 24) == 1, desc.count >= 110, try number(desc, 12) == 1,
              try number(desc, 16) == desc.count - 16, desc[20..<24] == text("avc1"),
              desc[30..<32] == u16(1), desc[48..<50] != u16(0), desc[50..<52] != u16(0) else {
            throw Failure.video
        }
        let avc = try Boxes(desc, 102..<desc.count, allowTerminator: true).get("avcC")
        guard avc.count >= 15, avc[8] == 1, avc[12] & 3 == 3 else { throw Failure.video }
        var cursor = 14
        func sets(_ count: Int, type: UInt8) throws {
            guard count > 0 else { throw Failure.video }
            for _ in 0..<count {
                let length = Int(try uint(avc, cursor, 2))
                cursor += 2
                guard length >= 2, length <= avc.count - cursor, avc[cursor] & 31 == type else { throw Failure.video }
                cursor += length
            }
        }
        try sets(Int(avc[13] & 31), type: 7)
        guard cursor < avc.count else { throw Failure.video }
        let count = Int(avc[cursor])
        cursor += 1
        try sets(count, type: 8)
    }

    /// Check length-prefixed NAL boundaries, not the contents of compressed pictures.
    private static func checkAVC(_ data: Data, first: Bool) throws {
        var i = 0, found = false
        while i < data.count {
            let size = try number(data, i)
            i += 4
            guard size > 0, size <= data.count - i, data[i] & 128 == 0 else { throw Failure.video }
            let type = data[i] & 31
            if type == 5 || (!first && type == 1) { found = true }
            i += size
        }
        guard found else { throw Failure.video }
    }

    private struct Sample {
        let offset: UInt64
        let size: Int
    }

    private static func samples(_ st: Boxes, sizes: Data, count n: Int, media: [Range<UInt64>]) throws -> [Sample] {
        let fixed = try number(sizes, 12)
        guard sizes.count == 20 + (fixed == 0 ? 4 * n : 0), try number(sizes, 16) == n,
              st.entries["stz2"] == nil, (st.entries["co64"] == nil) != (st.entries["stco"] == nil) else {
            throw Failure.video
        }
        let width = st.entries["co64"] == nil ? 4 : 8
        let offsets = try st.get(width == 4 ? "stco" : "co64"), chunks = try st.get("stsc")
        let runs = try number(chunks, 12), entries = try number(offsets, 12)
        guard (1...n).contains(entries), (1...entries).contains(runs),
              offsets.count == 16 + width * entries, chunks.count == 16 + 12 * runs,
              try number(chunks, 16) == 1 else { throw Failure.video }
        var result: [Sample] = []
        result.reserveCapacity(n)
        var lower: UInt64 = 0, range = 0
        for run in 0..<runs {
            let i = 16 + 12 * run, start = try number(chunks, i), count = try number(chunks, i + 4)
            let end = run + 1 == runs ? entries + 1 : try number(chunks, i + 12)
            guard start < end, end <= entries + 1, count > 0, try number(chunks, i + 8) == 1 else {
                throw Failure.video
            }
            for chunk in start..<end {
                try Task.checkCancellation()
                var pos = try uint(offsets, 16 + width * (chunk - 1), width)
                while range < media.count, media[range].upperBound <= pos { range += 1 }
                guard pos >= lower, range < media.count, media[range].contains(pos),
                      count <= n - result.count else { throw Failure.video }
                for _ in 0..<count {
                    let bytes = fixed != 0 ? fixed : try number(sizes, 20 + 4 * result.count)
                    guard (1...32 * 1024 * 1024).contains(bytes),
                          UInt64(bytes) <= media[range].upperBound - pos else { throw Failure.video }
                    result.append(Sample(offset: pos, size: bytes))
                    pos += UInt64(bytes)
                }
                lower = pos
            }
        }
        guard result.count == n else { throw Failure.video }
        return result
    }

    private struct Picture {
        let frames: [Sample], delta: Int, head: Data, media: Data, tables: Data, mvhd: Data
        init(_ source: Input, duration: Int) throws {
            let (movie, ranges) = try container(source)
            let track = try movie.children("trak"), mdia = try track.children("mdia")
            let minf = try mdia.children("minf"), st = try minf.children("stbl")
            guard track.entries["elst"] == nil else { throw Failure.video }
            (mvhd, head, media) = try headers(movie, track, mdia, duration)
            let desc = try st.get("stsd"), times = try st.get("stts"), sz = try st.get("stsz")
            try checkDescription(desc, minf)
            let runCount = try number(times, 12), interval = try number(times, 20)
            guard (1...1_000_000).contains(runCount), times.count == 16 + 8 * runCount,
                  [800, 960, 1000, 1600, 1920, 2000].contains(interval), duration % interval == 0 else {
                throw Failure.timing
            }
            let n = duration / interval
            guard (1...1_000_000).contains(n) else { throw Failure.size }
            var remaining = n
            for index in 0..<runCount {
                let count = try number(times, 16 + 8 * index)
                guard count > 0, count <= remaining, try number(times, 20 + 8 * index) == interval else {
                    throw Failure.timing
                }
                remaining -= count
            }
            guard remaining == 0 else { throw Failure.timing }
            frames = try samples(st, sizes: sz, count: n, media: ranges)
            delta = interval
            var extra = Data()
            if st.entries["stss"] != nil {
                let ss = try st.get("stss")
                let count = try number(ss, 12)
                guard count > 0, count <= n, ss.count == 16 + 4 * count, try number(ss, 16) == 1 else { throw Failure.video }
                var last = 0
                for j in 0..<count {
                    let k = try number(ss, 16 + 4 * j)
                    guard last < k, k <= n else { throw Failure.video }
                    last = k
                }
                extra += ss
            }
            var earliest = 0, latest = 0
            if st.entries["ctts"] != nil {
                let ct = try st.get("ctts"), runs = try number(ct, 12)
                guard ct[8] <= 1, runs > 0, runs <= n, ct.count == 16 + 8 * runs else { throw Failure.video }
                var seen = [Bool](repeating: false, count: n), j = 0
                for r in 0..<runs {
                    let count = try number(ct, 16 + r * 8), bits = try number(ct, 20 + r * 8)
                    let diff = ct[8] == 1 ? Int(Int32(truncatingIfNeeded: bits)) : bits
                    guard count > 0, count <= n - j, diff % interval == 0 else { throw Failure.timing }
                    earliest = min(earliest, diff)
                    latest = max(latest, diff)
                    for _ in 0..<count {
                        let k = j + diff / interval
                        guard (0..<n).contains(k), !seen[k] else { throw Failure.timing }
                        seen[k] = true
                        j += 1
                    }
                }
                guard j == n else { throw Failure.timing }
                extra += ct
            }
            if st.entries["cslg"] != nil {
                // The Apple writer may explicitly describe an unshifted composition timeline.
                let shift = try st.get("cslg")
                guard shift.count >= 32, shift[8] <= 1, try uint(shift, 9, 3) == 0 else { throw Failure.video }
                let width = shift[8] == 0 ? 4 : 8
                func signed(_ i: Int) throws -> Int64 {
                    let bits = try uint(shift, 12 + i * width, width)
                    return width == 4 ? Int64(Int32(truncatingIfNeeded: bits)) : Int64(bitPattern: bits)
                }
                guard shift.count == 12 + 5 * width, try signed(0) == 0,
                      try signed(1) == Int64(earliest), try signed(2) == Int64(latest), try signed(3) == 0,
                      try uint(shift, 12 + 4 * width, width) == UInt64(duration) else { throw Failure.timing }
                extra += shift
            }
            if st.entries["sdtp"] != nil {
                let dependencies = try st.get("sdtp")
                guard dependencies.count == 12 + n else { throw Failure.video }
                extra += dependencies
            }
            tables = desc + times + extra + sz
        }
    }

    private static let localRef = box("dinf", full("dref", u32(1) + box("url ", u32(1))))
    private static let onePerChunk = full("stsc", u32(1) + u32(1) + u32(1) + u32(1))

    private static func offsets(_ chunks: [UInt64], _ base: UInt64, wide: Bool) -> Data {
        var bytes = u32(chunks.count)
        bytes.reserveCapacity(4 + (wide ? 8 : 4) * chunks.count)
        for offset in chunks {
            var value = (base + offset).bigEndian
            withUnsafeBytes(of: &value) { bytes.append(contentsOf: $0.suffix(wide ? 8 : 4)) }
        }
        return full(wide ? "co64" : "stco", bytes)
    }

    private static func videoTrack(_ p: Picture, _ positions: Data) -> Data {
        let stbl = box("stbl", p.tables + onePerChunk + positions)
        let minf = box("minf", box("vmhd", u32(1) + Data(count: 8)) + localRef + stbl)
        return box("trak", p.head + box("mdia", p.media + minf))
    }
    private static func sceneTrack(_ config: Data, _ n: Int, _ positions: Data) -> Data {
        let duration = u32(frame * n)
        var tk = u32(3) + Data(count: 8) + u32(2) + u32(0) + duration
        tk += Data(count: 12) + u16(256) + u16(0)
        for x in [65536, 0, 0, 0, 65536, 0, 0, 0, 0x40000000] { tk += u32(x) }
        tk += Data(count: 8)
        let md = full("mdhd", Data(count: 8) + u32(rate) + duration + u16(0x55c4) + u16(0))
        let handler = full("hdlr", u32(0) + text("soun") + Data(count: 12) + text("Echoel IAMF\0"))
        // AOM IAMF §6.2: zero channelcount and samplerate. The codec OBU describes both.
        let entry = Data(count: 6) + u16(1) + Data(count: 10) + u16(16) + Data(count: 8)
        let iacb = box("iacb", Data([1]) + leb(config.count) + config)
        var tables = full("stsd", u32(1) + box("iamf", entry + iacb))
        tables += full("stts", u32(1) + u32(n) + u32(frame))
        tables += onePerChunk + full("stsz", u32(strideIA) + u32(n)) + positions
        let minf = box("minf", full("smhd", u32(0)) + localRef + box("stbl", tables))
        return box("trak", box("tkhd", tk) + box("mdia", md + handler + minf))
    }

    /// Synchronous, for an offline queue only. Neither input may change during export.
    /// No replacement, implicit trimming, padding, transcoding, normalization or AAC track.
    public static func write(picture: URL, iamf: URL, to output: URL) throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        guard [picture, iamf, output].allSatisfy({ $0.isFileURL && ($0.host ?? "").isEmpty }),
              output.pathExtension.lowercased() == "mp4", !fm.fileExists(atPath: output.path) else {
            throw Failure.local
        }
        let audio = try Input(iamf)
        let config = try audioConfig(audio.read(at: 0, count: Int(min(audio.size, 512))))
        let n = try audioUnits(audio, config)
        let video = try Input(picture), p = try Picture(video, duration: frame * n)
        let ftyp = box("ftyp", text("iso6") + u32(0) + text("iso6isomavc1iamf"))
        // Interleave on decode time. Each chunk holds one video sample or one IA temporal unit.
        var v: [UInt64] = [], a: [UInt64] = [], bytes: UInt64 = 0
        v.reserveCapacity(p.frames.count)
        a.reserveCapacity(n)
        while v.count < p.frames.count || a.count < n {
            if v.count < p.frames.count && (a.count == n || v.count * p.delta <= a.count * frame) {
                let size = p.frames[v.count].size
                v.append(bytes)
                bytes += UInt64(size)
            } else {
                a.append(bytes)
                bytes += UInt64(strideIA)
            }
        }
        try Task.checkCancellation()
        let fixed = 8 + p.mvhd.count + videoTrack(p, Data()).count + sceneTrack(config, n, Data()).count + 32
        let narrowBase = ftyp.count + fixed + 4 * (v.count + a.count) + 8
        let wide = bytes + UInt64(narrowBase) > UInt64(UInt32.max)
        let moovSize = fixed + (wide ? 8 : 4) * (v.count + a.count)
        let base = UInt64(ftyp.count + moovSize + (wide ? 16 : 8))
        let image = videoTrack(p, offsets(v, base, wide: wide))
        let sound = sceneTrack(config, n, offsets(a, base, wide: wide))
        let movie = box("moov", p.mvhd + image + sound)
        guard movie.count == moovSize else { throw Failure.size }
        let mdat = wide ? u32(1) + text("mdat") + u64(bytes + 16) : u32(Int(truncatingIfNeeded: bytes + 8)) + text("mdat")
        let work = output.deletingLastPathComponent().appendingPathComponent(".iamf-" + UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: work) }
        let temp = work.appendingPathComponent("candidate.mp4")
        try (ftyp + movie + mdat).write(to: temp, options: .withoutOverwriting)
        let out = try FileHandle(forWritingTo: temp)
        defer { try? out.close() }
        _ = try out.seekToEnd()
        var i = 0, j = 0
        while i < v.count || j < n {
            try Task.checkCancellation()
            if i < v.count && (j == n || v[i] < a[j]) {
                let sample = p.frames[i]
                let data = try video.read(at: sample.offset, count: sample.size)
                try checkAVC(data, first: i == 0)
                try out.write(contentsOf: data)
                i += 1
            } else {
                let pos = UInt64(config.count) + UInt64(j) * UInt64(strideIA)
                let unit = try audio.read(at: pos, count: strideIA)
                try checkUnit(unit)
                try out.write(contentsOf: unit)
                j += 1
            }
        }
        guard try out.offset() == base + bytes else { throw Failure.size }
        try out.close()
        try Task.checkCancellation()
        // Same-volume hard link fails atomically on collision, including a dangling symlink.
        try fm.linkItem(at: temp, to: output)
    }
}
