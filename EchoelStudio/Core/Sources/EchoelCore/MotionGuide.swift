import Foundation

/// A silent, constant-tempo 4/4 blocking pass. Arranged clips use the project's
/// meter and tempo map instead. The exchange format contains staging only.
public struct MotionGuide: Hashable, Sendable {
    public enum Aspect: String, CaseIterable, Codable, Sendable {
        case vertical = "9:16", landscape = "16:9"
        public var shape: VideoExportPlan.Shape { self == .vertical ? .vertical : .landscape }
    }
    public enum Quality: String, CaseIterable, Codable, Sendable {
        case preview, hd, uhd
        var long: Int { switch self { case .preview: 854; case .hd: 1920; case .uhd: 3840 } }
        var short: Int { switch self { case .preview: 480; case .hd: 1080; case .uhd: 2160 } }
    }
    public enum Failure: String, LocalizedError {
        case invalid = "Choose a valid four-shot Echoel motion plan, 4, 8 or 16 bars at 40–240 BPM."
        public var errorDescription: String? { rawValue }
    }
    public static let byteLimit = 16_384
    private static let legacyLimit = 8192
    public static let format = "echoel.motion.v1"
    public static let trackedFormat = "echoel.motion.v2"
    public var bpm = 150
    public var bars = 8
    public let fps = 30
    public var aspect = Aspect.vertical
    public var quality = Quality.preview
    public var stage = AvatarStage()
    public init() { stage.enabled = true }
    public var isValid: Bool {
        (40...240).contains(bpm) && [4, 8, 16].contains(bars) && stage.enabled && stage.isValid &&
        stage.shots.indices.allSatisfy { i in
            guard let track = stage.shots[i].track else { return true }
            return track.frames == frames(for: i).count
        }
    }
    public var width: Int { aspect == .vertical ? quality.short : quality.long }
    public var height: Int { aspect == .vertical ? quality.long : quality.short }

    // Round absolute cuts once, ties up. Never sum independently rounded shot lengths.
    private func boundary(_ i: Int) -> Int {
        guard (40...240).contains(bpm), [4, 8, 16].contains(bars), (0...4).contains(i) else { return 0 }
        return (i * bars * 60 * fps + bpm / 2) / bpm
    }
    public var frameCount: Int { boundary(4) }
    public func frames(for shot: Int) -> Range<Int> {
        guard (0..<4).contains(shot) else { return 0..<0 }
        return boundary(shot)..<boundary(shot + 1)
    }
    /// Align the review slider with the first and last included frames.
    /// A page change preserves the position even for unequal shot lengths.
    public func reviewFrame(for shot: Int, fraction: Double) -> Int? {
        let span = frames(for: shot)
        guard !span.isEmpty, fraction.isFinite else { return nil }
        let position = min(1, max(0, fraction)) * Double(span.count - 1)
        return span.lowerBound + Int(position.rounded())
    }

    public func moment(at frame: Int) -> AvatarStage.Moment {
        guard frameCount > 0 else { return .init(progress: 0, beat: 0, level: 0) }
        let n = min(max(0, frame), frameCount - 1)
        let index = (0..<3).first(where: { n < boundary($0 + 1) }) ?? 3
        let span = frames(for: index)
        let phase = Double(n - span.lowerBound) / Double(span.count)
        let clock = n * bpm
        let beat = Double(clock % (60 * fps)) / Double(60 * fps)
        return .init(progress: (Double(index) + phase) / 4, beat: beat,
                     level: 0.3 + 0.5 * (1 - beat), bars: Double(clock) / Double(240 * fps))
    }

    /// The cache excludes production notes, unrelated shots and preview-only inputs.
    public struct Segment: Hashable, Sendable {
        let index, bpm, bars, width, height, strength: Int
        let performer: AvatarStage.Performer
        let shot: AvatarStage.Shot?
    }
    public func cacheKey(for shot: Int) -> Segment {
        var pick = stage.shots.indices.contains(shot) ? stage.shots[shot] : nil
        pick?.note = ""
        return Segment(index: shot, bpm: bpm, bars: bars, width: width, height: height,
                       strength: stage.strength, performer: stage.performer, shot: pick)
    }

    private struct Cut: Codable {
        let move: AvatarStage.Move
        let camera: AvatarStage.Camera
        let prop: AvatarStage.Prop
        let take: AvatarStage.Take
        let track: AvatarStage.Track?
        let hasTrackField: Bool

