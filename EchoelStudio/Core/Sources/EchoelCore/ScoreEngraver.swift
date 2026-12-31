import Foundation

/// Sets the bars of a score in lines. Everything is measured in staff spaces from the left end of the line.
struct ScoreEngraver {
    struct Line {
        let bars: Range<Int>
        let pen: ScorePen
        let columns: [ScorePages.System.Column]
    }

    /// The room the title takes above the first line.
    static let headline = 7.0

    /// A bar's song positions with the distance each needs to the next, before the line is filled.
    private struct Bar {
        var ticks: [Tick]
        /// From the bar line to the first position: its accidentals, and a new time signature.
        var lead: Double
        var gaps: [Double]
        var width: Double { gaps.reduce(lead, +) }
    }

    private let score: Score
    private let width: Double
    private let markers: [Marker]
    private let tempi: [(tick: Tick, bpm: Double)]
    private let meter: MeterMap

    init(_ score: Score, project: Project, width: Double) {
        self.score = score
        self.width = width
        markers = project.allMarkers.sorted { $0.tick < $1.tick }
        tempi = MIDIFile.tempoSteps(of: project).compactMap { step in step.written.map { (step.tick, $0) } }
        meter = project.meterMap
    }

    static func short(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }

    /// The app's font takes about this much of its size for a letter.
    private static func textWidth(_ text: String, _ size: Double) -> Double { Double(text.count) * size * 0.56 }

    // MARK: - Lines

    func systems(checkpoint: () throws -> Void) rethrows -> [Line] {
        var bars: [Bar] = []
        bars.reserveCapacity(score.bars.count)
        for index in score.bars.indices {
            if index % 64 == 0 { try checkpoint() }
            bars.append(measure(index))
        }
        var lines: [Line] = []
        var from = 0
        while from < bars.count {
            try checkpoint()
            let head = header(from: from)
            let room = Swift.max(width - head, 10)
            var to = from + 1, filled = bars[from].width - (score.bars[from].showsSignature ? Self.timeWidth : 0)
            var fixed = filled - bars[from].gaps.reduce(0, +)
            while to < bars.count, filled + bars[to].width <= room {
                filled += bars[to].width
                fixed += bars[to].lead
                to += 1
            }
            let isLast = to == bars.count
            // The last line keeps its natural spacing unless it is nearly full.
            lines.append(line(from..<to, bars: bars, header: head, stretch: isLast && filled < room * 0.75 ? 1 : Swift.max(room - fixed, 1) / Swift.max(filled - fixed, 1)))
            from = to
        }
        return lines
    }

    private static let timeWidth = 2.6
    private static let lead = 1.2

    /// Room for names, clef, key and time at the start of a line.
    private func header(from bar: Int) -> Double {
        let keys = score.parts.map { Double(abs($0.key.fifths)) }.max() ?? 0
        return names(from: bar) + 0.5 + ScorePen.clefWidth + 0.5 + keys + (score.bars[bar].showsSignature ? Self.timeWidth : 0) + 0.4
    }

    private func name(_ part: Score.Part, isFirst: Bool) -> String {
        isFirst ? Self.short(part.name, 18) : Self.short(part.name, 5)
    }

    private func names(from bar: Int) -> Double {
        guard score.parts.count > 1 else { return score.parts.contains { $0.staves.count > 1 } ? 1.2 : 0 }
        return (score.parts.map { Self.textWidth(name($0, isFirst: bar == 0), 1.7) }.max() ?? 0) + 1.8
    }

