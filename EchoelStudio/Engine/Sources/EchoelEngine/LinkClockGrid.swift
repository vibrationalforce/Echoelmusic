/// A one-way Link session follower. The bridge never publishes a network state or audio.
/// Integer pulse indices belong to this session only. A peer can share phase, not its song position.
public struct LinkClockGrid: Sendable {
    public struct Edge: Equatable, Sendable {
        public let status: UInt8
        public let beat: Double
    }

    /// The on-device clock input accepts only group zero timing messages. Do not pass
    /// notes, parameter moves, SysEx payload words, MIDI reset or transport record commands.
    public static func accepts(_ word: UInt32) -> Bool {
        guard word >> 24 == 0x10 else { return false }
        switch (word >> 16) & 255 {
        case 0xF8, 0xFA, 0xFB, 0xFC: return word & 0xFFFF == 0
        case 0xF2: return word & 0x8080 == 0
        default: return false
        }
    }

    private var last: Int64?
    private var waitingAt: Int64?
    private var transport: Bool?
    private var running = false
    public private(set) var hasGap = false

    public init() {}

    /// Poll on the main actor. Each emitted pulse gets its exact host time from LinkKit.
    /// No retroactive Start on connection or wake. A new play edge queues the next downbeat.
    /// Supplying nil tracks tempo only. Dropping out never tries to fill a long gap.
    public mutating func edges(beat: Double, playing: Bool?, startedAt: Double? = nil) -> [Edge] {
        guard beat.isFinite, abs(beat) < 1e12 else { return loseClock() }
        let pulse = Int64((beat * 24).rounded(.down))
        guard let previous = last else {
            last = pulse
            transport = playing
            return []
        }
        let delta = pulse - previous
        guard delta >= -1, delta <= 8 else { return loseClock() }
        var result: [Edge] = []
        if playing != transport {
            if running && playing != true {
                result.append(Edge(status: 0xFC, beat: beat))
                running = false
            }
            waitingAt = nil
            if playing == true, transport == false {
                let request = startedAt.flatMap { $0.isFinite && abs($0 - beat) <= 4 ? $0 : nil } ?? beat
                waitingAt = Int64((request / 4).rounded(.up)) * 96
                if let target = waitingAt, target <= previous { waitingAt = target + 96 }
            }
            transport = playing
        }
        guard delta > 0 else { return result }
        for index in (previous + 1)...pulse {
            let at = Double(index) / 24
            if let target = waitingAt, index == target {
                result.append(Edge(status: 0xFA, beat: at))
                waitingAt = nil
                running = true
            }
            result.append(Edge(status: 0xF8, beat: at))
        }
        last = pulse
        hasGap = false
        return result
    }

    private mutating func loseClock() -> [Edge] {
        self = Self()
        hasGap = true
        return []
    }
}
