import Foundation

/// The arrangement's video and audio regions as an edit decision list in CMX 3600 — the oldest
/// timeline exchange every editor reads, and the first way from Echoel into DaVinci Resolve
/// (PRO-W1, 2026-11-04; OpenTimelineIO follows). Each region is one or more cut events: its file as the
/// source (a clip name and a source-file comment, which Resolve relinks by), the stretch of the
/// file it plays as source timecode, and where it sits in the song as record timecode, over the
/// song's tempo map. Video regions are on `V`; the first audio track on `A`, the next on `A2`,
/// `A3` … Markers follow as `* LOC:` comments. Nothing here touches a file; the app writes the
/// text and copies the media beside it.
public enum EDLExport {
    /// The timecode rates an EDL counts in. The fractional ones count non-drop frames at their
    /// nominal base (24, 30, 60) while a second holds 1000/1001 of that, as the CMX format does.
    public enum FrameRate: String, CaseIterable, Sendable {
        case fps23_976, fps24, fps25, fps29_97, fps30, fps50, fps59_94, fps60

        /// Frames in one timecode second.
        public var nominal: Int {
            switch self {
            case .fps23_976, .fps24: 24
            case .fps25: 25
            case .fps29_97, .fps30: 30
            case .fps50: 50
            case .fps59_94, .fps60: 60
            }
        }

        /// Frames in one real second.
        public var actual: Double {
            switch self {
            case .fps23_976, .fps29_97, .fps59_94: Double(nominal) * 1_000 / 1_001
            default: Double(nominal)
            }
        }

        public var title: String {
            switch self {
            case .fps23_976: "23.976 fps"
            case .fps24: "24 fps"
            case .fps25: "25 fps"
            case .fps29_97: "29.97 fps"
            case .fps30: "30 fps"
            case .fps50: "50 fps"
            case .fps59_94: "59.94 fps"
            case .fps60: "60 fps"
            }
        }
    }

    /// One cut event, in frames of the rate it was made at.
    public struct Event: Equatable, Sendable {
        public let number: Int
        /// `V`, `A`, `A2` …
        public let channel: String
        public let media: MediaID
        public let clipName: String
        public let sourceIn: Int
        public let sourceOut: Int
        public let recordIn: Int
        public let recordOut: Int
        /// The region follows the song's tempo (warp), so its source plays at another speed.
        public let followsTempo: Bool
        /// Source frames played per second for a retimed event (the CMX M2 speed).
        public let motionSpeed: Double?
        /// A placement guide for a retime that requires the rendered stem for exact sync.
        public fileprivate(set) var requiresRenderedAudio = false
    }

    /// Where the song's first frame lands on the record side: one hour, the editors' convention.
    public static func defaultRecordStart(_ rate: FrameRate) -> Int { 3_600 * rate.nominal }

    /// The timecode at the song's start and how it is counted: the song's film where it runs at this rate, else one hour.
    static func start(of project: Project, _ rate: FrameRate) -> (frame: Int, dropFrame: Bool) {
        guard let film = project.film, film.rate == rate.filmRate else { return (defaultRecordStart(rate), false) }
        return (film.start, film.dropFrame)
    }

    /// The picture the song shows as one video track (`VideoPlan.program`), a list has no more, and
    /// every audio region, in record order (then video before audio, then track order). A region
    /// whose file is gone or that lasts no frame is left out.
    public static func events(for project: Project, rate: FrameRate, recordStart: Int? = nil) -> [Event] {
        let start = recordStart ?? Self.start(of: project, rate).frame
        let map = project.tempoMap
        func frames(_ seconds: Double) -> Int? {
            let value = (seconds * rate.actual).rounded()
            guard value.isFinite, value >= 0, value < Double(Int32.max) else { return nil }
            return Int(value)
        }
        var audioNumber = 0
        var groups: [(order: Int, guide: Event, exact: [Event])] = []
        let shown = VideoPlan.program(of: project)
        let cuts = FilmCuts.frames(shown.map { cut in
            FilmCuts.Span(start: cut.songSeconds, end: cut.songEnd, media: cut.media, fileStart: cut.fileSeconds,
                          tick: FilmCuts.tick(at: cut.songEnd, map: map))
        }, fps: rate.actual)
        for (cut, place) in zip(shown, cuts) {
            guard let place, let file = project.mediaFile(cut.media) else { continue }
            groups.append((0, Event(number: 0, channel: "V", media: file.id, clipName: file.name, sourceIn: place.sourceIn,
                                    sourceOut: place.sourceIn + place.recordOut - place.recordIn, recordIn: start + place.recordIn,
                                    recordOut: start + place.recordOut, followsTempo: false, motionSpeed: nil), []))
        }
        for (trackIndex, track) in project.tracks.enumerated() where track.kind == .audio {
            audioNumber += 1
            let channel = audioNumber == 1 ? "A" : "A\(audioNumber)"
            for (region, file, _, _, place) in FilmCuts.parts(of: track, in: project, map: map, fps: rate.actual) {
                let retime = FilmTempoRetime(region, file: file, map: map, fps: rate.actual)
                let recordIn = place.recordIn, recordOut = place.recordOut, sourceIn = place.sourceIn
                let length = recordOut - recordIn
                let sourceLength: Int
                if region.warpBPM != nil {
                    guard let warped = frames(Double(region.length) / file.sampleRate) else { continue }
                    sourceLength = Swift.max(1, warped)
                } else {
                    sourceLength = length
                }
                func event(_ sourceIn: Int, _ sourceOut: Int, _ first: Int, _ end: Int) -> Event {
                    let source = sourceOut - sourceIn, record = end - first
                    return Event(number: 0, channel: channel, media: file.id, clipName: file.name,
                                 sourceIn: sourceIn, sourceOut: sourceOut, recordIn: start + first, recordOut: start + end,
                                 followsTempo: region.warpBPM != nil,
                                 motionSpeed: source == record ? nil : rate.actual * Double(source) / Double(record))
                }
                var guide = event(sourceIn, sourceIn + sourceLength, recordIn, recordOut)
                guide.requiresRenderedAudio = retime != nil
                let exact = retime?.cmxSpans(from: recordIn, to: recordOut)?.map { span in
                    event(Int(span.sourceIn.rounded()), Int(span.sourceOut.rounded()), span.recordIn, span.recordOut)
                } ?? []
                groups.append((trackIndex, guide, exact))
            }
        }
        // Reserve one event per region before spending CMX's 999 event numbers on extra cuts.
        // A dense tempo map must never push a later region off a previously exportable list.
        var spare = max(0, 999 - groups.count)
        var unordered: [(order: Int, event: Event)] = []
        for group in groups {
            if !group.exact.isEmpty, group.exact.count - 1 <= spare {
                spare -= group.exact.count - 1
                unordered += group.exact.map { (group.order, $0) }
            } else {
                unordered.append((group.order, group.guide))
            }
        }
        let ordered = unordered.sorted { a, b in
            if a.event.recordIn != b.event.recordIn { return a.event.recordIn < b.event.recordIn }
            let aVideo = a.event.channel == "V", bVideo = b.event.channel == "V"
            if aVideo != bVideo { return aVideo }
            return a.order < b.order
        }
        return ordered.enumerated().map { index, item in
            let e = item.event
            return Event(number: index + 1, channel: e.channel, media: e.media, clipName: e.clipName,
                         sourceIn: e.sourceIn, sourceOut: e.sourceOut, recordIn: e.recordIn, recordOut: e.recordOut,
                         followsTempo: e.followsTempo, motionSpeed: e.motionSpeed, requiresRenderedAudio: e.requiresRenderedAudio)
        }
    }

