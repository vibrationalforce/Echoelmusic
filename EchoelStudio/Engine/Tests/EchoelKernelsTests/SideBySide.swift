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

/// A value handed to work done side by side that the compiler cannot see is safe to hand over.
/// The caller sees to it: the workers only read it, or each touches a part of its own.
struct Apart<Value>: @unchecked Sendable {
    let value: Value
}
