import EchoelCore
import EchoelDSP
import Foundation

/// Offline 48 kHz first-order AmbiX scene in an IAMF Simple Profile elementary stream.
public enum IAMFExport {
    public enum ExportError: Error { case incompleteStem, invalidScene, fileCreation }

    /// The ADM export has already rendered the instrument/effect instances once per stem.
    /// Objects follow their authored spatial path or legacy pan. Stereo beds occupy the front pair at ±30°.
    /// Rotation turns the complete scene before its peak and delivery loudness are measured.
    /// Returns the single gain applied to all four components to avoid integer clipping.
    @discardableResult
    public static func assemble(_ plan: ADMExport.Plan, title: String, partFiles: [URL],
                                frameCount: Int, rotation: FirstOrderRotation = .identity, to url: URL) throws -> Float {
        guard frameCount > 0, !plan.parts.isEmpty, plan.parts.count == partFiles.count else {
            throw ExportError.invalidScene
        }
        let fm = FileManager.default
        let work = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let floats = work.appendingPathComponent("scene.f32")
        let candidate = work.appendingPathComponent("scene.iamf")
        let peak = try writeSoundfield(plan, files: partFiles, frameCount: frameCount, rotation: rotation, to: floats)
        let gain: Float = peak > 1 ? 1 / peak : 1
        try writeStream(from: floats, frameCount: frameCount, gain: gain, title: title, to: candidate)
        try fm.moveItem(at: candidate, to: url)
        return gain
    }

    private static let packet = 960

    private struct Source {
        let reader: FileHandle
        let track: Track
        let bed: Bool
        let spatial: ObjectPath?
        let pan: AutomationLane?
        let routes: MixModulation?
    }

    private struct ObjectPath {
        let position: SpatialPosition
        let azimuth: AutomationLane?
        let elevation: AutomationLane?
        let distance: AutomationLane?

        init?(track: Track, song: Project) {
            guard let object = track.spatialObject else { return nil }
            position = object.position
            func lane(_ axis: SpatialAxis) -> AutomationLane? {
                song.automation(for: .init(.track(track.id), axis.key))
            }
            azimuth = lane(.azimuth)
            elevation = lane(.elevation)
            distance = lane(.distance)
        }

        var isAutomated: Bool { azimuth != nil || elevation != nil || distance != nil }

        func encode(at tick: Double, into gains: inout [Float]) {
            let az = azimuth?.value(atPosition: tick) ?? position.azimuth
            let el = elevation?.value(atPosition: tick) ?? position.elevation
            let radius = Float(distance?.value(atPosition: tick) ?? position.distance)
            Ambisonics.encode(azimuthDegrees: Float(az), elevationDegrees: Float(el), order: 1, into: &gains)
            // Interpolate from the listener centre (W only) to a plane wave at the speaker ring.
            // Radius is the object's normalised ADM coordinate, not a distance in metres.
            for channel in 1...3 { gains[channel] *= radius }
        }
    }