    private func measure(_ index: Int) -> Bar {
        let bar = score.bars[index]
        var left: [Tick: Double] = [:], right: [Tick: Double] = [:]
        var played: [(start: Tick, length: Tick)] = []
        for part in score.parts {
            for staff in part.staves {
                let voices = staff.bars[index]
                let shifts = Self.shifts(voices)
                for (place, voice) in voices.enumerated() {
                    for (number, item) in voice.items.enumerated() {
                        guard let value = item.value else { continue }
                        played.append((item.start, item.length))
                        let signs = Self.accidentals(item).map(\.offset).max() ?? 0
                        left[item.start] = Swift.max(left[item.start] ?? 0, signs)
                        var need = item.isRest ? ScorePen.restWidth(value.kind) : ScorePen.headWidth(value.kind) + shifts[place][number]
                        if Self.hasSecond(item) { need += ScorePen.headWidth(value.kind) }
                        if value.dotted { need += 0.8 }
                        if !item.isRest, item.beams.isEmpty, value.flags > 0 { need += 0.7 }
                        right[item.start] = Swift.max(right[item.start] ?? 0, need)
                    }
                }
            }
        }
        let ticks = right.keys.sorted()
        let time = bar.showsSignature ? Self.timeWidth : 0
        guard let first = ticks.first else { return Bar(ticks: [bar.start], lead: Self.lead + time, gaps: [6]) }
        // The shortest value that sounds over a stretch sets its width, so triplets beside eighths keep even steps.
        var shortest = Array(repeating: bar.length, count: ticks.count)
        for one in played.sorted(by: { $0.start < $1.start }) {
            var place = ticks.firstIndex(of: one.start) ?? 0
            while place < ticks.count, ticks[place] < one.start + one.length {
                shortest[place] = Swift.min(shortest[place], one.length)
                place += 1
            }
        }
        var gaps: [Double] = []
        for (place, tick) in ticks.enumerated() {
            let next = place + 1 < ticks.count ? ticks[place + 1] : bar.end
            let length = Double(Swift.max(shortest[place], 1))
            let ideal = Swift.max(2.2 + 1.1 * log2(length / 240), 1) * Swift.min(Double(next - tick) / length, 1)
            gaps.append(Swift.max(ideal, (right[tick] ?? 0) + 0.5 + (place + 1 < ticks.count ? left[next] ?? 0 : 0)))
        }
        return Bar(ticks: ticks, lead: Self.lead + time + (left[first] ?? 0), gaps: gaps)
    }

    // MARK: - One line

    private func line(_ range: Range<Int>, bars: [Bar], header: Double, stretch: Double) -> Line {
        // Where each position and each bar line stands.
        var places: [Tick: Double] = [:]
        var columns: [ScorePages.System.Column] = []
        var edges: [Double] = [header]
        var x = header
        for index in range {
            let bar = bars[index]
            let lead = bar.lead - (index == range.lowerBound && score.bars[index].showsSignature ? Self.timeWidth : 0)
            var at = x + lead
            if bar.ticks.first != score.bars[index].start { columns.append(.init(tick: score.bars[index].start, x: x + Self.lead)) }
            for (tick, gap) in zip(bar.ticks, bar.gaps) {
                places[tick] = at
                columns.append(.init(tick: tick, x: at))
                at += gap * stretch
            }
            x = at
            edges.append(x)
        }
        if let last = score.bars[range].last { columns.append(.init(tick: last.end, x: x)) }

        let left = names(from: range.lowerBound)
        var pen = ScorePen()
        var y = 0.0
        var first: Double?, last = 0.0, reached = 4.0
        for part in score.parts {
            var top: Double?
            for staff in part.staves {
                var own = ScorePen()
                draw(staff, of: part, bars: range, places: places, edges: edges, left: left, into: &own)
                if first == nil { marks(above: &own, range: range, columns: columns) }
                // Staves keep their distance; more where notes, ties or marks reach out of them.
                if first != nil { y += Swift.max(top == nil ? 9 : 7.5, reached - own.top + 1.2) }
                pen.add(own, x: 0, y: y)
                reached = own.bottom
                top = top ?? y
                first = first ?? y
                last = y
            }
            if let top {
                for (number, edge) in edges.enumerated().dropFirst() {
                    let isEnd = range.lowerBound + number == score.bars.count
                    if isEnd {
                        pen.line(edge - 0.75, top, edge - 0.75, last + 4, width: 0.16)
                        pen.box(edge - 0.45, top, 0.45, last + 4 - top)
                    } else {
                        pen.line(edge, top, edge, last + 4, width: 0.16)
                    }
                }
                if part.staves.count > 1 {
                    let middle = (top + last + 4) / 2
                    pen.curve([(left - 0.3, top), (left - 0.75, top + 1.4), (left - 0.55, middle - 1), (left - 1, middle), (left - 0.55, middle + 1), (left - 0.75, last + 2.6), (left - 0.3, last + 4)], width: 0.3)
                }
                if score.parts.count > 1 {
                    pen.label(name(part, isFirst: range.lowerBound == 0), x: left - 1.4, y: (top + last + 4) / 2 + 0.6, size: 1.7, anchor: .end)
                }
            }
        }
        pen.line(left, first ?? 0, left, last + 4, width: 0.16)
        if range.lowerBound > 0 { pen.label("\(range.lowerBound + 1)", x: left, y: (first ?? 0) - 1, size: 1.4) }
        return Line(bars: range, pen: pen, columns: columns)
    }

