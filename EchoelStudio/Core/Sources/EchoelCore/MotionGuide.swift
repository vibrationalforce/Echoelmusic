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
    public static let byteLimit = 8192
    public static let format = "echoel.motion.v1"
    public var bpm = 150
    public var bars = 8
    public let fps = 30
    public var aspect = Aspect.vertical
    public var quality = Quality.preview
    public var stage = AvatarStage()
    public init() { stage.enabled = true }
    public var isValid: Bool {
        (40...240).contains(bpm) && [4, 8, 16].contains(bars) && stage.enabled && stage.isValid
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
        let sheet = Sheet(kind: Self.format, bpm: bpm, bars: bars, fps: fps,
                          aspect: aspect, quality: quality, performer: stage.performer,
                          strength: stage.strength, shots: stage.shots.map {
            Cut(move: $0.move, camera: $0.camera, prop: $0.prop, take: $0.take)
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(sheet)
    }

    public static func read(_ data: Data) throws -> Self {
        // Every supported field is required and all string tokens are ASCII
        // enums. Exactly 9 keys + 4 strings + 4 × (4 keys + 4 strings).
        // Duplicate and extra keys otherwise disappear during keyed decoding.
        guard data.count <= byteLimit, data.allSatisfy({ $0 < 128 && $0 != 92 }),
              data.filter({ $0 == 34 }).count == 90,
              let sheet = try? JSONDecoder().decode(Sheet.self, from: data),
              sheet.kind == format, sheet.fps == 30, sheet.shots.count == 4 else { throw Failure.invalid }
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
            return shot
        }
        guard plan.isValid else { throw Failure.invalid }
        return plan
    }
}