    private static func writeSoundfield(_ plan: ADMExport.Plan, files: [URL], frameCount: Int,
                                        rotation: FirstOrderRotation, to file: URL) throws -> Float {
        let recordings = MixModulation.Recordings(plan.song)
        let sources = try zip(plan.parts, files).map { part, file -> Source in
            guard let track = plan.song.track(part.track) else { throw ExportError.invalidScene }
            let target = ParameterAddress.pan(track.id)
            return Source(reader: try FileHandle(forReadingFrom: file), track: track, bed: part.role == .bed,
                          spatial: ObjectPath(track: track, song: plan.song),
                          pan: plan.song.automation.first { $0.target == target },
                          routes: MixModulation(target, in: plan.song, inputs: nil, follower: nil, recordings: recordings))
        }
        defer { for source in sources { try? source.reader.close() } }
        let output = try newFile(file)
        defer { try? output.close() }
        let clock = TimeConversion(tempoMap: plan.song.tempoMap, sampleRate: 48_000)
        let bed = Ambisonics.gains(azimuthDegrees: 30, elevationDegrees: 0, order: 1)
        let centre = Float(0.5.squareRoot())
        var peak: Float = 0
        for offset in stride(from: 0, to: frameCount, by: packet) {
            let count = min(packet, frameCount - offset)
            var field = [Float](repeating: 0, count: count * 4)
            for source in sources {
                let bytes = try read(source.reader, count: count * 8)
                var gains = Ambisonics.gains(azimuthDegrees: ADMBWF.azimuth(pan: source.track.mixer.pan), elevationDegrees: 0, order: 1)
                source.spatial?.encode(at: 0, into: &gains)
                bytes.withUnsafeBytes { raw in
                    for i in 0..<count {
                        let l = float(raw, at: i * 8), r = float(raw, at: i * 8 + 4)
                        let row = i * 4
                        if source.bed {
                            field[row] += l + r
                            field[row + 1] += (l - r) * bed[1]
                            field[row + 3] += (l + r) * bed[3]
                        } else {
                            if let path = source.spatial {
                                if path.isAutomated {
                                    path.encode(at: clock.position(atSample: Int64(offset + i)), into: &gains)
                                }
                            } else if source.pan != nil || source.routes != nil {
                                let t = clock.position(atSample: Int64(offset + i))
                                let base = source.pan?.value(atPosition: t) ?? source.track.mixer.pan
                                let moved = source.routes?.value(base, at: t) ?? base
                                Ambisonics.encode(azimuthDegrees: ADMBWF.azimuth(pan: moved), elevationDegrees: 0,
                                                  order: 1, into: &gains)
                            }
                            let mono = (l + r) * centre
                            for c in 0..<4 { field[row + c] += mono * gains[c] }
                        }
                    }
                }
            }
            if rotation != .identity {
                for row in stride(from: 0, to: field.count, by: 4) {
                    // ACN/SN3D W is omnidirectional. Only the summed Y, Z and X channels turn.
                    let turned = rotation.rotate(y: field[row + 1], z: field[row + 2], x: field[row + 3])
                    field[row + 1] = turned.y
                    field[row + 2] = turned.z
                    field[row + 3] = turned.x
                }
            }
            for sample in field {
                guard sample.isFinite else { throw ExportError.invalidScene }
                peak = max(peak, abs(sample))
            }
            // This scratch is private to the current process and uses the host's Float representation.
            try field.withUnsafeBytes { try output.write(contentsOf: $0) }
        }
        try output.close()
        return peak
    }

    private static func writeStream(from floats: URL, frameCount: Int, gain: Float, title: String, to file: URL) throws {
        let reader = try FileHandle(forReadingFrom: floats)
        let writer = try newFile(file)
        defer { try? reader.close(); try? writer.close() }
        let descriptors = header(title: title)
        try writer.write(contentsOf: descriptors)
        var meter = LoudnessMeter(sampleRate: 48_000)
        var peak: Float = 0
        var shortLeft: [Float] = [], shortRight: [Float] = []
        for offset in stride(from: 0, to: frameCount, by: packet) {
            let count = min(packet, frameCount - offset)
            let raw = try read(reader, count: count * 4 * MemoryLayout<Float>.size)
            var left = [Float](repeating: 0, count: count), right = left
            var planes = [[UInt8]](repeating: [UInt8](repeating: 0, count: packet * 3), count: 4)
            raw.withUnsafeBytes { buffer in
                for i in 0..<count {
                    var field = SIMD4<Float>()
                    for c in 0..<4 {
                        let value = buffer.loadUnaligned(fromByteOffset: (i * 4 + c) * 4, as: Float.self)
                        let code = WAVFile.integer(value * gain, bits: 24)
                        field[c] = Float(code) / 8_388_608
                        for byte in 0..<3 { planes[c][3 * i + byte] = UInt8(truncatingIfNeeded: code >> (8 * byte)) }
                    }
                    // First-order SN3D to ITU Sound System A, IAMF reference renderer's foa_bs020.
                    left[i] = 0.623752675 * field[0] + 0.572103593 * field[1] - 0.000000858322813 * field[2] + 0.0740141262 * field[3]
                    right[i] = 0.623763190 * field[0] - 0.572095695 * field[1] + 0.000000466862857 * field[2] + 0.0740415612 * field[3]
                    peak = max(peak, abs(left[i]), abs(right[i]))
                }
            }
            meter.process(left: left, right: right, count: count)
            if frameCount < 19_200 { shortLeft += left; shortRight += right }
            let trim = packet - count
            for c in 0..<4 {
                // IAMF §3.1.2: padded final LPCM frame, end trim first, then zero start trim.
                let extra = trim == 0 ? [] : leb(trim) + [0]
                try writer.write(contentsOf: obu(type: 6 + c, payload: extra + planes[c], trim: trim > 0))
            }
        }
        // BS.1770 requires a 400 ms block. Repeat a short program for metering only (IAMF §3.7.6).
        if !shortLeft.isEmpty {
            var measured = frameCount
            while measured < 19_200 {
                let count = min(frameCount, 19_200 - measured)
                meter.process(left: shortLeft, right: shortRight, count: count)
                measured += count
            }
        }
        let digitalPeak = peak > 0 ? 20 * log10(Double(peak)) : -.infinity
        try writer.seek(toOffset: UInt64(descriptors.count - 4))
        try writer.write(contentsOf: q8(meter.integratedLoudness) + q8(digitalPeak))
        try writer.close()
    }