    /// Tempi and markers over the first staff, in as many rows as keep them apart.
    private func marks(above pen: inout ScorePen, range: Range<Int>, columns: [ScorePages.System.Column]) {
        guard let start = score.bars[range].first?.start, let end = score.bars[range].last?.end else { return }
        let system = ScorePages.System(bars: range, top: 0, bottom: 0, columns: columns)
        var rows: [Double] = []
        let base = Swift.min(pen.top, -1) - 1
        func row(_ x: Double, _ width: Double) -> Double {
            let free = rows.firstIndex { $0 <= x } ?? rows.count
            if free == rows.count { rows.append(0) }
            rows[free] = x + width + 1
            return base - Double(free) * 2.7
        }
        for tempo in tempi where tempo.tick >= start && tempo.tick < end {
            guard let x = system.x(at: tempo.tick) else { continue }
            let text = "= " + Self.number(tempo.bpm)
            let y = row(x, 2 + Self.textWidth(text, 1.8))
            pen.dot(x + 0.45, y - 0.35, 0.8)
            pen.line(x + 0.82, y - 0.4, x + 0.82, y - 2, width: 0.12)
            pen.label(text, x: x + 1.7, y: y, size: 1.8)
        }
        for marker in markers where marker.tick >= start && marker.tick < end && !marker.name.isEmpty {
            guard let x = system.x(at: marker.tick) else { continue }
            let text = Self.short(marker.name, 32)
            let y = row(x, Self.textWidth(text, 1.8))
            pen.label(text, x: x, y: y, size: 1.8, style: .bold)
        }
    }

    private static func number(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        return rounded == rounded.rounded() && abs(rounded) < 1e9 ? "\(Int(rounded))" : "\(rounded)"
    }

    // MARK: - One staff

    private static func topStep(_ clef: Score.Clef) -> Int {
        switch clef {
        case .treble, .percussion: 38
        case .bass: 26
        case .alto: 32
        case .tenor: 30
        }
    }

    private static func height(_ step: Int, _ clef: Score.Clef) -> Double { Double(topStep(clef) - step) / 2 }

    private static func signs(_ key: KeySignature, _ clef: Score.Clef) -> [Double] {
        let count = Swift.min(abs(key.fifths), 7)
        if key.fifths > 0, clef == .tenor { return Array([3, 1, 2.5, 0.5, 2, 0, 1.5].prefix(count)) }
        let treble: [Double] = key.fifths > 0 ? [0, 1.5, -0.5, 1, 2.5, 0.5, 2] : [2, 0.5, 2.5, 1, 3, 1.5, 3.5]
        let shift: Double = clef == .bass ? 1 : clef == .alto ? 0.5 : clef == .tenor ? -0.5 : 0
        return treble.prefix(count).map { $0 + shift }
    }

