import Foundation

/// An editable sampler idea. Every cycle uses the song's quarter-note clock, even across a
/// bar line. No tempo event, meter change or sensor reading goes into the generated clip.
public struct WorldRhythm: Identifiable, Hashable, Sendable {
    public enum Part: String, CaseIterable, Sendable {
        case intro = "Intro"
        case groove = "Groove"
        case variation = "Variation"
        case fill = "Fill"
        case breakdown = "Break"
        case ending = "Ending"
        case phrase = "8 cycles"
    }

    public let id: String
    public let name: String
    public let region: String
    public let signature: TimeSignature
    public let groups: [Int]
    public var meter: String { "\(signature.numerator)/\(signature.denominator)" }
    public var length: Tick { MusicalTime.ticksPerBar(signature) }

    private static let step = MusicalTime.ticksPerQuarter / 4
    private let lead: [Character]
    private let reply: [Character]
    private let accents: Set<Int>
    private let cadence: Int

    /// A space marks each group, a dot a rest, and each cell a sixteenth. The written grouping
    /// drives both the accent map and the final turn, so a 2+2+3 fill has room for six strokes.
    private init(_ id: String, _ name: String, _ region: String, _ denominator: Int,
                 _ lead: String, _ reply: String) {
        self.id = id
        self.name = name
        self.region = region
        let widths = lead.split(separator: " ").map(\.count)
        let units = widths.map { $0 * denominator / 16 }
        groups = units
        signature = TimeSignature(units.reduce(0, +), denominator)
        self.lead = Array(lead.filter { $0 != " " })
        self.reply = Array(reply.filter { $0 != " " })
        var offset = 0
        var starts = Set<Int>()
        for width in widths {
            starts.insert(offset)
            offset += width
        }
        accents = starts
        cadence = offset - (widths.last ?? 0)
    }

    /// The marked strokes are landmarks. Lowercase letters are the softer answering hand.
    /// H high, M middle, S slap, T tek, D dum, R shaker, B bell, F frame.
    private static let pads: [Character: Int] = [
        "H": 60, "M": 61, "S": 62, "T": 63, "D": 64, "R": 65, "B": 66, "F": 67,
        "h": 60, "m": 61, "s": 62, "t": 63, "d": 64, "r": 65, "b": 66, "f": 67
    ]

    private static let turns: [[Character]] = [Array("ShMsHm"), Array("TmHsMh"), Array("FhSmHs")]
    private static let ornaments: [Character] = ["s", "m", "h"]

    /// Repeating a proposal gives identical timing, pitches and dynamics but fresh document IDs.
    /// Strength controls the answering hand and timing. Zero plays the written pattern straight.
    public func clip(part: Part = .groove, seed: UInt64 = 0, strength: Double = 0.5) -> Clip {
        let amount = strength.isFinite ? min(1, max(0, strength)) : 0
        let isBreak = id == Self.breakBeat.id
        // Delay alternating sixteenths together, keeping kick and hat aligned. At full
        // feel the 24-tick shuffle plus two opposing 10-tick offsets uses 44 of the
        // 48 ticks between gates. Repeated slaps stay separate across the loop seam.
        let shuffle = isBreak ? Tick(24 * amount) : 0
        let spread = Tick((isBreak ? 10.0 : 14.0) * amount)
        let form: [Part] = part == .phrase
            ? [.intro, .groove, .variation, .fill, .breakdown, .groove, .variation, .ending] : [part]
        var notes: [Note] = []
        for (index, section) in form.enumerated() {
            let start = Tick(index) * length
            var random = SplitMix64(seed: seed &+ UInt64(index))
            let turn = amount > 0 && section == .fill ? Int(random.next() % UInt64(Self.turns.count)) : 0
            for cell in lead.indices {
                let beat = start + Tick(cell) * Self.step + (cell.isMultiple(of: 2) ? 0 : shuffle)
                let strong = accents.contains(cell)
                let pair = strokes(at: cell, section: section, turn: turn, amount: amount, random: &random)
                for (hand, stroke) in [pair.0, pair.1].enumerated() {
                    guard let pitch = Self.pads[stroke] else { continue }
                    let soft = stroke.isLowercase
                    let anchor = strong || !soft
                    let nudge = anchor ? 0 : random.offset(within: spread)
                    let weight = isBreak && stroke == "s" ? 43 : (soft ? 59 : 95)
                    let accent = strong ? 12 : 0
                    let attack = weight + accent - hand * 14 + Int(random.offset(within: Tick(8 * amount)))
                    let velocity = section == .intro ? attack - 12 : attack
                    notes.append(Note(pitch: pitch, velocity: velocity, start: beat + nudge, length: Self.step * 4 / 5))
                }
            }
        }
        return Clip(name: "\(name) · \(part.rawValue)", length: Tick(form.count) * length,
                    notes: notes.sorted(by: Command.noteOrder))
    }

