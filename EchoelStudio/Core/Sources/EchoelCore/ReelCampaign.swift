import Foundation

/// A reviewed, bounded batch. Video, text and the mix are all derived from one immutable song.
/// The unsaved draft and the finished exports have no representation in the song format.
public struct ReelCampaign: Sendable {
    public enum Lyrics: Hashable, Sendable {
        case off, subtitles, bars(String)
    }

    public struct Settings: Equatable, Sendable {
        public var bars = 8
        public var pace: BeatMontage.Pace = .bar
        public var useVideo = false
        public var fit = VideoExportPlan.Fit.fill
        public var lyrics = Lyrics.subtitles
        public var hooks = ["", "", ""]
        public var closing = ""
        public var look = FieldLookPreset.prism
        public var material = FieldVoxelMaterial()
        public var compareHooks = false
        public init() {}
    }

    public enum Failure: String, LocalizedError {
        case settings = "Choose 4, 8 or 16 bars, one to three versions and a Field look for video."
        case mix = "The arrangement ends before the reel. Choose fewer bars or an earlier start."
        case title = "Keep each opening and closing line within 72 characters."
        case duplicate = "For a hook comparison, give each version a different opening. One may be blank."
        case lyrics = "Use up to two lines of 42 characters per lyric cue. Shorten long words or lines."
        case bars = "Paste one line per bar. Leave a blank line for a rest and keep within the selected bars."
        case shortCue = "A lyric would fall between frames. Extend it in Subtitles or group the words into phrases."
        public var errorDescription: String? { rawValue }
    }

    public struct Version: Sendable {
        public let label: String
        public let look: FieldLookPreset
        public let choice: FieldLookChoice
        public let lettering: ReelTextTrack
        public let shots: [VideoPlan.Segment]
    }

    public let source: Project
    public let clip: MusicClipPlan.Clip
    public let versions: [Version]
    public let fit: VideoExportPlan.Fit
    public let srt: String
    public let vtt: String

    public init(in project: Project, playhead: Tick, settings: Settings) throws {
        try Task.checkCancellation()
        guard [4, 8, 16].contains(settings.bars), (1...3).contains(settings.hooks.count),
              settings.look.choice.allowsVideoOverlay, (0..<MusicalTime.maximumTick).contains(playhead)
        else { throw Failure.settings }
        let meter = project.meterMap
        let map = project.tempoMap
        let first = meter.bar(at: playhead)
        let after = first + Int64(settings.bars)
        let start = meter.tick(ofBar: first), end = meter.tick(ofBar: after)
        guard start < end, end <= MusicalTime.maximumTick, meter.bar(at: end) == after,
              meter.isBarLine(end) else { throw BeatMontage.Failure.range }
        let rate = MediaFile.videoTimeBase
        let seconds = ((map.seconds(at: end) * rate).rounded() - (map.seconds(at: start) * rate).rounded()) / rate
        guard seconds >= 1.0 / 3, seconds <= MusicClipTiming.maximumSeconds else { throw BeatMontage.Failure.range }
        let available = try LayerReelPlan.musicEnd(in: project, before: end)
        guard available + 1.0 / 48_000 >= map.seconds(at: end) else { throw Failure.mix }
        let range = start...end
        let cues = try Self.cues(in: project, range: range, lyrics: settings.lyrics, bars: settings.bars)
        try Subtitles.validate(cues)
        // The private copy is only an input to the existing subtitle formatters.
        var captionSource = project
        captionSource.subtitles = cues
        srt = Subtitles.srt(for: captionSource, within: range)
        vtt = Subtitles.vtt(for: captionSource, within: range)
        let looks = [settings.look] + [FieldLookPreset.deep, .aurora, .prism].filter { $0 != settings.look }
        var planned: [Version] = []
        var openings = Set<String>()
        for (index, hook) in settings.hooks.enumerated() {
            try Task.checkCancellation()
            let text = try ReelTextTrack(cues: cues, hook: hook, closing: settings.closing, in: project, range: range)
            if settings.compareHooks, !openings.insert(text.hook?.text ?? "").inserted { throw Failure.duplicate }
            let rotation = settings.compareHooks ? 0 : index
            let shots: [VideoPlan.Segment]
            if !settings.useVideo { shots = [] }
            else if settings.compareHooks, let previous = planned.first { shots = previous.shots }
            else {
                shots = try BeatMontage.program(in: project, range: range, pace: settings.pace, rotation: rotation)
            }
            planned.append(Version(label: ["A", "B", "C"][index], look: looks[rotation],
                                   choice: looks[rotation].choice(material: settings.material), lettering: text, shots: shots))
        }
        source = project
        fit = settings.fit
        versions = planned
        clip = MusicClipPlan.Clip(range: range, firstBar: first + 1, lastBar: after,
                                  seconds: seconds, anchor: .playhead,
                                  shots: planned.first?.shots.count ?? 0, cues: cues.count)
    }

    private static func cues(in project: Project, range: ClosedRange<Tick>, lyrics: Lyrics,
                             bars: Int) throws -> [SubtitleCue] {
        switch lyrics {
        case .off:
            return []
        case .subtitles:
            return try project.subtitles.filter { cue in
                guard cue.start < range.upperBound, cue.end > range.lowerBound else { return false }
                guard range.lowerBound <= cue.start, cue.end <= range.upperBound else { throw LayerReelPlan.Failure.caption }
                return true
            }
        case .bars(let words):
            guard words.utf16.count <= 6_000 else { throw Failure.bars }
            let rows = words.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
            let meter = project.meterMap
            let first = meter.bar(at: range.lowerBound)
            var cues: [SubtitleCue] = []
            for (i, row) in rows.enumerated() {
                let text = Subtitles.normalized(String(row))
                guard !text.isEmpty else { continue }
                guard i < bars else { throw Failure.bars }
                guard text.utf16.count <= 340, Subtitles.isValidText(text) else { throw Failure.lyrics }
                let bar = first + Int64(i)
                cues.append(SubtitleCue(start: meter.tick(ofBar: bar), end: meter.tick(ofBar: bar + 1), text: text))
            }
            guard !cues.isEmpty else { throw Failure.bars }
            return cues
        }
    }
}
