import Foundation

/// The score laid out on pages: systems, staves, note heads, stems, beams, ties, marks. It holds
/// outlines and text only, so the score view, the PDF and a test read the same page.
public struct ScorePages: Equatable, Sendable {
    /// The page and the size of the music on it, in points.
    public struct Layout: Equatable, Sendable {
        public var width: Double
        public var height: Double
        public var margin: Double
        /// The distance between two staff lines.
        public var staffSpace: Double

        public init(width: Double, height: Double, margin: Double = 42, staffSpace: Double = 5) {
            self.width = width
            self.height = height
            self.margin = margin
            self.staffSpace = staffSpace
        }

        public static let a4 = Layout(width: 595, height: 842)
        public static let letter = Layout(width: 612, height: 792)

        public var isValid: Bool {
            [width, height, margin, staffSpace].allSatisfy(\.isFinite) && margin >= 0 && staffSpace >= 1
                && width - 2 * margin >= 40 * staffSpace && height - 2 * margin >= 20 * staffSpace
        }
    }

    public struct Point: Equatable, Sendable {
        public let x: Double
        public let y: Double

        func placed(x dx: Double, y dy: Double, scale: Double) -> Point { Point(x: x * scale + dx, y: y * scale + dy) }
    }

    public enum Element: Equatable, Sendable {
        case move(Point), line(Point), curve(Point, Point, Point), close

        var points: [Point] {
            switch self {
            case let .move(point), let .line(point): [point]
            case let .curve(one, two, end): [one, two, end]
            case .close: []
            }
        }

        func placed(x: Double, y: Double, scale: Double) -> Element {
            switch self {
            case let .move(point): .move(point.placed(x: x, y: y, scale: scale))
            case let .line(point): .line(point.placed(x: x, y: y, scale: scale))
            case let .curve(one, two, end):
                .curve(one.placed(x: x, y: y, scale: scale), two.placed(x: x, y: y, scale: scale), end.placed(x: x, y: y, scale: scale))
            case .close: .close
            }
        }
    }

    /// An outline: filled by the even-odd rule without a line width, drawn as a line with one.
    public struct Shape: Equatable, Sendable {
        public let elements: [Element]
        public let lineWidth: Double?

        func placed(x: Double, y: Double, scale: Double) -> Shape {
            Shape(elements: elements.map { $0.placed(x: x, y: y, scale: scale) }, lineWidth: lineWidth.map { $0 * scale })
        }
    }

    public struct Label: Equatable, Sendable {
        public enum Style: Sendable { case plain, bold }
        public enum Anchor: Sendable { case start, middle, end }
        public let text: String
        public let x: Double
        /// The line the letters stand on.
        public let y: Double
        public let size: Double
        public let style: Style
        public let anchor: Anchor

        func placed(x dx: Double, y dy: Double, scale: Double) -> Label {
            Label(text: text, x: x * scale + dx, y: y * scale + dy, size: size * scale, style: style, anchor: anchor)
        }
    }

    /// Where a note head stands, by its middle.
    public struct HeadSpot: Equatable, Sendable {
        /// The note in its clip; nil for one the arpeggiator plays.
        public let note: NoteID?
        public let track: TrackID
        public let tick: Tick
        public let sounding: Int
        public let isContinuation: Bool
        public let x: Double
        public let y: Double

        func placed(x dx: Double, y dy: Double, scale: Double) -> HeadSpot {
            HeadSpot(note: note, track: track, tick: tick, sounding: sounding, isContinuation: isContinuation, x: x * scale + dx, y: y * scale + dy)
        }
    }

    /// One line of music across the page.
    public struct System: Equatable, Sendable {
        public struct Column: Equatable, Sendable {
            public let tick: Tick
            public let x: Double
        }
        /// The bars it shows, counted from 0.
        public let bars: Range<Int>
        public let top: Double
        public let bottom: Double
        /// Song positions from left to right, each bar's start and the end of the last bar included.
        public let columns: [Column]

