import Foundation

/// A written note value: a power of two of the whole note, with or without a dot.
public struct WrittenValue: Hashable, Sendable {
    public enum Kind: Int, CaseIterable, Sendable {
        case breve, whole, half, quarter, eighth, sixteenth, thirtySecond, sixtyFourth

        public var ticks: Tick { (MusicalTime.ticksPerQuarter * 8) >> Tick(rawValue) }
    }

    public let kind: Kind
    public let dotted: Bool

    public init(_ kind: Kind, dotted: Bool = false) {
        self.kind = kind
        self.dotted = dotted
    }

    public var ticks: Tick { dotted ? kind.ticks * 3 / 2 : kind.ticks }

    /// Flags or beams: one for an eighth.
    public var flags: Int { Swift.max(0, kind.rawValue - Kind.quarter.rawValue) }

    /// The one value that lasts exactly `ticks`, nil where that takes a tie.
    public init?(ticks: Tick) {
        for kind in Kind.allCases {
            if ticks == kind.ticks { self.init(kind); return }
            if ticks == kind.ticks * 3 / 2 { self.init(kind, dotted: true); return }
        }
        return nil
    }
}

/// Reads played notes onto a grid and writes them as note values.
enum ScoreRhythm {
    // MARK: - Reading

    /// The stretch one grid is chosen for: a quarter, or an eighth where the signature counts eighths.
    private struct Cell {
        let start: Tick
        let end: Tick
        /// Its full length, longer than `end - start` where the bar ends inside it.
        let size: Tick

        init(at tick: Tick, meter: MeterMap) {
            let bar = meter.barStart(at: tick)
            let quarter = MusicalTime.ticksPerQuarter
            let denominator = meter.signature(at: tick).denominator
            size = denominator <= 4 ? quarter : denominator == 8 ? quarter / 2 : quarter / 4
            start = bar + (tick - bar) / size * size
            end = Swift.min(start + size, bar + meter.ticksPerBar(at: tick))
        }

        /// Straight steps from coarse to fine, then the triplets that fill the cell.
        var grids: [Tick] {
            var steps: [Tick] = [size, size / 2, size / 4, size / 8, size / 16].filter { $0 >= 60 }
            if end - start == size { steps += [size / 3, size / 6].filter { $0 >= 160 } }
            return steps
        }

        /// Whether one voice can hold all of these places: on straight values, or on the thirds of a
        /// bracket over the cell or over either half of it.
        func isWritable(_ ticks: [Tick]) -> Bool {
            let offsets = ticks.map { $0 - start }
            func isStraight(_ offset: Tick) -> Bool { offset % 60 == 0 }
            if offsets.allSatisfy(isStraight) { return true }
            guard end - start == size, size >= 480 else { return false }
            if offsets.allSatisfy({ $0 % (size / 3) == 0 }) || offsets.allSatisfy({ $0 % 160 == 0 }) { return true }
            guard size == 960 else { return false }
            return [offsets.filter { $0 < 480 }, offsets.filter { $0 > 480 }].allSatisfy { half in
                half.allSatisfy(isStraight) || half.allSatisfy { $0 % 160 == 0 }
            }
        }

        func place(_ tick: Tick, on grid: Tick) -> Tick {
            Swift.min(start + (tick - start + grid / 2) / grid * grid, end)
        }
    }

    /// The places in one cell that have to stand on one page together: a note's own start and end,
    /// or every stroke of the hands or of the feet.
    private struct Found {
        let cell: Cell
        var starts: [Tick] = []
        var ends: [Tick] = []
        var together: [[Tick]] = []
        var hands: [Tick] = []
        var feet: [Tick] = []

        mutating func strike(_ tick: Tick, foot: Bool) {
            if foot { feet.append(tick) } else { hands.append(tick) }
        }

        /// Every place stands exactly on a value or a triplet, also where two hands play different ones.
        var isExact: Bool { (together + [hands, feet]).allSatisfy(cell.isWritable) }
    }