    /// How many of the song's cuts the list has no number for: CMX counts to 999.
    public static func leftOut(for project: Project, rate: FrameRate) -> Int {
        Swift.max(0, events(for: project, rate: rate).count - 999)
    }

    /// `frames` as `HH:MM:SS:FF` at the rate's nominal base, non-drop. Negative counts as 0; past
    /// 24 hours it wraps, as timecode does.
    public static func timecode(_ frames: Int, rate: FrameRate) -> String {
        rate.filmRate.timecode(Swift.max(0, frames))
    }

    /// The whole list as text, lines ending CR LF. `fileNames` names the file each media id was
    /// written as beside the list (`SOURCE FILE`), so an editor finds it; without one the clip
    /// name stands alone. At most 999 events, as CMX numbers them in three digits.
    public static func text(for project: Project, title: String, rate: FrameRate, recordStart: Int? = nil,
                            fileNames: [MediaID: String] = [:]) -> String {
        let counted = Self.start(of: project, rate)
        let start = recordStart ?? counted.frame
        func timecode(_ frame: Int) -> String { rate.filmRate.timecode(frame, dropFrame: counted.dropFrame) }
        var lines = ["TITLE: \(clean(title, fallback: "Echoelmusic"))", counted.dropFrame ? "FCM: DROP FRAME" : "FCM: NON-DROP FRAME", ""]
        for event in events(for: project, rate: rate, recordStart: start).prefix(999) {
            let number = String(format: "%03d", event.number)
            let channel = event.channel.padding(toLength: 6, withPad: " ", startingAt: 0)
            lines.append("\(number)  AX       \(channel)C        "
                + [event.sourceIn, event.sourceOut, event.recordIn, event.recordOut]
                    .map(timecode).joined(separator: " "))
            lines.append("* FROM CLIP NAME: \(clean(event.clipName, fallback: "Clip"))")
            if let file = fileNames[event.media] {
                let name = clean(file, fallback: "Clip")
                lines.append("* SOURCE FILE: \(name)")
                lines.append("* FROM FILE: \(name)")
            }
            if let speed = event.motionSpeed {
                let fps = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), speed)
                lines.append("M2   AX       \(fps)       \(timecode(event.sourceIn))")
            }
            if event.requiresRenderedAudio {
                lines.append("* ECHOEL: TIMING GUIDE ONLY. For exact sync, use Export Stems and place the rendered track WAV at the timeline start.")
            } else if event.followsTempo {
                lines.append("* ECHOEL: follows the song tempo; the source plays at another speed")
            }
            lines.append("")
        }
        let map = project.tempoMap
        for marker in project.allMarkers {
            let frame = (map.seconds(at: marker.tick) * rate.actual).rounded()
            guard frame.isFinite, frame >= 0, frame < Double(Int32.max) else { continue }
            lines.append("* LOC: \(timecode(start + Int(frame))) YELLOW \(clean(marker.name, fallback: "Marker"))")
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// One line of text: no line breaks, at most 128 characters, a fallback when nothing is left.
    static func clean(_ text: String, fallback: String) -> String {
        let flat = text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return flat.isEmpty ? fallback : String(flat.prefix(128))
    }
}