    /// A tie that waits for the head it leads to.
    private struct Open { let sounding: Int, x: Double, y: Double, up: Bool }

    private func draw(_ staff: Score.Staff, of part: Score.Part, bars: Range<Int>, places: [Tick: Double], edges: [Double],
                      left: Double, into pen: inout ScorePen) {
        let right = edges.last ?? left
        for line in 0..<5 { pen.line(left, Double(line), right, Double(line), width: 0.12) }
        var x = left + 0.5
        pen.clef(staff.clef, x: x)
        x += ScorePen.clefWidth + 0.5
        for y in Self.signs(part.key, staff.clef) {
            pen.accidental(part.key.fifths > 0 ? 1 : -1, x: x, y: y)
            x += 1
        }
        var open: [Int: [Open]] = [:]
        for (number, index) in bars.enumerated() {
            let bar = score.bars[index]
            if bar.showsSignature {
                let middle = number == 0 ? edges[0] - 0.4 - Self.timeWidth / 2 : edges[number] + 0.4 + Self.timeWidth / 2
                pen.label("\(bar.signature.numerator)", x: middle, y: 1.95, size: 2.8, style: .bold, anchor: .middle)
                pen.label("\(bar.signature.denominator)", x: middle, y: 3.95, size: 2.8, style: .bold, anchor: .middle)
            }
            let voices = staff.bars[index]
            let shifts = Self.shifts(voices)
            for (place, voice) in voices.enumerated() {
                let others = voices.filter { $0.index != voice.index }.flatMap(\.items).filter { !$0.isRest }
                draw(voice, others: others, shifts: shifts[place], direction: voices.count == 1 ? nil : voice.index % 2 == 0, clef: staff.clef, part: part,
                     places: places, middle: (edges[number] + edges[number + 1]) / 2, start: edges[0], open: &open[voice.index, default: []], into: &pen)
            }
        }
        // A note held over the end of the line keeps its tie up to the bar line.
        for tie in open.values.flatMap({ $0 }) { pen.tie(from: tie.x, to: right, y: tie.y, up: tie.up) }
    }

    /// One note group with its stem, as the beams need it.
    private struct Stem {
        let item: Score.Item
        let x: Double
        /// The heads next to the stem's end and at its start.
        let near: Double
        let far: Double
    }

    /// Where a rest of one of several voices stands: on its voice's side, clear of the notes beside it.
    private static func restShift(_ item: Score.Item, up: Bool?, others: [Score.Item], clef: Score.Clef) -> Double {
        guard let up else { return 0 }
        let ys = others.filter { $0.start == item.start }.flatMap { $0.heads.map { height($0.staffStep, clef) } }
        if up { return Swift.min(-2, ((ys.min() ?? 2) - 4.3).rounded(.down)) }
        return Swift.max(2, ((ys.max() ?? 2) + 0.3).rounded(.up))
    }