    /// The notes on the values they are read as, and how many of them that moved. A cell in which
    /// everything stands exactly on a value or a triplet stays as it is, also three against four. A
    /// loosely played cell is read on the grid that moves its starts least, ends counting a quarter,
    /// finer grids and triplets having to earn it; a run in it that is exact on a finer value stays.
    static func read(_ notes: [Score.Played], meter: MeterMap, finest: Score.Finest, percussion: Bool)
        -> (notes: [Score.Played], rounded: Int) {
        var cells: [Tick: Found] = [:]
        for note in notes {
            let from = Cell(at: note.start, meter: meter)
            cells[from.start, default: Found(cell: from)].starts.append(note.start)
            if percussion {
                cells[from.start]?.strike(note.start, foot: PercussionPlace.isFoot(note.pitch))
                continue
            }
            let to = Cell(at: note.end, meter: meter)
            cells[to.start, default: Found(cell: to)].ends.append(note.end)
            if from.start == to.start {
                cells[from.start]?.together.append([note.start, note.end])
            } else {
                cells[from.start]?.together.append([note.start])
                cells[to.start]?.together.append([note.end])
            }
        }
        let readings = cells.mapValues { found -> (grid: Tick, exact: Tick) in
            let grid = grid(for: found.starts, found.ends, in: found.cell, finest: finest.ticks)
            return (grid, found.isExact ? 1 : run(in: found, beside: grid))
        }
        let grids = readings.mapValues(\.grid)
        func read(_ tick: Tick) -> Tick {
            let cell = Cell(at: tick, meter: meter)
            guard let reading = readings[cell.start] else { return tick }
            return (tick - cell.start) % reading.exact == 0 ? tick : cell.place(tick, on: reading.grid)
        }
        var rounded = 0
        var result = notes
        for index in notes.indices {
            let start = read(notes[index].start)
            result[index].start = start
            if percussion {
                // A stroke has no length of its own; `write` lets it last to the next one.
                result[index].end = start + 1
                if start != notes[index].start { rounded += 1 }
            } else {
                var end = read(notes[index].end)
                if end <= start {
                    // Too short for the grid: one step of the cell it is read in, which rounding may have made the next one.
                    let cell = Cell(at: start, meter: meter)
                    end = Swift.min(start + (grids[cell.start] ?? cell.size), cell.end)
                }
                result[index].end = end
                if start != notes[index].start || end != notes[index].end { rounded += 1 }
            }
        }
        return (result, rounded)
    }

    /// The value a run inside a loosely played cell stands on exactly, or `grid` when there is none:
    /// two places on 1/32 or three on 1/64 that `grid` does not hold, more than chance puts there.
    private static func run(in found: Found, beside grid: Tick) -> Tick {
        guard grid % 60 == 0 else { return grid }
        let places = (found.starts + found.ends).map { $0 - found.cell.start }.filter { $0 % grid != 0 }
        for (value, needed) in [(Tick(120), 2), (60, 3)] where grid % value == 0 && grid > value {
            if places.reduce(0, { $1 % value == 0 ? $0 + 1 : $0 }) >= needed { return value }
        }
        return grid
    }

    private static func grid(for starts: [Tick], _ ends: [Tick], in cell: Cell, finest: Tick) -> Tick {
        func distance(_ ticks: [Tick], _ grid: Tick) -> Tick {
            ticks.reduce(0) { $0 + abs(cell.place($1, on: grid) - $1) }
        }
        if let exact = cell.grids.first(where: { distance(starts, $0) == 0 && distance(ends, $0) == 0 }) { return exact }
        let quarter = MusicalTime.ticksPerQuarter
        func cost(_ grid: Tick) -> Tick {
            // What a finer grid has to save per start, in ticks: a triplet more than the straight value beside it.
            let effort: Tick = grid % 60 != 0 ? (grid >= quarter / 3 ? 30 : 60)
                : grid >= quarter ? 0 : grid >= quarter / 2 ? 10 : grid >= quarter / 4 ? 20 : 50
            return 4 * distance(starts, grid) + distance(ends, grid) + 4 * effort * Tick(Swift.max(starts.count, 1))
        }
        // A triplet is written with the value its bracket holds: 320 ticks as an eighth, 160 as a sixteenth.
        let allowed = cell.grids.filter { ($0 % 60 == 0 ? $0 : $0 * 3 / 2) >= finest }
        return allowed.min { cost($0) < cost($1) } ?? cell.size
    }

