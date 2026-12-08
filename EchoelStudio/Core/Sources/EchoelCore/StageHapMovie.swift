import Foundation

/// A local opaque Hap1 movie. One caller supplies successive top-down BGRA frames in presentation order.
public final class StageHapMovie {
    public enum Failure: LocalizedError {
        case format, time, file, empty
        public var errorDescription: String? {
            switch self {
            case .format: "Hap RGB needs BGRA frames with dimensions divisible by four, up to Full HD."
            case .time: "The frame timestamps cannot be represented in this movie."
            case .file: "Choose a new local QuickTime movie."
            case .empty: "The source contained no video frames."
            }
        }
    }

    private let width: Int, height: Int, timescale: UInt32, packetSize: Int
    private let target: URL, temporary: URL
    private var output: FileHandle?
    private var starts: [UInt32] = []
    private static let prefix = box("ftyp", text("qt  ") + u32(0) + text("qt  "))
    private static let matrix = [0x10000,0,0,0,0x10000,0,0,0,0x40000000].reduce(into: Data()) { $0 += u32($1) }

    public init(width: Int, height: Int, timescale: Int32, to target: URL) throws {
        guard (4...1920).contains(width), (4...1920).contains(height), width*height <= 1920*1080,
              width.isMultiple(of: 4), height.isMultiple(of: 4) else { throw Failure.format }
        guard timescale > 0 else { throw Failure.time }
        guard target.isFileURL, target.pathExtension.lowercased() == "mov" else { throw Failure.file }
        self.width = width
        self.height = height
        self.timescale = UInt32(timescale)
        self.target = target
        packetSize = width*height/2 + 4
        temporary = target.deletingLastPathComponent().appendingPathComponent(".hap-" + UUID().uuidString + ".mov")
        do {
            // Reserve a 64-bit mdat because a multiminute RGB delivery may exceed 4 GiB.
            try (Self.prefix + Self.u32(1) + Self.text("mdat") + Data(count: 8)).write(to: temporary, options: .withoutOverwriting)
            output = try FileHandle(forUpdating: temporary)
            _ = try output?.seekToEnd()
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    deinit { cancel() }
    public func cancel() {
        try? output?.close()
        output = nil
        try? FileManager.default.removeItem(at: temporary)
    }

    /// The first frame starts at zero. Coordinates are in the chosen track time scale.
    public func append(bgra pixels: UnsafeRawBufferPointer, bytesPerRow stride: Int, at tick: Int64) throws {
        guard let output else { throw Failure.file }
        guard let time = UInt32(exactly: tick), starts.last.map({ time > $0 }) ?? (time == 0) else { throw Failure.time }
        guard stride >= width*4, stride <= pixels.count/height, let base = pixels.baseAddress else { throw Failure.format }
        var packet = Data(count: packetSize)
        try packet.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            let size = packetSize - 4
            out[0] = UInt8(truncatingIfNeeded: size)
            out[1] = UInt8(truncatingIfNeeded: size >> 8)
            out[2] = UInt8(truncatingIfNeeded: size >> 16)
            out[3] = 0xab // Hap simple section: raw BC1, no secondary compressor.
            let input = base.assumingMemoryBound(to: UInt8.self)
            var offset = 4
            for y in Swift.stride(from: 0, to: height, by: 4) {
                try Task.checkCancellation()
                for x in Swift.stride(from: 0, to: width, by: 4) {
                    Self.block(input + y*stride + x*4, stride, out, offset)
                    offset += 8
                }
            }
        }
        do { try output.write(contentsOf: packet) } catch { cancel(); throw error }
        starts.append(time)
    }

    public func finish(at endTick: Int64) throws {
        guard let output else { throw Failure.file }
        guard let last = starts.last else { throw Failure.empty }
        guard let end = UInt32(exactly: endTick), end > last, UInt32(exactly: starts.count) != nil else { throw Failure.time }
        do {
            try Task.checkCancellation()
            let size = UInt64(packetSize)*UInt64(starts.count) + 16
            try output.seek(toOffset: UInt64(Self.prefix.count+8))
            try output.write(contentsOf: Self.u64(size))
            _ = try output.seekToEnd()
            try output.write(contentsOf: metadata(end))
            try output.close()
            self.output = nil
            try Task.checkCancellation()
            try FileManager.default.linkItem(at: temporary, to: target)
            cancel()
        } catch { cancel(); throw error }
    }

    /// BC1 stores two RGB565 endpoints and sixteen 2-bit indices. Choose actual endpoint pixels on
    /// the channel with the widest spread, then project each texel onto the four-color palette.
    private static func block(_ p: UnsafePointer<UInt8>, _ stride: Int, _ out: UnsafeMutableRawBufferPointer, _ i: Int) {
        var low = SIMD3<Int>(repeating: 255), high = SIMD3<Int>(repeating: 0)
        var lows = SIMD3<Int>(repeating: 0), highs = lows
        for y in 0..<4 {
            for x in 0..<4 {
                let k = y*stride + x*4
                for c in 0..<3 {
                    let v = Int(p[k+c])
                    if v <= low[c] { low[c] = v; lows[c] = k }
                    if v >= high[c] { high[c] = v; highs[c] = k }
                }
            }
        }
        var channel = 1 // green wins tied ranges
        for c in [0, 2] where high[c]-low[c] > high[channel]-low[channel] { channel = c }
        func rgb565(_ offset: Int) -> Int { (Int(p[offset+2]) >> 3) << 11 | (Int(p[offset+1]) >> 2) << 5 | (Int(p[offset]) >> 3) }
        let a = rgb565(highs[channel]), b = rgb565(lows[channel]), c0 = max(a,b), c1 = min(a,b)
        out[i] = UInt8(truncatingIfNeeded: c0); out[i+1] = UInt8(c0 >> 8)
        out[i+2] = UInt8(truncatingIfNeeded: c1); out[i+3] = UInt8(c1 >> 8)
        guard c0 != c1 else { return } // The zero-initialized indices all select endpoint zero.
        func unpack(_ code: Int) -> SIMD3<Int> {
            let b = code & 31, g = (code >> 5) & 63, r = code >> 11
            return SIMD3((b << 3) | (b >> 2), (g << 2) | (g >> 4), (r << 3) | (r >> 2))
        }
        let start = unpack(c0), delta = unpack(c1) &- start
        let norm = delta.x*delta.x + delta.y*delta.y + delta.z*delta.z
        for y in 0..<4 {
            var row = 0
            for x in 0..<4 {
                let k = y*stride + x*4
                let t = 6 * ((Int(p[k])-start.x)*delta.x + (Int(p[k+1])-start.y)*delta.y + (Int(p[k+2])-start.z)*delta.z)
                let index = t < norm ? 0 : t < 3*norm ? 2 : t < 5*norm ? 3 : 1
                row |= index << (2*x)
            }
            out[i+4+y] = UInt8(row)
        }
    }

    private static func text(_ s: String) -> Data { Data(s.utf8) }
    private static func u16(_ n: Int) -> Data { Data([UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)]) }
    private static func u32(_ n: Int) -> Data { u16(n >> 16) + u16(n) }
    private static func u64(_ n: UInt64) -> Data { u32(Int(n >> 32)) + u32(Int(n & 0xffff_ffff)) }
    private static func box(_ type: String, _ payload: Data) -> Data { u32(8+payload.count) + text(type) + payload }
    private static func full(_ type: String, _ flags: Int = 0, _ payload: Data) -> Data { box(type, u32(flags) + payload) }