    private func strokes(at cell: Int, section: Part, turn: Int, amount: Double,
                         random: inout SplitMix64) -> (Character, Character) {
        let main = lead[cell]
        let counter: Character = reply.indices.contains(cell) ? reply[cell] : "."
        let strong = accents.contains(cell)
        switch section {
        case .intro:
            if id == Self.breakBeat.id { return (strong ? main : ".", counter) }
            if cell >= cadence { return (main, cell.isMultiple(of: 2) ? "R" : "r") }
            return (strong ? "F" : ".", counter)
        case .breakdown:
            return (cell == 0 ? "D" : ".", counter)
        case .ending where cell >= cadence:
            return cell == cadence ? ("D", "B") : (".", ".")
        case .fill where cell >= cadence:
            let roll = Self.turns[turn]
            let pickup = (cell - cadence) % roll.count
            let stroke: Character = cell == lead.count - 1 ? "T" : roll[pickup]
            return (stroke, cell == cadence ? "B" : ".")
        case .variation where !strong && !main.isUppercase:
            // Answer a gap before a group, or exchange a ghost between hands. Leave the downbeat,
            // the written landmarks and the counter-rhythm intact, even at maximum variation.
            let pickup = accents.contains(cell + 1) || cell == lead.count - 1
            if random.unit() < amount * (pickup ? 1 : 0.42) {
                let choices = Self.ornaments
                let answer = choices[Int(random.next() % UInt64(choices.count))]
                return (answer == main ? "." : answer, counter)
            }
        default:
            break
        }
        return (main, counter)
    }
}