    // MARK: - Writing

    private struct Chord {
        let start: Tick
        var end: Tick
        var heads: [Score.Head]
    }

    /// The bars of one staff: notes that start and end together are a chord, chords that overlap go to
    /// different voices, and each voice is written bar by bar with ties and rests.
    static func write(_ notes: [(note: Score.Played, head: Score.Head)], bars: [Score.Bar], meter: MeterMap,
                      percussion: Bool) -> [[Score.Voice]] {
        let voices = percussion ? drumVoices(notes, bars: bars) : self.voices(chords(notes), meter: meter)
        var result = Array(repeating: [Score.Voice](), count: bars.count)
        for (index, chords) in voices.enumerated() {
            var next = 0
            for bar in bars {
                while next < chords.count, chords[next].end <= bar.start { next += 1 }
                var inside: [Chord] = []
                var scan = next
                while scan < chords.count, chords[scan].start < bar.end { inside.append(chords[scan]); scan += 1 }
                guard !inside.isEmpty || index == 0 else { continue }
                var items = items(inside, in: bar)
                beam(&items, in: bar)
                result[bar.index].append(Score.Voice(index: index, items: items))
            }
        }
        if voices.isEmpty { for bar in bars { result[bar.index] = [Score.Voice(index: 0, items: items([], in: bar))] } }
        return result
    }

    private static func chords(_ notes: [(note: Score.Played, head: Score.Head)]) -> [Chord] {
        let sorted = notes.sorted {
            ($0.note.start, $0.note.end, $0.note.pitch) < ($1.note.start, $1.note.end, $1.note.pitch)
        }
        var chords: [Chord] = []
        var first = 0
        for (note, head) in sorted {
            if let last = chords.last, last.start != note.start || last.end != note.end { first = chords.count }
            // Two notes of one pitch cannot share a stem: the second becomes a chord of its own, in another voice.
            if let place = chords[first...].firstIndex(where: { !$0.heads.contains { $0.sounding == head.sounding } }) {
                chords[place].heads.append(head)
            } else {
                chords.append(Chord(start: note.start, end: note.end, heads: [head]))
            }
        }
        return chords
    }

    /// How many strokes stand on the page as one with another of the same drum on the same place.
    static func mergedStrokes(_ notes: [Score.Played]) -> Int {
        struct Stroke: Hashable { let start: Tick, pitch: Int }
        return notes.count - Set(notes.map { Stroke(start: $0.start, pitch: $0.pitch) }).count
    }

    /// Chords in as few voices as hold them without overlap, at each start the highest first. A
    /// triplet and straight values that no bracket holds together stand in two voices.
    private static func voices(_ chords: [Chord], meter: MeterMap) -> [[Chord]] {
        let sorted = chords.sorted {
            $0.start != $1.start ? $0.start < $1.start : ($0.heads.last?.sounding ?? 0) > ($1.heads.last?.sounding ?? 0)
        }
        var voices: [[Chord]] = []
        /// Per voice the cell its last note ends in, and the places it has there.
        var last: [(cell: Tick, places: [Tick])] = []
        for chord in sorted {
            let from = Cell(at: chord.start, meter: meter), to = Cell(at: chord.end, meter: meter)
            let own = from.start == to.start ? [chord.start, chord.end] : [chord.start]
            let free = voices.indices.first { index in
                (voices[index].last?.end ?? 0) <= chord.start
                    && (last[index].cell != from.start || from.isWritable(last[index].places + own))
            }
            let index = free ?? voices.endIndex
            if free == nil {
                voices.append([])
                last.append((from.start, []))
            }
            voices[index].append(chord)
            let before = last[index].cell == from.start ? last[index].places : []
            last[index] = from.start == to.start ? (from.start, before + own) : (to.start, [chord.end])
        }
        return voices
    }

