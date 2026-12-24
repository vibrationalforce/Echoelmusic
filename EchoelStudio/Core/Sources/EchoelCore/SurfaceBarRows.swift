import Foundation

/// A single copy of each surface button owns its entire cell, including the visual gutter.
/// Keep complete rows balanced when the available width cannot fit all seven buttons.
public struct SurfaceBarRows {
    public static let target: CGFloat = 48
    public let width: CGFloat
    public let rows: Int
    private let count: Int
    private let columns: Int

    public init(count: Int, available: CGFloat?) {
        let n = max(0, count)
        let ideal = CGFloat(n) * Self.target
        let span = max(Self.target, available.flatMap { $0.isFinite ? $0 : nil } ?? ideal)
        let capacity = span >= ideal ? max(n, 1) : max(1, Int(span / Self.target))
        let lines = n == 0 ? 0 : 1 + (n - 1) / capacity
        self.count = n
        self.width = n == 0 ? 0 : span
        self.rows = lines
        self.columns = lines == 0 ? 1 : 1 + (n - 1) / lines
    }

    /// The final row shares all remaining width, with no empty touch targets.
    public func cell(at index: Int) -> (row: Int, leading: CGFloat, width: CGFloat) {
        precondition((0..<count).contains(index))
        let row = index / columns
        let first = row * columns
        let cells = min(columns, count - first)
        let step = width / CGFloat(cells)
        return (row, CGFloat(index - first) * step, step)
    }
}