    private func draw(_ voice: Score.Voice, others: [Score.Item], shifts: [Double], direction: Bool?, clef: Score.Clef, part: Score.Part, places: [Tick: Double],
                      middle: Double, start: Double, open: inout [Open], into pen: inout ScorePen) {
        let items = voice.items
        let ups = Self.directions(items, clef: clef, fixed: direction)
        var ends: [Int: (x: Double, y: Double)] = [:]
        var beamed: [Stem] = [], beamedFrom = 0
        for (number, item) in items.enumerated() {
            let shift = item.isRest ? Self.restShift(item, up: direction, others: others, clef: clef) : 0
            guard let value = item.value else {
                pen.rest(.whole, x: middle - 0.6, shift: shift)
                continue
            }
            guard let base = places[item.start] else { continue }
            if item.isRest {
                pen.rest(value.kind, x: base, shift: shift)
                if value.dotted { pen.dot(base + ScorePen.restWidth(value.kind) + 0.45, 1.5 + shift, 0.35) }
                continue
            }
            let x = base + shifts[number], up = ups[number], width = ScorePen.headWidth(value.kind)
            let heads = item.heads.sorted { $0.staffStep < $1.staffStep }
            let ys = heads.map { Self.height($0.staffStep, clef) }
            guard let low = ys.first, let high = ys.last else { continue }
            var reach = (x, x + width)
            var arriving = open
            open = []
            let flipped = Self.flipped(heads, up: up)
            for (place, head) in heads.enumerated() {
                let own = x + (flipped[place] ? (up ? width - 0.12 : 0.12 - width) : 0), y = ys[place]
                reach = (Swift.min(reach.0, own), Swift.max(reach.1, own + width))
                pen.head(value.kind, mark: part.isPercussion ? PercussionPlace.of(head.sounding).mark : .normal, x: own, y: y)
                pen.spot(ScorePages.HeadSpot(note: head.note, track: part.track, tick: item.start, sounding: head.sounding,
                                             isContinuation: head.tiedFromBefore, x: own + width / 2, y: y))
                if head.tiedFromBefore {
                    if let from = arriving.firstIndex(where: { $0.sounding == head.sounding }) {
                        let tie = arriving.remove(at: from)
                        pen.tie(from: tie.x, to: own, y: tie.y, up: tie.up)
                    } else {
                        pen.tie(from: Swift.min(start + 0.2, own - 1.5), to: own, y: y, up: !up)
                    }
                }
            }
            for (place, head) in heads.enumerated() where head.tiedOn {
                let bulge = heads.count == 1 ? !up : place * 2 >= heads.count
                let own = x + (flipped[place] ? (up ? width - 0.12 : 0.12 - width) : 0)
                open.append(Open(sounding: head.sounding, x: own + width, y: ys[place], up: bulge))
            }
            for sign in Self.accidentals(item) { pen.accidental(sign.alteration, x: base - sign.offset, y: Self.height(sign.step, clef)) }
            for y in stride(from: -1.0, through: high, by: -1) { pen.line(reach.0 - 0.35, y, reach.1 + 0.35, y, width: 0.14) }
            for y in stride(from: 5.0, through: low, by: 1) { pen.line(reach.0 - 0.35, y, reach.1 + 0.35, y, width: 0.14) }
            if value.dotted {
                // A dot stands in a space, above the line its head is on.
                for y in Set(ys.map { $0 == $0.rounded() ? $0 - 0.5 : $0 }) { pen.dot(reach.1 + 0.45, y, 0.35) }
            }
            guard value.kind.rawValue >= WrittenValue.Kind.half.rawValue else { continue }
            let stem = Stem(item: item, x: up ? x + width - 0.07 : x + 0.07, near: up ? high : low, far: up ? low : high)
            if item.beams.isEmpty {
                let extra = Double(Swift.max(value.flags - 2, 0)) * 0.75
                let end = up ? Swift.min(stem.near - 3.5, 2) - extra : Swift.max(stem.near + 3.5, 2) + extra
                pen.line(stem.x, stem.far, stem.x, end, width: 0.14)
                if value.flags > 0 { pen.flags(value.flags, x: stem.x, y: end, up: up) }
                ends[number] = (stem.x, end)
            } else {
                if beamed.isEmpty { beamedFrom = number }
                beamed.append(stem)
                if item.beams.first == .ends {
                    let line = Self.beam(beamed, up: up, into: &pen)
                    for (place, stem) in beamed.enumerated() { ends[beamedFrom + place] = (stem.x, line(stem.x)) }
                    beamed = []
                }
            }
        }
        tuplets(items, ups: ups, ends: ends, places: places, clef: clef, into: &pen)
    }