    /// Hands and feet, each stroke lasting to the next one of its voice or to the end of its beat, so the
    /// page shows strokes and not the silence between them.
    private static func drumVoices(_ notes: [(note: Score.Played, head: Score.Head)], bars: [Score.Bar]) -> [[Chord]] {
        func strokes(_ own: [(note: Score.Played, head: Score.Head)]) -> [Chord] {
            var chords: [Chord] = []
            for (note, head) in own.sorted(by: { ($0.note.start, $0.note.pitch) < ($1.note.start, $1.note.pitch) }) {
                if let last = chords.indices.last, chords[last].start == note.start {
                    if !chords[last].heads.contains(where: { $0.sounding == head.sounding }) { chords[last].heads.append(head) }
                } else {
                    chords.append(Chord(start: note.start, end: note.end, heads: [head]))
                }
            }
            var bar = 0
            for index in chords.indices {
                while bar + 1 < bars.count, bars[bar].end <= chords[index].start { bar += 1 }
                let beat = levels(of: bars[bar].signature).beat
                let start = chords[index].start - bars[bar].start
                let end = Swift.min(bars[bar].start + (start / beat + 1) * beat, bars[bar].end)
                chords[index].end = index + 1 < chords.count ? Swift.min(end, chords[index + 1].start) : end
            }
            return chords
        }
        let hands = strokes(notes.filter { !PercussionPlace.isFoot($0.note.pitch) })
        let feet = strokes(notes.filter { PercussionPlace.isFoot($0.note.pitch) })
        return hands.isEmpty ? [feet] : feet.isEmpty ? [hands] : [hands, feet]
    }

    // MARK: - One voice of one bar

    /// A stretch of the bar, relative to it, with what it holds.
    private struct Span {
        let from: Tick
        let to: Tick
        let chord: Chord?
    }

    private static func items(_ chords: [Chord], in bar: Score.Bar) -> [Score.Item] {
        guard !chords.isEmpty else { return [Score.Item(start: bar.start, length: bar.length, value: nil, tuplet: nil, heads: [])] }
        var spans: [Span] = []
        var at: Tick = 0
        for chord in chords {
            let from = Swift.max(chord.start - bar.start, 0), to = Swift.min(chord.end - bar.start, bar.length)
            if from > at { spans.append(Span(from: at, to: from, chord: nil)) }
            spans.append(Span(from: from, to: to, chord: chord))
            at = to
        }
        if at < bar.length { spans.append(Span(from: at, to: bar.length, chord: nil)) }

        let meter = levels(of: bar.signature)
        var items: [Score.Item] = []
        for region in regions(of: spans.map(\.from).filter { $0 > 0 }, length: bar.length, signature: bar.signature) {
            let first = items.count
            for span in spans where span.from < region.to && span.to > region.from {
                let from = Swift.max(span.from, region.from), to = Swift.min(span.to, region.to)
                let pieces: [(Tick, Tick)]
                if region.isTriplet {
                    // Inside the bracket three count as two: written on a scale of 3 : 2, a triplet eighth is an eighth.
                    let unit = (region.to - region.from) / 2
                    pieces = split((from - region.from) * 3 / 2, (to - region.from) * 3 / 2,
                                   levels: Levels(beat: unit, steps: steps(below: unit), isCompound: false, half: nil),
                                   isRest: span.chord == nil)
                } else {
                    pieces = split(from, to, levels: meter, isRest: span.chord == nil)
                }
                for (start, end) in pieces {
                    let scale: (Tick) -> Tick = { region.isTriplet ? region.from + $0 * 2 / 3 : $0 }
                    let begin = bar.start + scale(start), stop = bar.start + scale(end)
                    var heads = span.chord?.heads ?? []
                    for index in heads.indices {
                        heads[index].tiedFromBefore = begin > (span.chord?.start ?? begin)
                        heads[index].tiedOn = stop < (span.chord?.end ?? stop)
                    }
                    let tuplet = region.isTriplet
                        ? WrittenValue(ticks: (region.to - region.from) / 2).map { Score.Tuplet(value: $0, starts: false, ends: false) } : nil
                    items.append(Score.Item(start: begin, length: stop - begin, value: WrittenValue(ticks: end - start), tuplet: tuplet, heads: heads))
                }
            }
            if region.isTriplet, first < items.count {
                items[first].tuplet?.starts = true
                items[items.count - 1].tuplet?.ends = true
            }
        }
        return items
    }