        /// Where `tick` stands, nil outside this line.
        public func x(at tick: Tick) -> Double? {
            guard let first = columns.first, let last = columns.last, tick >= first.tick, tick <= last.tick else { return nil }
            var low = 0, high = columns.count - 1
            while high - low > 1 {
                let middle = (low + high) / 2
                if columns[middle].tick <= tick { low = middle } else { high = middle }
            }
            let from = columns[low], to = columns[high]
            guard to.tick > from.tick else { return from.x }
            return from.x + (to.x - from.x) * Double(tick - from.tick) / Double(to.tick - from.tick)
        }
    }

    public struct Page: Equatable, Sendable {
        public internal(set) var shapes: [Shape] = []
        public internal(set) var labels: [Label] = []
        public internal(set) var heads: [HeadSpot] = []
        public internal(set) var systems: [System] = []
    }

    public let layout: Layout
    /// The staff space used, smaller than asked where one line of a large score is taller than a page.
    public let staffSpace: Double
    public let pages: [Page]

    /// Lays `score` out; markers and tempi come from `project`, the song it was read from.
    public init(_ score: Score, of project: Project, layout asked: Layout = .a4, checkpoint: () throws -> Void = {}) rethrows {
        let layout = asked.isValid ? asked : .a4
        self.layout = layout
        var space = layout.staffSpace
        var lines = try ScoreEngraver(score, project: project, width: (layout.width - 2 * layout.margin) / space).systems(checkpoint: checkpoint)
        // A smaller staff puts other bars on a line, so its height is read again; two rounds settle it.
        for _ in 0..<2 {
            let room = (layout.height - 2 * layout.margin) / space - ScoreEngraver.headline
            let tallest = lines.map { $0.pen.bottom - $0.pen.top }.max() ?? 0
            guard tallest > room else { break }
            space *= Swift.max(room / tallest * 0.97, 0.05)
            lines = try ScoreEngraver(score, project: project, width: (layout.width - 2 * layout.margin) / space).systems(checkpoint: checkpoint)
        }
        staffSpace = space
        pages = Self.paginate(lines, title: score.title, part: score.parts.count == 1 ? score.parts[0].name : nil, layout: layout, space: space)
    }

    private static func paginate(_ lines: [ScoreEngraver.Line], title: String, part: String?, layout: Layout, space: Double) -> [Page] {
        let height = (layout.height - 2 * layout.margin) / space, width = (layout.width - 2 * layout.margin) / space
        let gap = 4.0
        var pages: [Page] = []
        var pen = ScorePen(), systems: [System] = [], y = ScoreEngraver.headline
        pen.label(ScoreEngraver.short(title, 60), x: width / 2, y: 2.4, size: 3.2, style: .bold, anchor: .middle)
        if let part { pen.label(ScoreEngraver.short(part, 40), x: 0, y: 4.6, size: 1.9) }
        func finish() {
            pen.label("\(pages.count + 1)", x: width / 2, y: height + 3, size: 1.7, anchor: .middle)
            pages.append(Page(shapes: pen.shapes.map { $0.placed(x: layout.margin, y: layout.margin, scale: space) },
                              labels: pen.labels.map { $0.placed(x: layout.margin, y: layout.margin, scale: space) },
                              heads: pen.heads.map { $0.placed(x: layout.margin, y: layout.margin, scale: space) }, systems: systems))
            (pen, systems, y) = (ScorePen(), [], 0)
        }
        for line in lines {
            let tall = line.pen.bottom - line.pen.top
            if !systems.isEmpty, y + tall > height { finish() }
            let shift = y - line.pen.top
            pen.add(line.pen, x: 0, y: shift)
            systems.append(System(bars: line.bars, top: layout.margin + y * space, bottom: layout.margin + (y + tall) * space,
                                  columns: line.columns.map { System.Column(tick: $0.tick, x: layout.margin + $0.x * space) }))
            y += tall + gap
        }
        finish()
        return pages
    }
}