    /// Stems and beams of one group; gives the height of the outer beam at an x.
    private static func beam(_ stems: [Stem], up: Bool, into pen: inout ScorePen) -> (Double) -> Double {
        let way: Double = up ? 1 : -1
        guard let first = stems.first, let last = stems.last else { return { _ in 0 } }
        let across = Swift.max(last.x - first.x, 0.1)
        let slope = Swift.min(Swift.max(last.near - first.near, -1.5), 1.5) / across * 0.6
        let limit = Swift.min(Swift.max(slope, -0.25), 0.25)
        // The shortest stem decides, and the beam never stays outside the staff's middle line.
        var from = 2.0
        for stem in stems {
            let extra = 2.9 + Double(Swift.max((stem.item.value?.flags ?? 1) - 1, 0)) * 0.6
            let wanted = stem.near - way * extra - limit * (stem.x - first.x)
            from = up ? Swift.min(from, wanted, 2 - limit * (stem.x - first.x)) : Swift.max(from, wanted, 2 - limit * (stem.x - first.x))
        }
        let base = from
        let line: (Double) -> Double = { base + limit * ($0 - first.x) }
        for stem in stems { pen.line(stem.x, stem.far, stem.x, line(stem.x), width: 0.14) }
        func bar(_ level: Int, _ x1: Double, _ x2: Double) {
            let shift = way * Double(level) * 0.75
            pen.fill([.move(.init(x: x1 - 0.07, y: line(x1) + shift)), .line(.init(x: x2 + 0.07, y: line(x2) + shift)),
                      .line(.init(x: x2 + 0.07, y: line(x2) + shift + way * 0.5)), .line(.init(x: x1 - 0.07, y: line(x1) + shift + way * 0.5)), .close])
        }
        for level in 0..<(stems.map(\.item.beams.count).max() ?? 0) {
            var begun: Double?
            for (place, stem) in stems.enumerated() where stem.item.beams.count > level {
                switch stem.item.beams[level] {
                case .begins: begun = stem.x
                case .goesOn: break
                case .ends:
                    if let from = begun { bar(level, from, stem.x) }
                    begun = nil
                case .hooksForward:
                    let next = place + 1 < stems.count ? stems[place + 1].x : stem.x + 2
                    bar(level, stem.x, stem.x + Swift.min(1.1, (next - stem.x) / 2))
                case .hooksBack:
                    let before = place > 0 ? stems[place - 1].x : stem.x - 2
                    bar(level, stem.x - Swift.min(1.1, (stem.x - before) / 2), stem.x)
                }
            }
        }
        return line
    }

    /// The 3 of each triplet, with a bracket unless one beam holds the whole of it.
    private func tuplets(_ items: [Score.Item], ups: [Bool], ends: [Int: (x: Double, y: Double)], places: [Tick: Double], clef: Score.Clef,
                         into pen: inout ScorePen) {
        var from: Int?
        for (number, item) in items.enumerated() {
            if item.tuplet?.starts == true { from = number }
            guard item.tuplet?.ends == true, let first = from else { continue }
            from = nil
            let own = Array(first...number)
            guard let x1 = places[items[first].start], let end = places[item.start] else { continue }
            let x2 = end + (item.value.map { item.isRest ? ScorePen.restWidth($0.kind) : ScorePen.headWidth($0.kind) } ?? 1.2)
            let up = own.first { !items[$0].isRest }.map { ups[$0] } ?? true
            let way: Double = up ? -1 : 1
            var edge = up ? 0.0 : 4.0
            for index in own {
                let heads = items[index].heads.map { Self.height($0.staffStep, clef) }
                for y in heads + (ends[index].map { [$0.y] } ?? []) { edge = up ? Swift.min(edge, y - 0.6) : Swift.max(edge, y + 0.6) }
            }
            let isOneBeam = items[first].beams.first == .begins && item.beams.first == .ends
                && own.dropFirst().dropLast().allSatisfy { items[$0].beams.first == .goesOn }
            let y = edge + way * 0.9, middle = (x1 + x2) / 2
            pen.label("3", x: middle, y: y + 0.5, size: 1.6, style: .bold, anchor: .middle)
            guard !isOneBeam else { continue }
            pen.stroke([.move(.init(x: x1, y: y - way * 0.7)), .line(.init(x: x1, y: y)), .line(.init(x: Swift.max(x1, middle - 0.9), y: y))], width: 0.12)
            pen.stroke([.move(.init(x: Swift.min(x2, middle + 0.9), y: y)), .line(.init(x: x2, y: y)), .line(.init(x: x2, y: y - way * 0.7))], width: 0.12)
        }
    }

