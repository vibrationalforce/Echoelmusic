import Foundation

/// A deterministic, read-only motion-graphics interchange format based on the canonical song.
/// This is NOT a second timeline or an embedded renderer. A desktop Remotion/HyperFrames adapter
/// may render the exported data after the musician explicitly shares the JSON and its media.
public enum MotionExportPlan {
    public enum Failure: Error, LocalizedError, Equatable, Sendable {
        case invalidFrameRate
        case emptySongRange
        case invalidSongRange

        public var errorDescription: String? {
            switch self {
            case .invalidFrameRate: "Motion export requires a frame rate from 1 to 120 fps."
            case .emptySongRange: "Add a video region or a subtitle, or select a non-empty song range."
            case .invalidSongRange: "The selected song time is not valid for motion export."
            }
        }
    }

    /// The portable contract. Frame ranges are half-open [startFrame, endFrame).
    /// IDs reference song media; no raw file paths, biometric observations or executable code
    /// are exported. The importing tool must explicitly resolve source media after user approval.
    public struct Manifest: Codable, Equatable, Sendable {
        public let schemaVersion: Int
        public let width: Int
        public let height: Int
        public let framesPerSecond: Int
        public let totalFrames: Int
        /// Used only to locate these frames in the canonical song; never a new clock.
        public let songStartSeconds: Double
        public let shots: [Shot]
        public let titles: [Title]
    }

    /// One video region of the existing VideoPlan.program, timed against the song clock.
    public struct Shot: Codable, Equatable, Sendable {
        public let regionID: String
        public let mediaID: String
        public let startFrame: Int
        public let endFrame: Int
        public let sourceInSeconds: Double
    }

    /// A motion-title suggestion derived from an existing, Undo-able SubtitleCue.
    /// Fades are deterministic frame counts, not arbitrary scripts or flashing effects.
    public struct Title: Codable, Equatable, Sendable {
        public let text: String
        public let startFrame: Int
        public let endFrame: Int
        public let fadeInFrames: Int
        public let fadeOutFrames: Int
    }

    /// Build a manifest without modifying the song. The default duration follows the last video
    /// frame or caption; a chosen bar range follows VideoExportPlan's established export selection.
    /// The adapter owns rendering, media permissions and licensing.
    public static func make(in project: Project, shape: VideoExportPlan.Shape,
                            range: ClosedRange<Tick>? = nil, framesPerSecond fps: Int = 30) throws -> Manifest {
        guard (1...120).contains(fps) else { throw Failure.invalidFrameRate }
        let map = project.tempoMap
        let first = range.map { map.seconds(at: $0.lowerBound) } ?? 0
        let last = range.map { map.seconds(at: $0.upperBound) }
            ?? Swift.max(VideoPlan.programEnd(of: project),
                         project.subtitles.last.map { map.seconds(at: $0.end) } ?? 0)
        guard first.isFinite, last.isFinite, first >= 0 else { throw Failure.invalidSongRange }
        guard last > first else { throw range == nil ? Failure.emptySongRange : Failure.invalidSongRange }
        let exactFrames = (last - first) * Double(fps)
        guard exactFrames.isFinite, exactFrames > 0, exactFrames < Double(Int.max / 2) else {
            throw Failure.invalidSongRange
        }
        let totalFrames = Int(exactFrames.rounded(.up))

        func frame(at seconds: Double) -> Int {
            let raw = ((seconds - first) * Double(fps)).rounded(.toNearestOrAwayFromZero)
            return Int(Swift.min(Double(totalFrames), Swift.max(0, raw)))
        }

        let shots = VideoExportPlan.program(of: project, from: first, to: last).compactMap { segment -> Shot? in
            let start = frame(at: first + segment.songSeconds)
            let end = frame(at: first + segment.songEnd)
            guard end > start, segment.fileSeconds.isFinite, segment.fileSeconds >= 0 else { return nil }
            return Shot(regionID: segment.region.description, mediaID: segment.media.description,
                        startFrame: start, endFrame: end, sourceInSeconds: segment.fileSeconds)
        }

        let titles = project.subtitles.compactMap { cue -> Title? in
            let cueStart = map.seconds(at: cue.start)
            let cueEnd = map.seconds(at: cue.end)
            guard cueStart.isFinite, cueEnd.isFinite,
                  cueEnd > first, cueStart < last else { return nil }
            let start = frame(at: Swift.max(first, cueStart))
            let end = frame(at: Swift.min(last, cueEnd))
            guard end > start else { return nil }
            // Soft fades, both bounded by the title length. Zero for very short cues.
            let fade = Swift.min(8, (end - start) / 3)
            return Title(text: cue.text, startFrame: start, endFrame: end,
                         fadeInFrames: fade, fadeOutFrames: fade)
        }

        return Manifest(schemaVersion: 1, width: shape.width, height: shape.height,
                        framesPerSecond: fps, totalFrames: totalFrames, songStartSeconds: first,
                        shots: shots, titles: titles)
    }
}
