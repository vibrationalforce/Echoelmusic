import Foundation

/// A proposal for an excerpt of the arranged film. Nothing here changes the song,
/// opens media, transcribes audio, or interprets a marker as an instruction.
public enum MusicClipPlan {
    public struct Brief: Equatable, Sendable {
        public var seconds = 30
        public var frame = VideoExportPlan.Shape.vertical
        public var variants = 3
        /// Clips start where subtitles contain the words typed in Studio. The words are never
        /// part of a brief.
        public var searchesCaptions = false

        public init() {}

        public static let shapes: [VideoExportPlan.Shape] = [.vertical, .square, .portrait, .landscape]
        public static let byteLimit = 1024

        public enum Failure: String, LocalizedError {
            case invalid = "Choose a Music Clips JSON brief with a supported length, frame and one to three clips."
            case wordless = "Type the words to find in the subtitles."
            public var errorDescription: String? { rawValue }
        }

        fileprivate var valid: Bool {
            VideoExportPlan.shortFormSeconds.contains(Double(seconds)) &&
                Self.shapes.contains(frame) && (1...3).contains(variants)
        }

        /// Narrow, flat data exchange with the private assistant. No source path, URL,
        /// free text, executable action, destination or permission can travel with it.
        public static func read(_ data: Data) throws -> Self {
            struct Request: Decodable {
                let kind: String
                let seconds: Int
                let frame: String
                let variants: Int
            }
            // Only four keys and two string values are permitted. JSONDecoder alone
            // can silently collapse duplicate keys. Bound the raw string tokens too.
            guard data.count <= byteLimit, data.filter({ $0 == 0x22 }).count == 12,
                  let request = try? JSONDecoder().decode(Request.self, from: data),
                  ["echoel.reel.v1", "echoel.reel.captions.v1"].contains(request.kind),
                  let frame = shapes.first(where: { $0.title == request.frame }) else { throw Failure.invalid }
            var brief = Self()
            brief.seconds = request.seconds
            brief.frame = frame
            brief.variants = request.variants
            brief.searchesCaptions = request.kind == "echoel.reel.captions.v1"
            guard brief.valid else { throw Failure.invalid }
            return brief
        }
    }

    public enum Anchor: Equatable, Sendable {
        case marker(String), playhead, pictureCut, onset, footage
        /// The subtitle that holds the words, or the subtitles they run through.
        case caption(String)
    }

    public struct Clip: Equatable, Sendable {
        public let range: ClosedRange<Tick>
        public let firstBar: Int64
        public let lastBar: Int64
        public let seconds: Double
        public let anchor: Anchor
        public let shots: Int
        public let cues: Int
    }

    /// One place where the words are shown, from the first subtitle they touch to the last.
    public struct CaptionMatch: Equatable, Sendable {
        public let start: Tick
        public let end: Tick
        public let text: String
    }

    /// Every place where the subtitles say the words, in one subtitle or running on into the next.
    /// Whole words in the order typed. Case, accents and punctuation do not matter.
    public static func captionMatches(in project: Project, words phrase: String) -> [CaptionMatch] {
        let wanted = words(of: phrase)
        guard let first = wanted.first else { return [] }
        let cues = project.subtitles
        let said = cues.indices.flatMap { cue in words(of: cues[cue].text).map { (word: $0, cue: cue) } }
        guard said.count >= wanted.count else { return [] }
        return (0...said.count - wanted.count).compactMap { from in
            guard said[from].word == first,
                  wanted.indices.allSatisfy({ said[from + $0].word == wanted[$0] }) else { return nil }
            let through = said[from].cue...said[from + wanted.count - 1].cue
            return CaptionMatch(start: cues[through.lowerBound].start, end: cues[through.upperBound].end,
                                text: cues[through].map(\.text).joined(separator: " "))
        }
    }

    /// Why there is no proposal, with the next step to take.
    public static func reasonForNone(in project: Project, brief: Brief, words: String = "") -> String {
        guard brief.searchesCaptions else {
            return "No complete excerpt fits. Check for an unmuted video in Arrange, choose a shorter target or check subtitle boundaries."
        }
        if project.subtitles.isEmpty {
            return "This song has no subtitles yet. Hold an audio or video part and choose Transcribe… to make them from its speech."
        }
        guard let match = captionMatches(in: project, words: words).first else {
            return "No subtitle says these words. No other excerpt was chosen instead."
        }
        return "The subtitles say “\(match.text)”, but no excerpt shows that whole. Check for an unmuted video there in Arrange or choose another target length."
    }

