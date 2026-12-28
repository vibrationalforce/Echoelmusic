import Foundation

/// An editable shooting script assembled on the device from the author's own words.
public struct FilmBriefDraft: Equatable, Sendable {
    public enum Origin: Equatable, Sendable { case typedText }
    public var origin: Origin { .typedText }
    public let storyboard: FilmStoryboard

    public static let initialStoryboard = FilmStoryboard(title: "Untitled Film", continuity: "", shots: [
        .init(title: "Opening", visual: "", narration: "", durationSeconds: 5)
    ])

    /// A fallback can fill the starter. Replacing work or media needs the author's explicit choice.
    public static func canUseTextFallback(over current: FilmStoryboard, hasAttachments: Bool) -> Bool {
        !hasAttachments && current == initialStoryboard
    }

    /// What the author saw when requesting a replacement. Keep file references only.
    public struct Snapshot: Equatable, Sendable {
        public let document: Int
        public let board: FilmStoryboard
        public let brief: String
        public let pictures: [Int: URL]
        public let takes: [Int: MediaID]
        public let offsets: [Int: Int]

        public init(document: Int, board: FilmStoryboard, brief: String,
                    pictures: [Int: URL], takes: [Int: MediaID], offsets: [Int: Int]) {
            self.document = document
            self.board = board
            self.brief = brief
            self.pictures = pictures
            self.takes = takes
            self.offsets = offsets
        }

        public var canFillAutomatically: Bool {
            FilmBriefDraft.canUseTextFallback(over: board, hasAttachments: !pictures.isEmpty || !takes.isEmpty || !offsets.isEmpty)
        }
    }

    public enum Failure: String, LocalizedError {
        case empty = "Write at least one line for the storyboard."
        case length = "Use up to 1,200 characters for the film brief."
        case layout = "Shorten the text or surrounding whitespace so that it fits eight shots of 800 UTF-8 bytes each."
        public var errorDescription: String? { rawValue }
    }

    /// Explicit lines take precedence over sentence breaks. The visual directions, joined in
    /// order without a separator, reproduce the complete original brief including punctuation
    /// and whitespace. No narration is invented. The initial five-second shots are editable.
    public static func make(from brief: String) throws -> Self {
        try Task.checkCancellation()
        guard brief.utf8.prefix(6_401).count <= 6_400 else { throw Failure.layout }
        let content = brief.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { throw Failure.empty }
        guard content.count <= 1_200 else { throw Failure.length }

        let explicitLines = content.contains(where: \.isNewline)
        let endings: Set<Character> = [".", "!", "?", "…", "。", "！", "？"]
        let closers: Set<Character> = ["\"", "'", "”", "“", "’", "»", "«", "›", ")", "]"]
        var starts = [brief.startIndex]
        var sawText = false, gap = false, newline = false, endsSentence = false
        for i in brief.indices {
            let c = brief[i]
            if c.isWhitespace {
                gap = true
                if c.isNewline { newline = true }
            } else {
                if sawText && gap && (newline || (!explicitLines && endsSentence)) { starts.append(i) }
                if !closers.contains(c) { endsSentence = endings.contains(c) }
                sawText = true
                gap = false
                newline = false
            }
        }
        starts.append(brief.endIndex)
        var parts = [Substring]()
        do {
            for (start, end) in zip(starts, starts.dropFirst()) {
                parts += try fitted(brief[start..<end], preferWords: true)
            }
        } catch Failure.layout {
            // A long run of whitespace between lines may have to span both adjoining shots.
            parts = try fitted(brief[...], preferWords: false)
        }
        // Fit many short sentences into eight shots without dropping any. Adjacent pieces
        // of the same String can be joined as one slice, without rewriting the text.
        while parts.count > 8 {
            try Task.checkCancellation()
            var candidate: Int?, shortest = 801
            for i in 0..<(parts.count - 1) {
                let size = parts[i].utf8.count + parts[i + 1].utf8.count
                if size < shortest { shortest = size; candidate = i }
            }
            guard let i = candidate else {
                parts = try fitted(brief[...], preferWords: false)
                break
            }
            parts[i] = brief[parts[i].startIndex..<parts[i + 1].endIndex]
            parts.remove(at: i + 1)
        }
        guard parts.count <= 8 else { throw Failure.layout }
        let shots: [FilmStoryboard.Shot] = parts.enumerated().map { index, text in
            let label = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return .init(title: label.utf8.count <= 120 ? label : "Shot \(index + 1)",
                         visual: String(text), narration: "", durationSeconds: 5)
        }
        let board = FilmStoryboard(title: shots[0].title, continuity: "", shots: shots)
        try board.validate()
        try Task.checkCancellation()
        return Self(storyboard: board)
    }

    private static func fitted(_ text: Substring, preferWords: Bool) throws -> [Substring] {
        var rest = text
        var pieces = [Substring]()
        while rest.utf8.count > 800 {
            try Task.checkCancellation()
            guard let lastText = rest.lastIndex(where: { !$0.isWhitespace }) else { throw Failure.layout }
            var end = rest.startIndex, wordEnd: String.Index?
            var bytes = 0, hasText = false
            // Leave a visible grapheme in the next shot, even if the brief ends in spaces.
            while end < lastText {
                let ch = rest[end], size = ch.utf8.count
                guard bytes + size <= 800 else { break }
                bytes += size
                if !ch.isWhitespace { hasText = true }
                end = rest.index(after: end)
                if hasText && ch.isWhitespace { wordEnd = end }
            }
            guard hasText else { throw Failure.layout }
            let cut = preferWords ? (wordEnd ?? end) : end
            pieces.append(rest[..<cut])
            rest = rest[cut...]
        }
        guard rest.contains(where: { !$0.isWhitespace }) else { throw Failure.layout }
        pieces.append(rest)
        return pieces
    }
}
