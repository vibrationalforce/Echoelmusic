import Foundation

/// Local settings for an editable film preview. There is deliberately no song
/// command, model tool, media URL, render or publishing action in this request.
public struct ReelRequest: Hashable, Sendable {
    public var variants = 3
    public var bars = 8
    public var useVideo = false
    public var pace: BeatMontage.Pace = .bar
    public var hook = ""
    public var lyrics = true

    public init() {}

    /// Interpret a small English/German vocabulary in typed or transcribed
    /// directions. A normal musical cue continues through its own planner.
    public static func parse(_ direction: String) -> Self? {
        guard direction.utf8.count <= EchoelAIWire.maximumRequestBytes else { return nil }
        var result = Self()
        // Text inside quotes is display copy, never a direction. A quoted
        // track name or a number in a title cannot change the edit.
        let quotes = CharacterSet(charactersIn: "\"“”„«»")
        let pieces = direction.components(separatedBy: quotes)
        let instruction = pieces.indices.filter { $0.isMultiple(of: 2) }.map { pieces[$0] }.joined(separator: " ")
        let words = instruction.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let tokens = " " + words.joined(separator: " ") + " "
        func has(_ phrases: String...) -> Bool { phrases.contains { tokens.contains(" " + $0 + " ") } }
        guard has("reel", "reels", "beatreels", "shorts", "youtube short", "reelvarianten"),
              !has("tape reel", "reel to reel", "no reels", "kein reel", "keine reels") else { return nil }

        if has("reel", "youtube short") { result.variants = 1 }
        let numbers = ["one": 1, "ein": 1, "eine": 1, "two": 2, "zwei": 2, "three": 3, "drei": 3,
                       "four": 4, "vier": 4, "eight": 8, "acht": 8, "sixteen": 16, "sechzehn": 16]
        func number(_ index: Int) -> Int? { numbers[words[index]] ?? Int(words[index]) }
        let measures = ["bar", "bars", "takt", "takte", "takten"]
        for i in words.indices where i > 0 && measures.contains(words[i]) {
            if i > 1, ["every", "alle"].contains(words[i - 2]) { continue }
            if let bars = number(i - 1), [4, 8, 16].contains(bars) {
                result.bars = bars
                break
            }
        }
        let versions = ["varianten", "variants", "versions", "versionen", "reelvarianten"]
        let counts = ["reel", "reels", "beatreels", "shorts"] + versions
        for index in words.indices where counts.contains(words[index]) && index > 0 {
            var n = index - 1
            if n > 0, ["beat", "beatgenaue", "youtube", "instagram"].contains(words[n]) { n -= 1 }
            // "Two 16-bar Reels" has separate counts for output and duration.
            if n >= 2, measures.contains(words[n]), number(n - 1) != nil { n -= 2 }
            if let count = number(n) {
                result.variants = min(3, max(1, count))
                if versions.contains(words[index]) { break }
            }
        }
        if has("every two bars", "every 2 bars", "every other bar", "alle zwei takte", "alle 2 takte", "jeden zweiten takt") {
            result.pace = .twoBars
        } else if has("half bar", "half bars", "halben takt", "halbe takte", "halbtakt") {
            result.pace = .halfBar
        } else if has("each beat", "every beat", "per beat", "beat by beat", "jeden beat", "jedem beat", "pro beat") {
            result.pace = .beat
        }
        result.lyrics = !has("without lyrics", "no lyrics", "lyrics off", "ohne lyrics", "keine lyrics",
                             "lyrics aus", "ohne untertitel", "without subtitles", "no subtitles", "instrumental")
        result.useVideo = has("montage", "videomontage", "video aus arrange", "videos aus arrange", "mit video", "mit videos",
                              "mit meinen videos", "arranged video", "with video", "with footage", "my footage")
            && !has("field only", "nur field", "ohne video", "ohne montage", "keine montage", "kein video",
                    "keine videomontage", "ohne videomontage", "no arranged video", "without arranged video",
                    "without video", "without footage", "no video", "no montage", "without montage")
        for i in pieces.indices where !i.isMultiple(of: 2) && i + 1 < pieces.count {
            let previous = pieces[i - 1].lowercased().split { !$0.isLetter }.last
            guard previous == "hook" else { continue }
            let copy = Subtitles.normalized(pieces[i])
            if copy.count <= 72, copy.utf16.count <= 288 { result.hook = copy }
            break
        }
        return result
    }
}
