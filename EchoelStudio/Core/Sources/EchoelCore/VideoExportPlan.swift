import Foundation

/// The decisions of a video export as pure functions (wave W7, C6): the frame shapes social
/// platforms take, how a picture fills or fits one without losing its file, which stretch of the
/// song a short export covers and how long the export runs. The loudness the mix is brought to is
/// every export's choice (`ExportLoudness`, CUT). The app renders and writes; nothing here touches a
/// file.
///
/// Material is never cut to fit: a long-form export runs as long as the longer of the mix and the
/// picture, and a short one covers exactly the stretch the musician chose. No length is capped.
public enum VideoExportPlan {
    /// The frame of the exported file.
    public enum Shape: String, CaseIterable, Sendable {
        /// 9:16, 1080 × 1920 — Reels, Shorts, TikTok, Stories.
        case vertical
        /// 16:9, 1920 × 1080 — YouTube, long form.
        case landscape
        /// 1:1, 1080 × 1080.
        case square
        /// 4:5, 1080 × 1350 — the tallest a feed post shows.
        case portrait
        /// A full monoscopic sphere from prestitched equirectangular footage.
        case spherical

        public var width: Int {
            switch self {
            case .vertical, .square, .portrait: 1_080
            case .landscape, .spherical: 1_920
            }
        }

        public var height: Int {
            switch self {
            case .vertical: 1_920
            case .landscape: 1_080
            case .square: 1_080
            case .portrait: 1_350
            case .spherical: 960
            }
        }

        public var title: String {
            switch self {
            case .vertical: "9:16"
            case .landscape: "16:9"
            case .square: "1:1"
            case .portrait: "4:5"
            case .spherical: "360°"
            }
        }
    }

    /// How a picture of another shape sits in the frame. Either way the file stays whole; only
    /// what the export shows of it differs.
    public enum Fit: String, CaseIterable, Sendable {
        /// Fills the frame; the overhang is outside the frame (cropped in the export only).
        case fill
        /// Shows the whole picture; the rest of the frame is black.
        case fit
    }

    public enum Codec: String, CaseIterable, Sendable {
        case h264
        case hevc
    }

    /// Compare the cut with the actual video track on Studio's 48 kHz media clock.
    /// A container can run slightly longer than its last picture. Allow one 30 fps
    /// output frame in total, shared by both edges, but never a wholly missing cut.
    public static func coversImmersiveCut(requestedStart: Int64, requestedEnd: Int64,
                                          sourceStart: Int64, sourceEnd: Int64) -> Bool {
        guard requestedStart >= 0, requestedEnd > requestedStart else { return false }
        let first = max(requestedStart, sourceStart)
        let last = min(requestedEnd, sourceEnd)
        guard first < last else { return false }
        let missing = (first - requestedStart) + (requestedEnd - last)
        return missing <= Int64(MediaFile.videoTimeBase / 30)
    }

    /// Where a picture of `source` size sits in a frame of `target` size: the scale and the offset
    /// of its top-left corner, centred. Nil for a size that is not a picture.
    public static func placement(sourceWidth: Double, sourceHeight: Double, targetWidth: Double, targetHeight: Double,
                                 fit: Fit) -> (scale: Double, x: Double, y: Double)? {
        guard sourceWidth.isFinite, sourceHeight.isFinite, targetWidth.isFinite, targetHeight.isFinite,
              sourceWidth > 0, sourceHeight > 0, targetWidth > 0, targetHeight > 0 else { return nil }
        let across = targetWidth / sourceWidth
        let down = targetHeight / sourceHeight
        let scale = fit == .fill ? Swift.max(across, down) : Swift.min(across, down)
        return (scale, (targetWidth - sourceWidth * scale) / 2, (targetHeight - sourceHeight * scale) / 2)
    }

    // MARK: - Short and long

    /// The lengths a short export is suggested at, in seconds; each becomes whole bars.
    public static let shortFormSeconds: [Double] = [15, 30, 60, 90]

    /// The stretch of whole bars from `startBar` (1-based) that lasts closest to `seconds` at the
    /// song's tempo map, at least one bar: the tick range a short export of about that length covers.
    public static func shortRange(in project: Project, startBar: Int, seconds: Double) -> ClosedRange<Tick>? {
        guard startBar >= 1, seconds.isFinite, seconds > 0 else { return nil }
        let meter = project.meterMap
        let start = meter.tick(ofBar: Int64(startBar - 1))
        guard start < MusicalTime.maximumTick else { return nil }
        let map = project.tempoMap
        let target = map.tick(atSeconds: map.seconds(at: start) + seconds)
        let end = Swift.max(start + meter.ticksPerBar(at: start), Arranging.nearestBar(target, meter: meter))
        return start...Swift.min(end, MusicalTime.maximumTick)
    }

    /// The seconds of song time `ticks` covers.
    public static func seconds(of ticks: ClosedRange<Tick>, in project: Project) -> (from: Double, to: Double) {
        let map = project.tempoMap
        return (map.seconds(at: ticks.lowerBound), map.seconds(at: ticks.upperBound))
    }

    /// How long a long-form export runs: the longer of the mix and the picture — never one cut to
    /// the other (the old bug: a 3-second sound once cut a 60-second take to 3 seconds).
    public static func longFormSeconds(mixSeconds: Double, of project: Project) -> Double {
        let mix = mixSeconds.isFinite ? Swift.max(0, mixSeconds) : 0
        return Swift.max(mix, VideoPlan.programEnd(of: project))
    }

    /// The song's cut list between `from` and `to` seconds, shifted so the export starts at 0.
    public static func program(of project: Project, from: Double, to: Double) -> [VideoPlan.Segment] {
        program(of: project, from: from, to: to, checkpoint: {})
    }

    /// The export may be cancelled during planning, before the first frame is decoded.
    public static func program(of project: Project, from: Double, to: Double,
                               checkpoint: () throws -> Void) rethrows -> [VideoPlan.Segment] {
        guard from.isFinite, to.isFinite, to > from else { return [] }
        return try VideoPlan.program(of: project, checkpoint: checkpoint).compactMap { segment in
            let start = Swift.max(segment.songSeconds, from)
            let stop = Swift.min(segment.songEnd, to)
            guard stop > start else { return nil }
            return VideoPlan.Segment(region: segment.region, media: segment.media,
                                     fileSeconds: segment.fileSeconds + (start - segment.songSeconds),
                                     songSeconds: start - from, duration: stop - start)
        }
    }
}