        private enum CodingKeys: String, CodingKey { case move, camera, prop, take, track }

        init(_ shot: AvatarStage.Shot, tracked: Bool) {
            move = shot.move
            camera = shot.camera
            prop = shot.prop
            take = shot.take
            track = shot.track
            hasTrackField = tracked
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            move = try c.decode(AvatarStage.Move.self, forKey: .move)
            camera = try c.decode(AvatarStage.Camera.self, forKey: .camera)
            prop = try c.decode(AvatarStage.Prop.self, forKey: .prop)
            take = try c.decode(AvatarStage.Take.self, forKey: .take)
            hasTrackField = c.contains(.track)
            track = try c.decodeIfPresent(AvatarStage.Track.self, forKey: .track)
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(move, forKey: .move)
            try c.encode(camera, forKey: .camera)
            try c.encode(prop, forKey: .prop)
            try c.encode(take, forKey: .take)
            if hasTrackField {
                if let track { try c.encode(track, forKey: .track) }
                else { try c.encodeNil(forKey: .track) }
            }
        }
    }
    private struct Sheet: Codable {
        let kind: String
        let bpm, bars, fps: Int
        let aspect: Aspect
        let quality: Quality
        let performer: AvatarStage.Performer
        let strength: Int
        let shots: [Cut]
    }
    public func encoded() throws -> Data {
        guard isValid else { throw Failure.invalid }
        let tracked = stage.hasTracks
        let sheet = Sheet(kind: tracked ? Self.trackedFormat : Self.format, bpm: bpm, bars: bars, fps: fps,
                          aspect: aspect, quality: quality, performer: stage.performer,
                          strength: stage.strength, shots: stage.shots.map { Cut($0, tracked: tracked) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(sheet)
    }

    // Same restricted JSON subset as the browser. Account for all keys and
    // string tokens before Foundation can collapse duplicates or coerce 1.0.
    private static func tokens(_ data: Data) -> (quotes: Int, fields: Int)? {
        var quotes = 0, fields = 0, depth = 0
        var previous: UInt8 = 0
        for byte in data {
            if byte == 34 {
                quotes += 1
            } else if !quotes.isMultiple(of: 2) {
                guard (32...126).contains(byte), byte != 92 else { return nil }
            } else {
                switch byte {
                case 9, 10, 13, 32: continue
                case 58: fields += 1
                case 91, 123:
                    depth += 1
                    if depth > 6 { return nil }
                case 93, 125:
                    guard previous != 44, depth > 0 else { return nil }
                    depth -= 1
                case 44, 45, 48...57, 110, 117, 108: break // comma, integer, null
                default: return nil
                }
            }
            previous = byte
        }
        guard depth == 0, quotes.isMultiple(of: 2) else { return nil }
        return (quotes, fields)
    }

    public static func read(_ data: Data) throws -> Self {
        guard data.count <= byteLimit, let counts = tokens(data),
              let sheet = try? JSONDecoder().decode(Sheet.self, from: data),
              sheet.fps == 30, sheet.shots.count == 4 else { throw Failure.invalid }
        // Duplicate/unknown keys otherwise disappear on decode. V1 contains
        // 9 keys + 4 strings + 4 × (4 keys + 4 strings). V2 always adds four
        // "track" keys, plus three keys and a target string per attached path.
        let tracked = sheet.kind == trackedFormat
        let count = sheet.shots.filter { $0.track != nil }.count
        guard (tracked ? count > 0 : (sheet.kind == format && data.count <= legacyLimit)),
              sheet.shots.allSatisfy({ $0.hasTrackField == tracked }),
              counts.quotes == (tracked ? 98 + 8 * count : 90),
              counts.fields == (tracked ? 29 + 3 * count : 25) else {
            throw Failure.invalid
        }
        var plan = Self()
        plan.bpm = sheet.bpm
        plan.bars = sheet.bars
        plan.quality = sheet.quality
        plan.aspect = sheet.aspect
        plan.stage.strength = sheet.strength
        plan.stage.performer = sheet.performer
        plan.stage.shots = sheet.shots.map {
            var shot = AvatarStage.Shot($0.move, $0.camera, $0.prop)
            shot.take = $0.take
            shot.track = $0.track
            return shot
        }
        guard plan.isValid else { throw Failure.invalid }
        return plan
    }
}
