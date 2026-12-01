import Foundation

/// A freehand selection in piano-roll content coordinates. Drawing never changes the clip.
public struct NoteLasso {
    public struct Point {
        public let x: Double, y: Double
        public init(x: Double, y: Double) { self.x = x; self.y = y }
    }

    /// The editing core works in scalar canvas coordinates on every host.
    public struct Bounds {
        let minX: Double, maxX: Double, minY: Double, maxY: Double
        public init(x: Double, y: Double, width: Double, height: Double) {
            minX = x
            maxX = x + width
            minY = y
            maxY = y + height
        }

        func intersects(_ other: Bounds) -> Bool {
            maxX >= other.minX && minX <= other.maxX && maxY >= other.minY && minY <= other.maxY
        }
    }

    public private(set) var points: [Point] = []
    public init() {}

    public mutating func append(_ point: Point) {
        guard point.x.isFinite && point.y.isFinite else { return }
        if let last = points.last, hypot(last.x - point.x, last.y - point.y) < 2 { return }
        if points.count == 512 {
            points = stride(from: 0, to: points.count, by: 2).map { points[$0] }
        }
        points.append(point)
    }

    /// A note counts when the loop covers it or cuts through its visible rectangle, even if
    /// its start is offscreen. A tap or a straight stroke leaves the previous selection alone.
    public func selection(in notes: [Note], frame: (Note) -> Bounds) -> Set<NoteID>? {
        guard points.count >= 3, let first = points.first else { return nil }
        let second = points[1]
        let dx = second.x - first.x
        let dy = second.y - first.y
        let bends = points.dropFirst(2).contains { point in
            let crossX = dx * (point.y - first.y)
            let crossY = dy * (point.x - first.x)
            return abs(crossX - crossY) > 1
        }
        guard bends else { return nil }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        let bounds = Bounds(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        var picked = Set<NoteID>()
        for note in notes {
            let rect = frame(note)
            if bounds.intersects(rect) && intersects(rect) { picked.insert(note.id) }
        }
        return picked
    }

    private func intersects(_ rect: Bounds) -> Bool {
        guard var a = points.last else { return false }
        let center = Point(x: (rect.minX + rect.maxX) / 2, y: (rect.minY + rect.maxY) / 2)
        var inside = false
        for b in points {
            // Clip the segment's parameter interval against the horizontal and vertical slabs.
            var lo: Double = 0, hi: Double = 1
            func crosses(_ start: Double, _ end: Double, _ low: Double, _ high: Double) -> Bool {
                let delta = end - start
                if delta == 0 { return (low...high).contains(start) }
                let near = (low - start) / delta, far = (high - start) / delta
                lo = max(lo, min(near, far))
                hi = min(hi, max(near, far))
                return lo <= hi
            }
            if crosses(a.x, b.x, rect.minX, rect.maxX) && crosses(a.y, b.y, rect.minY, rect.maxY) { return true }
            if (a.y > center.y) != (b.y > center.y) {
                let intersection = a.x + (center.y - a.y) * (b.x - a.x) / (b.y - a.y)
                if center.x < intersection { inside.toggle() }
            }
            a = b
        }
        return inside
    }
}
