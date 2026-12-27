/// The wheel, the mod wheel and the pressure a source left away from rest, per track. The played track can change
/// while a wheel is held; its return then reaches the tracks it had bent too, as a pedal's lift does. A move away
/// from rest goes to the played track only.
public struct LiveExpression: Sendable {
    /// Per source and channel: the slots moved, a bit each. Sources fold as `LiveKeys` folds them.
    private var bent = [UInt64](repeating: 0, count: LiveKeys.sourceCapacity * 16)
    private var modulated = [UInt64](repeating: 0, count: LiveKeys.sourceCapacity * 16)
    private var pressed = [UInt64](repeating: 0, count: LiveKeys.sourceCapacity * 16)

    public init() {}

    /// The slots other than `slot`, the played one, that `status` must reach as well, a bit each.
    public mutating func others(source: UInt8, status: UInt8, _ data1: UInt8, _ data2: UInt8, slot: Int?) -> UInt64 {
        let index = Int(source) % LiveKeys.sourceCapacity * 16 + Int(status & 0x0F)
        let own: UInt64 = slot.map { (0..<UInt64.bitWidth).contains($0) ? 1 << UInt64($0) : 0 } ?? 0
        switch status & 0xF0 {
        case 0xE0: return Self.pass(&bent[index], own, atRest: data1 == 0 && data2 == 64)
        case 0xB0 where data1 == 1: return Self.pass(&modulated[index], own, atRest: data2 == 0)
        case 0xD0: return Self.pass(&pressed[index], own, atRest: data1 == 0)
        default: return 0
        }
    }

    /// `source` went away: the engine puts its tracks to rest, nothing waits for a return.
    public mutating func disconnect(_ source: UInt8) {
        let first = Int(source) % LiveKeys.sourceCapacity * 16
        for index in first..<first + 16 {
            bent[index] = 0
            modulated[index] = 0
            pressed[index] = 0
        }
    }

    private static func pass(_ slots: inout UInt64, _ own: UInt64, atRest: Bool) -> UInt64 {
        guard atRest else {
            slots |= own
            return 0
        }
        defer { slots = 0 }
        return slots & ~own
    }
}