    /// Where beams end in a bar: at every beat, over two beats of nothing but eighths, and in 5/8 or 7/8
    /// in twos with a three at the end.
    private static func beamEnds(_ items: [Score.Item], in bar: Score.Bar) -> [Tick] {
        let signature = bar.signature, quarter = MusicalTime.ticksPerQuarter
        if levels(of: signature).isCompound {
            let beat = levels(of: signature).beat
            return (1...Swift.max(1, bar.length / beat)).map { $0 * beat }
        }
        if signature.denominator > 4 {
            let pair = MusicalTime.ticksPerBeat(signature) * 2
            let pairs = Swift.max(1, bar.length / pair)
            return pairs == 1 ? [bar.length] : (1..<pairs).map { $0 * pair } + (bar.length % pair == 0 ? [pairs * pair] : [bar.length])
        }
        let window = signature.numerator == 3 && signature.denominator == 4 ? bar.length : 2 * quarter
        var ends: [Tick] = []
        for from in stride(from: Tick(0), to: bar.length, by: Tick.Stride(window)) {
            let to = Swift.min(from + window, bar.length)
            let plain = items.allSatisfy { item in
                item.end - bar.start <= from || item.start - bar.start >= to || (item.tuplet == nil && (item.value?.flags ?? 0) <= 1)
            }
            ends += plain ? [to] : stride(from: from + quarter, through: to, by: Tick.Stride(quarter)).map { $0 }
        }
        return ends
    }

    private static func beam(_ items: inout [Score.Item], in bar: Score.Bar) {
        guard items.contains(where: { ($0.value?.flags ?? 0) > 0 && !$0.isRest }) else { return }
        var from = 0
        for end in beamEnds(items, in: bar) {
            var run: [Int] = []
            func close() {
                if run.count > 1 {
                    let flags = run.map { items[$0].value?.flags ?? 0 }
                    for (place, index) in run.enumerated() {
                        items[index].beams = (0..<flags[place]).map { level in
                            let before = place > 0 && flags[place - 1] > level, after = place + 1 < run.count && flags[place + 1] > level
                            if before { return after ? .goesOn : .ends }
                            if after { return .begins }
                            // Towards the neighbour it shares its half of the value with: the dot's side of 3 + 1.
                            let length = items[index].length
                            let isFirstHalf = (items[index].start - bar.start) / Swift.max(length, 1) % 2 == 0
                            return place == 0 || (isFirstHalf && place + 1 < run.count) ? .hooksForward : .hooksBack
                        }
                    }
                }
                run = []
            }
            while from < items.count, items[from].start - bar.start < end {
                if !items[from].isRest, (items[from].value?.flags ?? 0) > 0 { run.append(from) } else { close() }
                from += 1
            }
            close()
        }
    }

    private struct Region {
        let from: Tick
        let to: Tick
        let isTriplet: Bool
    }

    /// The bar in stretches of straight values and triplet brackets, from where its notes begin and end.
    private static func regions(of edges: [Tick], length: Tick, signature: TimeSignature) -> [Region] {
        /// 60 is the shortest straight value; an edge off it belongs to a triplet.
        func isStraight(_ tick: Tick) -> Bool { tick % 60 == 0 }
        guard edges.contains(where: { !isStraight($0) }) else { return [Region(from: 0, to: length, isTriplet: false)] }
        let quarter = MusicalTime.ticksPerQuarter
        /// The bracket from `from`, or nil when the notes under it are no triplet of that size.
        func bracket(_ from: Tick, _ size: Tick, third: Tick) -> Bool {
            let inside = edges.filter { $0 > from && $0 < from + size }
            return from + size <= length && inside.contains { !isStraight($0) } && inside.allSatisfy { ($0 - from) % third == 0 }
        }
        var regions: [Region] = []
        var straight: Tick = 0
        var at: Tick = 0
        func close(_ size: Tick) {
            if straight < at { regions.append(Region(from: straight, to: at, isTriplet: false)) }
            regions.append(Region(from: at, to: at + size, isTriplet: true))
            at += size
            straight = at
        }
        while at < length {
            if at % quarter == 0 {
                if at == 0, bracket(at, 4 * quarter, third: 4 * quarter / 3) { close(4 * quarter); continue }
                if at % (2 * quarter) == 0 || length == 3 * quarter, bracket(at, 2 * quarter, third: 2 * quarter / 3) { close(2 * quarter); continue }
                if bracket(at, quarter, third: quarter / 3) { close(quarter); continue }
                // Six in a quarter with one held over its middle: one bracket, or the middle would need a tie.
                if signature.denominator <= 4, !edges.contains(at + quarter / 2), bracket(at, quarter, third: quarter / 6) { close(quarter); continue }
            }
            if bracket(at, quarter / 2, third: quarter / 6) { close(quarter / 2); continue }
            at += quarter / 2
        }
        if straight < length { regions.append(Region(from: straight, to: length, isTriplet: false)) }
        return regions
    }