    private func metadata(_ duration: UInt32) -> Data {
        let zero = Self.u32(0)
        let timing = Data(count: 8) + Self.u32(Int(timescale)) + Self.u32(Int(duration))
        var movie = timing + Self.u32(0x10000) + Self.u16(0x100) + Data(count: 10)
        movie += Self.matrix + Data(count: 24) + Self.u32(2)
        var track = Data(count: 8) + Self.u32(1) + zero + Self.u32(Int(duration)) + Data(count: 16)
        track += Self.matrix + Self.u32(width << 16) + Self.u32(height << 16)
        let media = Self.full("mdhd", 0, timing + Self.u16(0x55c4) + Self.u16(0))
        let handler = Self.full("hdlr", 0, zero + Self.text("vide") + Data(count: 12) + Self.text("Stage video") + Data([0]))
        let reference = Self.full("dref", 0, Self.u32(1) + Self.full("url ", 1, Data()))
        var entry = Data(count: 6) + Self.u16(1) + Data(count: 16) + Self.u16(width) + Self.u16(height)
        entry += Self.u32(72 << 16) + Self.u32(72 << 16) + zero + Self.u16(1)
        entry += Data([3]) + Self.text("Hap") + Data(count: 28) + Self.u16(24) + Self.u16(0xffff)
        var tables = Self.full("stsd", 0, Self.u32(1) + Self.box("Hap1", entry))
        var runs: [(count: Int, delta: UInt32)] = []
        for (index, start) in starts.enumerated() {
            let delta = (index+1 < starts.count ? starts[index+1] : duration) - start
            if runs.last?.delta == delta { runs[runs.count-1].count += 1 } else { runs.append((1,delta)) }
        }
        var times = Self.u32(runs.count)
        for run in runs { times += Self.u32(run.count) + Self.u32(Int(run.delta)) }
        tables += Self.full("stts", 0, times)
        tables += Self.full("stsc", 0, Self.u32(1) + Self.u32(1) + Self.u32(starts.count) + Self.u32(1))
        tables += Self.full("stsz", 0, Self.u32(packetSize) + Self.u32(starts.count))
        tables += Self.full("stco", 0, Self.u32(1) + Self.u32(Self.prefix.count+16))
        let minf = Self.full("vmhd", 1, Data(count: 8)) + Self.box("dinf", reference) + Self.box("stbl", tables)
        let mdia = Self.box("mdia", media + handler + Self.box("minf", minf))
        return Self.box("moov", Self.full("mvhd", 0, movie) + Self.box("trak", Self.full("tkhd", 7, track) + mdia))
    }
}
