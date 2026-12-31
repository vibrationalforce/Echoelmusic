import Foundation

/// What a page of music is drawn with. Lengths are in staff spaces, the distance between two staff
/// lines, with y down and 0 on the top line, until `ScorePages` places a staff on its page. The signs are
/// outlines of our own, because the app's font has no clefs and no note heads.
struct ScorePen {
    typealias Point = ScorePages.Point
    typealias Element = ScorePages.Element

    private(set) var shapes: [ScorePages.Shape] = []
    private(set) var labels: [ScorePages.Label] = []
    private(set) var heads: [ScorePages.HeadSpot] = []
    /// The highest and the lowest point drawn.
    private(set) var top: Double = 0
    private(set) var bottom: Double = 4

    private mutating func reach(_ y: Double) {
        top = Swift.min(top, y)
        bottom = Swift.max(bottom, y)
    }

    mutating func fill(_ elements: [Element]) {
        shapes.append(ScorePages.Shape(elements: elements, lineWidth: nil))
        for element in elements { element.points.forEach { reach($0.y) } }
    }

    mutating func stroke(_ elements: [Element], width: Double) {
        shapes.append(ScorePages.Shape(elements: elements, lineWidth: width))
        for element in elements { element.points.forEach { reach($0.y) } }
    }

    mutating func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, width: Double) {
        stroke([.move(Point(x: x1, y: y1)), .line(Point(x: x2, y: y2))], width: width)
    }

    mutating func box(_ x: Double, _ y: Double, _ width: Double, _ height: Double) {
        fill([.move(Point(x: x, y: y)), .line(Point(x: x + width, y: y)), .line(Point(x: x + width, y: y + height)), .line(Point(x: x, y: y + height)), .close])
    }

    mutating func label(_ text: String, x: Double, y: Double, size: Double, style: ScorePages.Label.Style = .plain, anchor: ScorePages.Label.Anchor = .start) {
        labels.append(ScorePages.Label(text: text, x: x, y: y, size: size, style: style, anchor: anchor))
        reach(y - size)
        reach(y)
    }

    mutating func spot(_ spot: ScorePages.HeadSpot) { heads.append(spot) }

    /// A smooth line through `points`.
    mutating func curve(_ points: [(Double, Double)], width: Double) {
        guard let first = points.first else { return }
        var elements: [Element] = [.move(Point(x: first.0, y: first.1))]
        for index in 0..<Swift.max(points.count - 1, 0) {
            let before = points[Swift.max(index - 1, 0)], from = points[index]
            let to = points[index + 1], after = points[Swift.min(index + 2, points.count - 1)]
            elements.append(.curve(Point(x: from.0 + (to.0 - before.0) / 6, y: from.1 + (to.1 - before.1) / 6),
                                   Point(x: to.0 - (after.0 - from.0) / 6, y: to.1 - (after.1 - from.1) / 6), Point(x: to.0, y: to.1)))
        }
        stroke(elements, width: width)
    }

    /// An ellipse turned by `degrees` against the clock.
    private static func ellipse(_ x: Double, _ y: Double, _ width: Double, _ height: Double, turned degrees: Double) -> [Element] {
        let angle = -degrees * .pi / 180, k = 0.5523
        func at(_ u: Double, _ v: Double) -> Point {
            let (a, b) = (u * width / 2, v * height / 2)
            return Point(x: x + a * cos(angle) - b * sin(angle), y: y + a * sin(angle) + b * cos(angle))
        }
        return [.move(at(1, 0)), .curve(at(1, k), at(k, 1), at(0, 1)), .curve(at(-k, 1), at(-1, k), at(-1, 0)),
                .curve(at(-1, -k), at(-k, -1), at(0, -1)), .curve(at(k, -1), at(1, -k), at(1, 0)), .close]
    }

    mutating func dot(_ x: Double, _ y: Double, _ size: Double) { fill(Self.ellipse(x, y, size, size, turned: 0)) }

    // MARK: - Note heads

    static func headWidth(_ kind: WrittenValue.Kind) -> Double {
        switch kind {
        case .breve: 2.2
        case .whole: 1.7
        default: 1.2
        }
    }

    /// A head whose left edge is at `x`, centred on `y`.
    mutating func head(_ kind: WrittenValue.Kind, mark: PercussionPlace.Mark, x: Double, y: Double) {
        let width = Self.headWidth(kind), middle = x + width / 2
        let isOpen = kind.rawValue <= WrittenValue.Kind.half.rawValue
        switch mark {
        case .normal:
            switch kind {
            case .breve, .whole:
                let across = kind == .breve ? 1.7 : width
                fill(Self.ellipse(middle, y, across, 1, turned: 0) + Self.ellipse(middle, y, across * 0.5, 0.72, turned: -35))
                if kind == .breve { for side in [x + 0.08, x + width - 0.08] { line(side, y - 0.75, side, y + 0.75, width: 0.16) } }
            case .half:
                fill(Self.ellipse(middle, y, 1.24, 0.92, turned: 24) + Self.ellipse(middle, y, 1.02, 0.44, turned: 32))
            default:
                fill(Self.ellipse(middle, y, 1.26, 0.9, turned: 24))
            }
        case .cross, .circledCross:
            line(middle - 0.45, y - 0.45, middle + 0.45, y + 0.45, width: 0.18)
            line(middle - 0.45, y + 0.45, middle + 0.45, y - 0.45, width: 0.18)
            if mark == .circledCross { stroke(Self.ellipse(middle, y, 1.3, 1.3, turned: 0), width: 0.12) }
        case .diamond, .triangle:
            let shape: [Element] = mark == .diamond
                ? [.move(Point(x: middle - 0.6, y: y)), .line(Point(x: middle, y: y - 0.55)), .line(Point(x: middle + 0.6, y: y)), .line(Point(x: middle, y: y + 0.55)), .close]
                : [.move(Point(x: middle - 0.6, y: y + 0.45)), .line(Point(x: middle, y: y - 0.55)), .line(Point(x: middle + 0.6, y: y + 0.45)), .close]
            if isOpen { stroke(shape, width: 0.14) } else { fill(shape) }
        }
    }

    /// The flags of a note on its own, from the end of its stem back towards the head.
    mutating func flags(_ count: Int, x: Double, y: Double, up: Bool) {
        let way: Double = up ? 1 : -1
        for index in 0..<count {
            let from = y + way * Double(index) * 0.75
            func at(_ dx: Double, _ dy: Double) -> Point { Point(x: x + dx, y: from + way * dy) }
            fill([.move(at(0, 0)), .curve(at(0.1, 0.8), at(1.2, 1.2), at(0.75, 2.5)), .curve(at(0.95, 1.7), at(0.4, 1.2), at(0, 1)), .close])
        }
    }

    // MARK: - Rests

    static func restWidth(_ kind: WrittenValue.Kind) -> Double {
        switch kind {
        case .breve: 0.6
        case .whole, .half: 1.2
        case .quarter: 1.1
        default: 1 + 0.22 * Double(kind.rawValue - WrittenValue.Kind.eighth.rawValue)
        }
    }

    /// A rest whose left edge is at `x`, moved down by `shift` from its usual place.
    mutating func rest(_ kind: WrittenValue.Kind, x: Double, shift: Double) {
        switch kind {
        case .breve: box(x, 1 + shift, 0.6, 1)
        case .whole:
            box(x, 1 + shift, 1.2, 0.5)
            if shift != 0 { line(x - 0.35, 1 + shift, x + 1.55, 1 + shift, width: 0.12) }
        case .half:
            box(x, 1.5 + shift, 1.2, 0.5)
            if shift != 0 { line(x - 0.35, 2 + shift, x + 1.55, 2 + shift, width: 0.12) }
        case .quarter:
            func at(_ dx: Double, _ y: Double) -> Point { Point(x: x + dx, y: y + shift) }
            fill([.move(at(0.3, 0.55)), .line(at(0.95, 1.4)), .curve(at(0.55, 1.8), at(0.6, 2), at(1.05, 2.6)), .curve(at(0.4, 2.4), at(0.25, 2.8), at(0.65, 3.4)),
                  .curve(at(-0.1, 3), at(-0.05, 2.2), at(0.6, 2.4)), .line(at(0.05, 1.7)), .curve(at(0.5, 1.3), at(0.5, 1), at(0.3, 0.55)), .close])
        default:
            let count = kind.rawValue - WrittenValue.Kind.quarter.rawValue, width = Self.restWidth(kind)
            let first = count > 2 ? 0.35 : 1.35, foot = first + Double(count - 1) + 1.65
            let lean = (width - 0.35) / (foot - first)
            for index in 0..<count {
                let y = first + Double(index) + shift, end = x + width - Double(index) * lean
                dot(end - 0.72, y + 0.05, 0.5)
                curve([(end - 0.72, y + 0.25), (end - 0.35, y + 0.25), (end, y - 0.15)], width: 0.12)
            }
            line(x + width, first - 0.15 + shift, x + 0.35, foot + shift, width: 0.14)
        }
    }

    // MARK: - Signs

    static func accidentalWidth(_ alteration: Int) -> Double { alteration == -2 ? 1.6 : 1 }

    /// An accidental whose left edge is at `x`, for a head at `y`.
    mutating func accidental(_ alteration: Int, x: Double, y: Double) {
        switch alteration {
        case 1:
            line(x + 0.3, y - 1.25, x + 0.3, y + 1.4, width: 0.1)
            line(x + 0.65, y - 1.4, x + 0.65, y + 1.25, width: 0.1)
            for height in [-0.5, 0.5] {
                fill([.move(Point(x: x + 0.05, y: y + height + 0.05)), .line(Point(x: x + 0.9, y: y + height - 0.27)),
                      .line(Point(x: x + 0.9, y: y + height + 0.03)), .line(Point(x: x + 0.05, y: y + height + 0.35)), .close])
            }
        case -1: flat(x + 0.1, y)
        case -2:
            flat(x, y)
            flat(x + 0.7, y)
        case 2:
            line(x + 0.1, y - 0.42, x + 0.92, y + 0.42, width: 0.22)
            line(x + 0.1, y + 0.42, x + 0.92, y - 0.42, width: 0.22)
        default:
            line(x + 0.2, y - 1.4, x + 0.2, y + 0.7, width: 0.1)
            line(x + 0.75, y - 0.7, x + 0.75, y + 1.4, width: 0.1)
            for height in [-0.5, 0.5] {
                fill([.move(Point(x: x + 0.15, y: y + height - 0.03)), .line(Point(x: x + 0.8, y: y + height - 0.25)),
                      .line(Point(x: x + 0.8, y: y + height + 0.05)), .line(Point(x: x + 0.15, y: y + height + 0.27)), .close])
            }
        }
    }

    private mutating func flat(_ x: Double, _ y: Double) {
        line(x + 0.06, y - 1.75, x + 0.06, y + 0.65, width: 0.12)
        stroke([.move(Point(x: x + 0.08, y: y - 0.2)), .curve(Point(x: x + 0.5, y: y - 0.65), Point(x: x + 1.05, y: y - 0.2), Point(x: x + 0.08, y: y + 0.65))], width: 0.16)
    }

    static let clefWidth = 2.7

    mutating func clef(_ clef: Score.Clef, x: Double) {
        switch clef {
        case .treble:
            curve([(1.32, 3.4), (0.95, 3.0), (1.4, 2.5), (2.1, 2.9), (1.9, 3.75), (1.2, 4.05), (0.4, 3.65), (0.2, 2.75), (0.7, 1.7), (1.5, 0.7), (1.8, -0.4),
                   (1.55, -1.3), (1.1, -0.7), (1.05, 0.4), (1.5, 3), (1.75, 4.8), (1.35, 5.5), (0.8, 5.3)].map { (x + $0.0, $0.1) }, width: 0.2)
            dot(x + 0.85, 5.1, 0.6)
        case .bass:
            dot(x + 0.45, 1.05, 0.65)
            curve([(0.2, 0.95), (0.5, 0.2), (1.2, 0.05), (1.9, 0.6), (1.8, 1.8), (1.1, 2.9), (0.1, 3.5)].map { (x + $0.0, $0.1) }, width: 0.24)
            for y in [0.5, 1.5] { dot(x + 2.45, y, 0.38) }
        case .alto, .tenor:
            let middle: Double = clef == .alto ? 2 : 1
            box(x, middle - 2, 0.4, 4)
            box(x + 0.6, middle - 2, 0.12, 4)
            for way in [-1.0, 1.0] {
                curve([(0.75, 0), (1.05, 0.35), (1.7, 0.4), (2.15, 1.05), (1.8, 1.85), (1.15, 1.75)].map { (x + $0.0, middle + way * $0.1) }, width: 0.24)
                dot(x + 1.2, middle + way * 1.5, 0.5)
            }
        case .percussion:
            box(x + 0.7, 1, 0.4, 2)
            box(x + 1.4, 1, 0.4, 2)
        }
    }

    /// A tie from one head to the next, bulging up or down.
    mutating func tie(from x1: Double, to x2: Double, y: Double, up: Bool) {
        let way: Double = up ? -1 : 1, width = Swift.max(x2 - x1, 0.8)
        let height = Swift.min(0.35 + width * 0.07, 1.1), start = y + way * 0.6
        func at(_ share: Double, _ rise: Double) -> Point { Point(x: x1 + width * share, y: start + way * rise) }
        fill([.move(at(0, 0)), .curve(at(0.25, height * 1.3), at(0.75, height * 1.3), at(1, 0)), .curve(at(0.75, height * 1.3 - 0.22), at(0.25, height * 1.3 - 0.22), at(0, 0)), .close])
    }

    // MARK: - Placing

    /// Everything of `other`, moved by `x` and `y`.
    mutating func add(_ other: ScorePen, x: Double, y: Double) {
        shapes += other.shapes.map { $0.placed(x: x, y: y, scale: 1) }
        labels += other.labels.map { $0.placed(x: x, y: y, scale: 1) }
        heads += other.heads.map { $0.placed(x: x, y: y, scale: 1) }
        reach(other.top + y)
        reach(other.bottom + y)
    }
}