    private static func newFile(_ url: URL) throws -> FileHandle {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw ExportError.fileCreation }
        return try FileHandle(forWritingTo: url)
    }

    private static func read(_ file: FileHandle, count: Int) throws -> Data {
        var output = Data()
        while output.count < count {
            guard let more = try file.read(upToCount: count - output.count), !more.isEmpty else { throw ExportError.incompleteStem }
            output.append(more)
        }
        return output
    }

    private static func float(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> Float {
        Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
    }

    private static func q8(_ db: Double) -> [UInt8] {
        let scaled = db.isFinite ? min(32767, max(-32768, (db * 256).rounded())) : -32768
        let n = Int16(scaled)
        return [UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)]
    }

    private static func leb(_ value: Int) -> [UInt8] {
        var n = value, bytes: [UInt8] = []
        repeat {
            let lower = UInt8(n & 127)
            n >>= 7
            bytes.append(n == 0 ? lower : lower | 128)
        } while n > 0
        return bytes
    }

    private static func obu(type: Int, payload: [UInt8], trim: Bool = false) -> [UInt8] {
        [UInt8(type << 3) | (trim ? 2 : 0)] + leb(payload.count) + payload
    }

    private static func header(title: String) -> [UInt8] {
        // One Simple Profile sequence, codec configuration ID 0, 48 kHz little-endian 24-bit LPCM.
        let sequence = obu(type: 31, payload: Array("iamf".utf8) + [0, 0])
        let codec = obu(type: 0, payload: [0] + Array("ipcm".utf8) + leb(packet) + [0, 0, 1, 24, 0, 0, 187, 128])
        // Scene element 0, codec 0, four mono substreams; identity mapping in ACN order W,Y,Z,X.
        let scene = obu(type: 1, payload: [0, 0x20, 0, 4, 0, 1, 2, 3, 0, 0, 4, 4, 0, 1, 2, 3])
        let text = title.replacingOccurrences(of: "\0", with: " ")
        let annotation = text.isEmpty ? "Echoelmusic" : text
        let label = Array(String(decoding: annotation.utf8.prefix(100), as: UTF8.self).utf8) + [0]
        // Presentation 0, English labels, one submix with one element and no rendering extension.
        var mix: [UInt8] = [0, 1, 101, 110, 0] + label + [1, 1, 0] + label + [0, 0]
        // Element and output mix gains: separate parameter IDs, 48 kHz, mode 1, default 0 dB.
        for id: UInt8 in [101, 100] { mix += [id] + leb(48_000) + [128, 0, 0] }
        // One loudspeaker layout, sound system A. Loudness and digital peak are patched at finish.
        mix += [1, 128, 0, 0, 0, 0, 0]
        return sequence + codec + scene + obu(type: 2, payload: mix)
    }
}
