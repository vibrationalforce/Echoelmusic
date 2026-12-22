import Foundation

/// Two independent text lanes on the local movie clock. A title never displaces a lyric.
/// The renderer may ask for any frame, more than once or in reverse order.
public struct ReelTextTrack: Hashable, Sendable {
    public enum Role: Hashable, Sendable { case hook, lyric, closing }

    public struct Line: Hashable, Sendable {
        public let text: String
        public let role: Role
        public let start: Double
        public let end: Double
    }

    public let lyrics: [Line]
    public let hook: Line?
    public let closing: Line?

    init(cues: [SubtitleCue], hook: String, closing: String, in project: Project, range: ClosedRange<Tick>) throws {
        let map = project.tempoMap
        let meter = project.meterMap
        let origin = map.seconds(at: range.lowerBound)
        let duration = map.seconds(at: range.upperBound) - origin
        let first = meter.bar(at: range.lowerBound)
        let last = meter.bar(at: range.upperBound) - 1
        let hookEnd = min(3, map.seconds(at: meter.tick(ofBar: first + 1)) - origin)
        let closingStart = max(duration - 3, map.seconds(at: meter.tick(ofBar: last)) - origin)
        self.hook = try Self.title(hook, role: .hook, start: 0, end: hookEnd)
        self.closing = try Self.title(closing, role: .closing, start: closingStart, end: duration)
        lyrics = try cues.map { cue in
            try Task.checkCancellation()
            guard cue.text.utf16.count <= 340, Subtitles.isValidText(cue.text) else { throw ReelCampaign.Failure.lyrics }
            let start = map.seconds(at: cue.start) - origin
            let end = map.seconds(at: cue.end) - origin
            // A word between two frame boundaries would disappear from the burned movie.
            guard ceil(start * 30) / 30 < end else { throw ReelCampaign.Failure.shortCue }
            return Line(text: cue.text, role: .lyric, start: start, end: end)
        }
    }

    private static func title(_ text: String, role: Role, start: Double, end: Double) throws -> Line? {
        guard text.utf16.count <= 288 else { throw ReelCampaign.Failure.title }
        let value = Subtitles.normalized(text)
        guard !value.isEmpty else { return nil }
        guard value.count <= 72 else { throw ReelCampaign.Failure.title }
        return Line(text: value, role: role, start: start, end: end)
    }

    public func text(at seconds: Double) -> Line? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        var a = 0, b = lyrics.count
        while a < b {
            let i = a + (b - a) / 2
            if lyrics[i].end <= seconds { a = i + 1 } else { b = i }
        }
        guard a < lyrics.count, lyrics[a].start <= seconds else { return nil }
        return lyrics[a]
    }

    public func banner(at seconds: Double) -> Line? {
        if let hook, seconds >= hook.start, seconds < hook.end { return hook }
        if let closing, seconds >= closing.start, seconds < closing.end { return closing }
        return nil
    }
}