extension WorldRhythm {
    /// Original two-hand studies inspired by the named grooves. The location is a musical
    /// reference, not a claim that one arrangement defines a tradition. No third-party loops.
    public static let defaultRhythm = WorldRhythm("aksak-7", "Aksak", "Balkans", 8,
                                                 "D..h T.m. F..sT.", "B.r. R..r B.r.r.")
    /// Two-step backbeat, displaced double kick and three ghost slaps. The same proposal
    /// can drive a personal sliced sample or a new kit reinforced by the built-in drums.
    public static let breakBeat = WorldRhythm("break-beat", "Break Beat", "Hamburg", 4,
                                             "D..s S..D .sD. S.s.", "r.R. r.Rr ..R. r.Rr")
    public static let library: [WorldRhythm] = [
        defaultRhythm,
        .init("aksak-9", "Aksak", "Anatolia", 8, "D... T..s D.m. T.h.S.", "R.r. B.r. R..r B.r.r."),
        .init("kopanitsa", "Kopanitsa", "Bulgaria", 8, "F..m T.h. D..sT. F.s. T..h", "B.r. R..r B.r.r. R.r. B.r."),
        .init("five", "Five steps", "Balkans", 8, "D.m. T.h.S.", "B.r. R..rR."),
        .init("syrto", "Syrto turn", "Greece", 8, "D..hS. T.m. F..T", "B.r.r. B.r. R..r"),
        .init("baladi", "Baladi", "Egypt", 4, "D.D. ..T. D... T...", "R..r B.r. R..r ..r."),
        .init("maqsum", "Maqsum", "Egypt", 4, "D.T. ..T. D... T...", "B.r. R..r ..r. R.r."),
        .init("malfuf", "Malfuf", "Levant", 4, "D..T ..T.", "R.r. B.r."),
        .init("samai-10", "Sama’i Thaqil", "West Asia", 8, "D..... T... D.D. T.....", "B..rR. r.r. B.r. R..rR."),
        .init("bandar", "Harbour six", "Persian Gulf", 8, "D.m.T. F.h.S.", "B..rR. ..r.Rr"),
        .init("atlas", "Atlas swing", "Morocco", 8, "F..hT. D.m.S.", "R.r.B. R.r.Br"),
        .init("bell-12", "Seven bell strokes", "West Africa", 8, "D..sM. F.h.S. D.m.h. F..sM.", "B...B. ..B.B. ..B... B...B."),
        .init("lagos", "Lagos offbeat", "Nigeria", 4, "F..h S.m. ..D. S..h", "..B. R..r B..r ..R."),
        .init("maputo", "Coastal crossbeat", "Mozambique", 8, "D.m.h. ..S.M. F..sT. ..D.h.", "B..r.. B..r.. B..r.. B..r.R"),
        .init("jozi", "Late log drum", "South Africa", 4, "F... ..mD F..h .D.m", "r.Rr ..R. r.Rr ..R."),
        .init("keherwa", "Keherwa pulse", "South Asia", 8, "D.h.M.T. F.h.D.s.", "B...r.r. R.r.r..r"),
        .init("dadra", "Dadra circle", "South Asia", 8, "D.T.h. F.T.m.", "B.r.r. R..rR."),
        .init("rupak", "Rupak turn", "South Asia", 8, "T.T.h. D.m. F.S.", "R.r.r. B.r. B..r"),
        .init("java", "Gong answer", "Indonesia", 4, "D..h ..M. F.m. .hS.", "B... r.B. R..r B..."),
        .init("festival", "Festival drums", "Japan", 4, "F.F. S..m F.h. D.S.", "B.r. r.R. B.r. r.R."),
        .init("seoul", "Rolling twelve", "Korea", 8, "D.T.s. F..hT. D.m.T. F.S.h.", "B.r.r. ..R.r. B...r. R..r.R"),
        .init("pacific", "Pacific answer", "Oceania", 8, "F.m.S. H..mT. F.m.S. H.T.h.", "B...r. R.r.r. B..r.R R.r..."),
        .init("melbourne", "Broken shuffle", "Australia", 4, "D..h S... .mD. S..m", "r.R. B..r ..R. r.B."),
        .init("clave", "Son clave 3–2", "Cuba", 4, "F..m ..S. D.m. ..S. F..h S.m. ..D. S...", "B..r ..B. r... B.r. ..r. B..r B... ..r."),
        .init("reggae", "One drop", "Jamaica", 4, "..h. ..m. D... .sT.", "..R. ..R. B.R. ..Rr"),
        .init("dancehall", "Dancehall skip", "Caribbean", 4, "D..S ..F. D..S ..Fh", "R.r. r.R. R..r ..R."),
        .init("second-line", "Second line", "New Orleans", 4, "F..s .mS. F.hS ..mS", "B.r. ..Rr R..r B.r."),
        .init("footwork", "Footwork cuts", "Chicago", 4, "D.D. S..m .D.D S.h.", "r.Rr B.r. ..R. r.B."),
        .init("electro", "Machine sync", "Detroit", 4, "D..m S..D ..F. S.h.", "R.r. ..B. R..r ..B."),
        .init("samba", "Surdo answer", "Brazil", 4, "F.h. D..s", "r.Rr r.B."),
        .init("baiao", "Baião turn", "Brazil", 4, "D..F T.D.", "R.rB R.r."),
        .init("cumbia", "Cumbia sway", "Colombia", 4, "D..h F.T. D..m F.S.", "..Rr ..Rr ..Rr ..Rr"),
        .init("chacarera", "Crossed six", "Argentina", 8, "F...M. D.h.S.", "B.r.R. ..B.r."),
        .init("two-step", "2-Step", "London", 4, "D..h S.D. ..F. S..m", "r.Rr ..R. r.Rr ..Rr"),
        .init("dnb", "Jungle cut", "United Kingdom", 4, "D..h S..m ..D. S.hs", "R.r. ..Rr R..r ..Rr"),
        .init("techno", "Hypnotic pulse", "Berlin", 4, "D... D..s D.m. D..h", "..Rr ..R. ..Rr .bR."),
        .init("seven", "Seven · night mix", "Hamburg", 8, "D..s H..m D.s.H.", "..R. B.r. ..R.Rr"),
        breakBeat
    ]
}
