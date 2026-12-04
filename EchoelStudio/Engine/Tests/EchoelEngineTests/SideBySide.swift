import Foundation

/// The results of work done side by side: a slot an index, each written once by the worker that
/// owns it and read when all have ended.
private final class Slots<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Value?]

    init(_ count: Int) { values = [Value?](repeating: nil, count: count) }

    func put(_ value: Value, at index: Int) {
        lock.lock()
        values[index] = value
        lock.unlock()
    }

    var all: [Value] {
        lock.lock()
        defer { lock.unlock() }
        return values.compactMap { $0 }
    }
}

/// `count` pieces of work on the machine's cores at once, each handed its index; what they return,
/// in the order of the indices. For renders that share nothing.
///
/// Why it is here: a debug build of the mastering chain on the macOS machine that runs these tests
/// is sixteen times slower than on the Linux one (`DeepmasterTests`' nine settings sample for
/// sample: 7.6 s here, 124 s there, 2026-12-04). The tests that play it through every parameter,
/// one render after another, took that job past its hour. Nothing about a render changes side by
/// side; only the wait does.
func sideBySide<Value>(_ count: Int, _ work: @Sendable (Int) -> Value) -> [Value] {
    let slots = Slots<Value>(count)
    DispatchQueue.concurrentPerform(iterations: count) { index in
        slots.put(work(index), at: index)
    }
    return slots.all
}

/// `sideBySide`, with the pieces `first` names started before the others: the longest ones, so
/// none of them is begun last and left to run alone while the other cores wait. What the pieces
/// return comes back in the order of their indices, as `sideBySide` gives it.
func sideBySide<Value>(_ count: Int, startingWith first: [Int], _ work: @Sendable (Int) -> Value) -> [Value] {
    let leading = first.filter { $0 >= 0 && $0 < count }
    let order = leading + (0..<count).filter { !leading.contains($0) }
    let started = sideBySide(order.count) { k in (index: order[k], value: work(order[k])) }
    var back = [Value?](repeating: nil, count: count)
    for piece in started { back[piece.index] = piece.value }
    return back.compactMap { $0 }
}

/// A value handed to work done side by side that the compiler cannot see is safe to hand over.
/// The caller sees to it: the workers only read it, or each touches a part of its own.
struct Apart<Value>: @unchecked Sendable {
    let value: Value
}