    // MARK: - Values and ties

    /// How a bar divides, from its beat down.
    private struct Levels {
        /// What a player counts: the quarter in 4/4, the dotted quarter in 6/8.
        let beat: Tick
        let steps: [Tick]
        /// Beats of three: a note over a beat line is tied unless it lasts whole beats.
        let isCompound: Bool
        /// The middle of a bar of four beats, which a rest never covers.
        let half: Tick?
    }

    private static func levels(of signature: TimeSignature) -> Levels {
        let unit = Swift.max(MusicalTime.ticksPerBeat(signature), 1)
        let compound = signature.numerator > 3 && signature.numerator % 3 == 0 && signature.denominator >= 4
        let beat = compound ? unit * 3 : unit
        return Levels(beat: beat, steps: compound ? [beat] + steps(below: beat / 3 * 2) : steps(below: beat * 2),
                      isCompound: compound, half: signature.numerator == 4 ? unit * 2 : nil)
    }

    /// Half of `ticks`, half of that, and so on down to the shortest value.
    private static func steps(below ticks: Tick) -> [Tick] {
        var steps: [Tick] = []
        var step = ticks / 2
        while step >= 60 { steps.append(step); step /= 2 }
        return steps
    }

    /// `from ..< to` as written values, one after another. A note may cross a beat line when it starts or
    /// ends on one, or as the plain syncopation of a beat between two halves, or half a beat between two quarters; otherwise it is tied
    /// there, so every beat can be seen. A rest is never syncopated and in simple time never dotted.
    private static func split(_ from: Tick, _ to: Tick, levels: Levels, isRest: Bool) -> [(Tick, Tick)] {
        guard to > from else { return [] }
        let length = to - from
        let value = WrittenValue(ticks: length)
        let isWritable = value.map { !isRest || levels.isCompound || !$0.dotted } ?? false
        func isOn(_ tick: Tick, _ step: Tick) -> Bool { tick % step == 0 }
        func next(_ step: Tick) -> Tick { (from / step + 1) * step }
        for step in (isRest ? levels.half.map { [$0] } ?? [] : []) + levels.steps {
            guard next(step) < to else { continue }
            let starts = isOn(from, step), ends = isOn(to, step)
            let whole = isRest || (levels.isCompound && step == levels.beat)
            if isWritable, whole ? starts && ends : starts || ends { return [(from, to)] }
            if isWritable, !isRest, !levels.isCompound, step == levels.beat || step * 2 == levels.beat, length == step, isOn(from, step / 2),
               levels.half.map({ from / $0 == (to - 1) / $0 }) ?? true { return [(from, to)] }
            if starts {
                // As long a value as fits up to a line of this level, the remainder after it.
                var line = (to - 1) / step * step
                while line > from {
                    if let candidate = WrittenValue(ticks: line - from), !isRest || levels.isCompound || !candidate.dotted { break }
                    line -= step
                }
                if line > from { return [(from, line)] + split(line, to, levels: levels, isRest: isRest) }
            }
            return split(from, next(step), levels: levels, isRest: isRest) + split(next(step), to, levels: levels, isRest: isRest)
        }
        if value != nil { return [(from, to)] }
        // Inside the finest step nothing is left to divide on; the largest value that fits, then the rest.
        guard let largest = WrittenValue.Kind.allCases.first(where: { $0.ticks <= length }) else { return [(from, to)] }
        return [(from, from + largest.ticks)] + split(from + largest.ticks, to, levels: levels, isRest: isRest)
    }
}