    // MARK: - Chords

    /// Which way each stem points: a voice of two always its own way, else away from the outermost
    /// head, one way for all notes under a beam.
    private static func directions(_ items: [Score.Item], clef: Score.Clef, fixed: Bool?) -> [Bool] {
        if let fixed { return items.map { _ in fixed } }
        func outer(_ group: ArraySlice<Score.Item>) -> Bool {
            let ys = group.flatMap { $0.heads.map { height($0.staffStep, clef) } }
            guard let low = ys.max(), let high = ys.min() else { return true }
            return low - 2 > 2 - high
        }
        var ups: [Bool] = []
        while ups.count < items.count {
            let from = ups.count
            var to = from + 1
            if items[from].beams.first == .begins {
                while to < items.count, items[to - 1].beams.first != .ends { to += 1 }
            }
            let up = outer(items[from..<to])
            ups += Array(repeating: up, count: to - from)
        }
        return ups
    }

    private static func hasSecond(_ item: Score.Item) -> Bool {
        let steps = item.heads.map(\.staffStep).sorted()
        return zip(steps, steps.dropFirst()).contains { $1 - $0 <= 1 }
    }

    /// Of two heads a step apart, or on one line as a note and its sharp, one stands on the other side of the stem.
    private static func flipped(_ heads: [Score.Head], up: Bool) -> [Bool] {
        var flipped = heads.map { _ in false }
        let order = up ? Array(heads.indices) : heads.indices.reversed()
        for (before, index) in zip(order, order.dropFirst()) where abs(heads[before].staffStep - heads[index].staffStep) <= 1 {
            flipped[index] = !flipped[before]
        }
        return flipped
    }

    /// The accidentals of a chord, from the top down, as far left as none touches another.
    private static func accidentals(_ item: Score.Item) -> [(alteration: Int, step: Int, offset: Double)] {
        let base: Double = hasSecond(item) ? 1.4 : 0.3
        var columns: [Int] = []
        var result: [(alteration: Int, step: Int, offset: Double)] = []
        for head in item.heads.filter(\.showsAccidental).sorted(by: { $0.staffStep > $1.staffStep }) {
            let free = columns.firstIndex { $0 - head.staffStep >= 6 } ?? columns.count
            if free == columns.count { columns.append(head.staffStep) } else { columns[free] = head.staffStep }
            result.append((head.written.accidental, head.staffStep, base + Double(free) * 1.1 + ScorePen.accidentalWidth(head.written.accidental)))
        }
        return result
    }

    /// How far each item moves right, because a voice before it has a head in its way.
    private static func shifts(_ voices: [Score.Voice]) -> [[Double]] {
        var standing: [Tick: [(step: Int, item: Score.Item, shift: Double)]] = [:]
        return voices.map { voice in
            voice.items.map { item in
                guard !item.isRest, let value = item.value else { return 0 }
                let others = standing[item.start] ?? []
                var shift = 0.0
                for head in item.heads {
                    for other in others where abs(other.step - head.staffStep) <= 1 {
                        // Two voices on one note share its head, where both are filled and undotted.
                        let sharesHead = other.step == head.staffStep && other.item.value == item.value && !value.dotted
                            && value.kind.rawValue >= WrittenValue.Kind.quarter.rawValue
                            && other.item.heads.contains { $0.staffStep == head.staffStep && $0.written == head.written }
                        if !sharesHead { shift = Swift.max(shift, other.shift + ScorePen.headWidth(other.item.value?.kind ?? .quarter) + 0.1) }
                    }
                }
                standing[item.start, default: []] += item.heads.map { ($0.staffStep, item, shift) }
                return shift
            }
        }
    }
}