    /// The words of a line as the search compares them. Scripts written without spaces give one
    /// word per character, so a phrase is found inside a longer line there too.
    private static func words(of text: String) -> [String] {
        var out: [String] = [], word = ""
        func close() {
            if !word.isEmpty { out.append(word) }
            word = ""
        }
        // ß as ss is said here, because not every platform's folding does it.
        let plain = text.lowercased().replacingOccurrences(of: "ß", with: "ss")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        for character in plain {
            if let scalar = character.unicodeScalars.first?.value, unspaced.contains(where: { $0.contains(scalar) }) {
                close()
                out.append(String(character))
            } else if character.isLetter || character.isNumber {
                word.append(character)
            } else {
                close()
            }
        }
        close()
        return out
    }

    /// Thai, Lao, Burmese, Khmer, kana and Han.
    private static let unspaced: [ClosedRange<UInt32>] = [
        0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x3040...0x30FF, 0x31F0...0x31FF,
        0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x2_0000...0x3_FFFF
    ]

    /// The range is half-open in playback, just like VideoExportPlan.program.
    /// Rank named musical landmarks first. Preserve a bar of lead-in to drops
    /// and breaks when possible. Silence and quiet passages are never removed.
    /// With `brief.searchesCaptions`, only places that show `words` whole, or nothing.
    public static func propose(in project: Project, brief: Brief, words: String = "", playhead: Tick,
                               hits: [MediaID: Hits.FileHits] = [:]) throws -> [Clip] {
        try Task.checkCancellation()
        guard brief.valid else { throw Brief.Failure.invalid }
        guard !brief.searchesCaptions || !Self.words(of: words).isEmpty else { throw Brief.Failure.wordless }
        let program = try VideoPlan.program(of: project, checkpoint: Task.checkCancellation)
        guard !program.isEmpty else { return [] }
        let meter = project.meterMap
        let map = project.tempoMap
        let target = Double(brief.seconds)
        let limit = MusicalTime.maximumTick
        var suggestions: [Clip] = []
        var visited = Set<Tick>()
        let cues = project.subtitles

        // Binary bounds keep a long show with thousands of cues out of a nested scan.
        func index<T>(in values: [T], before: (T) -> Bool) -> Int {
            var low = 0, high = values.count
            while low < high {
                let mid = low + (high - low) / 2
                if before(values[mid]) { low = mid + 1 } else { high = mid }
            }
            return low
        }

        // Divide the visible cut list into uninterrupted runs once. Never bridge
        // a picture gap, splice a pause or promote material from a muted track.
        let epsilon = 0.5 / MediaFile.videoTimeBase
        var ends = Array(repeating: 0.0, count: program.count)
        for i in program.indices.reversed() {
            let end = program[i].songEnd
            ends[i] = i + 1 < program.count && program[i + 1].songSeconds <= end + epsilon ? ends[i + 1] : end
        }

        func offer(_ start: Tick, _ anchor: Anchor, including point: Tick? = nil, through last: Tick = 0) {
            guard start >= 0, start < limit, suggestions.count < brief.variants,
                  !visited.contains(start), meter.isBarLine(start) else { return }
            let from = map.seconds(at: start)
            let first = index(in: program) { $0.songEnd <= from + epsilon }
            guard first < program.count, program[first].songSeconds <= from + epsilon else { return }
            let atTarget = min(limit, map.tick(atSeconds: from + target))
            let earlier = meter.barStart(at: atTarget)
            let later = earlier + meter.ticksPerBar(at: earlier)
            // Closest in elapsed seconds, including across tempo ramps. A tie
            // favours the longer clip. Allow the other edge when it fits better
            // around speech or the end of the footage.
            let boundaries = [later, earlier].sorted {
                let a = abs(map.seconds(at: $0) - from - target)
                let b = abs(map.seconds(at: $1) - from - target)
                return a == b ? $0 > $1 : a < b
            }
            for end in boundaries where end > start && end <= limit {
                let to = map.seconds(at: end)
                let duration = to - from
                guard duration > 0, duration <= MusicClipTiming.maximumSeconds, to <= ends[first] + epsilon,
                      point.map({ start <= $0 && $0 < end }) ?? true, last <= end,
                      !suggestions.contains(where: { $0.range.lowerBound < end && start < $0.range.upperBound })
                else { continue }
                let cueIndex = index(in: cues) { $0.end <= start }
                let cueEnd = index(in: cues) { $0.start < end }
                if cueIndex < cueEnd && (cues[cueIndex].start < start || cues[cueEnd - 1].end > end) { continue }
                let last = index(in: program) { $0.songSeconds < to - epsilon }
                guard last > first else { continue }
                suggestions.append(Clip(range: start...end, firstBar: meter.bar(at: start) + 1,
                                        lastBar: meter.bar(at: end), seconds: duration, anchor: anchor,
                                        shots: last - first, cues: cueEnd - cueIndex))
                visited.insert(start)
                return
            }
            if point == nil { visited.insert(start) }
        }

        if brief.searchesCaptions {
            for match in captionMatches(in: project, words: words) where suggestions.count < brief.variants {
                try Task.checkCancellation()
                // Open on the bar where the words begin. Go back bar by bar while the end of the
                // picture or an earlier subtitle stands in the way and the words still fit.
                // Clips never overlap, so words a clip already shows give no second one.
                let count = suggestions.count
                var start = meter.barStart(at: match.start)
                while suggestions.count == count,
                      map.seconds(at: match.end) - map.seconds(at: start) <= MusicClipTiming.maximumSeconds {
                    offer(start, .caption(match.text), including: match.start, through: match.end)
                    guard start > 0 else { break }
                    start = meter.barStart(at: start - 1)
                }
            }
            return suggestions
        }

        let landmarks: Set<String> = ["drop", "break", "breakdown", "hook", "chorus", "refrain"]
        func musical(_ marker: Marker) -> Bool {
            marker.name.lowercased().split(whereSeparator: { !$0.isLetter }).contains { landmarks.contains(String($0)) }
        }
        let markers = project.markers
        for marker in markers where musical(marker) {
            try Task.checkCancellation()
            let bar = meter.bar(at: marker.tick)
            if bar > 0 { offer(meter.tick(ofBar: bar - 1), .marker(marker.name), including: marker.tick) }
            offer(meter.barStart(at: marker.tick), .marker(marker.name), including: marker.tick)
            if suggestions.count == brief.variants { return suggestions }
        }
        if playhead >= 0 && playhead < limit { offer(meter.barStart(at: playhead), .playhead, including: playhead) }
        for marker in markers where !musical(marker) {
            offer(meter.barStart(at: marker.tick), .marker(marker.name), including: marker.tick)
        }
        if suggestions.count == brief.variants { return suggestions }

        // Use only events actually visible in the selected source span, accounting
        // for slip edits and other tracks covering it. Audio hits are timing hints.
        // No camera sound is added to the mix.
        for kind in [Hits.Hit.Kind.cut, .sound] {
            for (i, shot) in program.enumerated() {
                try Task.checkCancellation()
                if kind == .cut, i > 0, abs(program[i - 1].songEnd - shot.songSeconds) <= epsilon {
                    offer(meter.barStart(at: map.tick(atSeconds: shot.songSeconds + epsilon)), .pictureCut)
                }
                guard let found = hits[shot.media] else { continue }
                let events = kind == .cut ? found.cuts : found.sounds
                let first = index(in: events) { $0 < shot.fileSeconds }
                for event in events[first...] {
                    guard event < shot.fileSeconds + shot.duration else { break }
                    try Task.checkCancellation()
                    let tick = map.tick(atSeconds: shot.songSeconds + (event - shot.fileSeconds) + epsilon)
                    offer(meter.barStart(at: tick), kind == .cut ? .pictureCut : .onset, including: tick)
                    if suggestions.count == brief.variants { return suggestions }
                }
            }
        }

        // With no analysis, or for a single long take, keep evenly spaced starts
        // on the grid. Skip over accepted windows and gaps without sampling frames.
        for i in program.indices where i == 0 || program[i].songSeconds > program[i - 1].songEnd + epsilon {
            try Task.checkCancellation()
            let firstTick = max(0, map.tick(atSeconds: program[i].songSeconds + epsilon))
            var start = meter.nextBarLine(atOrAfter: firstTick)
            while start < limit && map.seconds(at: start) < ends[i] {
                try Task.checkCancellation()
                offer(start, .footage)
                if suggestions.count == brief.variants { return suggestions }
                let next = start + meter.ticksPerBar(at: start)
                start = suggestions.first { $0.range.lowerBound <= start && start < $0.range.upperBound }?.range.upperBound ?? next
            }
        }
        return suggestions
    }
}
