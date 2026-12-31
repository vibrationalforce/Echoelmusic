import Foundation

/// The score for a finger and for VoiceOver.
extension Score {
    /// One bar of a part as it is read aloud: "Bar 3, 3/4. C4 quarter, E♭4 and G4 half, tied."
    public func spoken(bar: Int, part: Int) -> String {
        guard bars.indices.contains(bar), parts.indices.contains(part) else { return "" }
        let part = parts[part], signature = bars[bar].signature
        var text = "Bar \(bar + 1)" + (bars[bar].showsSignature ? ", \(signature.numerator)/\(signature.denominator)." : ".")
        for (index, staff) in part.staves.enumerated() {
            if part.staves.count > 1 { text += index == 0 ? " Upper staff:" : " Lower staff:" }
            for (place, voice) in staff.bars[bar].enumerated() {
                if place > 0 { text += " Voice \(place + 1):" }
                text += " " + voice.items.map { Self.spoken($0, isPercussion: part.isPercussion) }.joined(separator: ", ") + "."
            }
        }
        return text
    }

    private static func spoken(_ item: Item, isPercussion: Bool) -> String {
        guard let value = item.value else { return "rest" }
        let length = (item.tuplet == nil ? "" : "triplet ") + (value.dotted ? "dotted " : "") + name(of: value.kind)
        guard !item.isRest else { return length + " rest" }
        let notes = item.heads.map { isPercussion ? PercussionPlace.of($0.sounding).name : $0.name }
        let joined = notes.count < 2 ? notes.joined() : notes.dropLast().joined(separator: ", ") + " and " + (notes.last ?? "")
        return joined + " " + length + (item.heads.contains(where: \.tiedOn) ? ", tied" : "")
    }

    private static func name(of kind: WrittenValue.Kind) -> String {
        switch kind {
        case .breve: "double whole"
        case .whole: "whole"
        case .half: "half"
        case .quarter: "quarter"
        case .eighth: "eighth"
        case .sixteenth: "sixteenth"
        case .thirtySecond: "thirty-second"
        case .sixtyFourth: "sixty-fourth"
        }
    }
}

extension Score.Head {
    /// The written note: D4 for a sounding C4 on a B♭ clarinet.
    public var name: String {
        let letter = ["C", "D", "E", "F", "G", "A", "B"][written.letter.rawValue]
        return letter + String(repeating: written.accidental < 0 ? "♭" : "♯", count: abs(written.accidental)) + "\(octave)"
    }
}

extension ScorePages {
    /// The place one bar takes on its page.
    public struct BarSpot: Equatable, Sendable, Identifiable {
        public let bar: Int
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double
        public var id: Int { bar }
    }
}

extension ScorePages.Page {
    /// The head a finger at `x`, `y` means: the nearest one no further away than `reach`.
    public func head(nearX x: Double, y: Double, within reach: Double) -> ScorePages.HeadSpot? {
        func distance(_ head: ScorePages.HeadSpot) -> Double { (head.x - x) * (head.x - x) + (head.y - y) * (head.y - y) }
        guard x.isFinite, y.isFinite, let nearest = heads.min(by: { distance($0) < distance($1) }),
              distance(nearest) <= reach * reach else { return nil }
        return nearest
    }

    /// The bars on the page with the place each takes, for reading them one by one.
    public func bars(of score: Score) -> [ScorePages.BarSpot] {
        systems.flatMap { system in
            system.bars.compactMap { bar in
                guard score.bars.indices.contains(bar), let from = system.x(at: score.bars[bar].start), let to = system.x(at: score.bars[bar].end) else { return nil }
                return ScorePages.BarSpot(bar: bar, x: from, y: system.top, width: Swift.max(to - from, 1), height: system.bottom - system.top)
            }
        }
    }
}

extension PartNotation {
    /// Common transposing instruments, by what they sound below or above the page.
    public static let transpositions: [(name: String, semitones: Int)] = [
        ("Concert Pitch", 0), ("B♭ Clarinet, Trumpet, Soprano Sax", -2), ("A Clarinet", -3), ("F Horn", -7), ("E♭ Alto Sax", -9),
        ("Guitar, Double Bass", -12), ("B♭ Tenor Sax, Bass Clarinet", -14), ("E♭ Baritone Sax", -21), ("Piccolo", 12), ("Glockenspiel", 24),
    ]
}
