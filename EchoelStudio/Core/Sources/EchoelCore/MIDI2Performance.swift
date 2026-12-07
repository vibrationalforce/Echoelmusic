import Foundation

/// An optional M2-116-U MIDI Clip File. Its 24,000 ticks per quarter at 120 BPM
/// make one tick exactly one 48 kHz recorder frame, independent of the project tempo.
public struct MIDI2Performance: Sendable {
    public struct Event: Sendable, Equatable {
        public let frame: Int64
        public let first: UInt32
        public let second: UInt32
    }

    public struct Sequence: Sendable {
        public let events: [Event]
        public let endFrame: Int64
    }

    private var pending: [(source: UInt64, event: Event)] = []
    private var source: UInt64?
    private var disconnectedAt: Int64?
    private var overflow = false

    public init() {}

    /// Keep the first native endpoint that strikes a note, including its setup before
    /// the strike. A group is part of a note's address, never a device identifier.
    public mutating func receive(source incoming: UInt64, frame: Int64, first: UInt32, second: UInt32) {
        guard !overflow, disconnectedAt == nil, source == nil || source == incoming, frame >= 0,
              Self.channelVoice(first, second) else { return }
        if source == nil, (first >> 20) & 15 == 9 {
            source = incoming
            pending.removeAll { $0.source != incoming }
        }
        guard pending.count < MPEPerformance.maximumEvents else {
            pending.removeAll()
            overflow = true
            return
        }
        pending.append((incoming, Event(frame: frame, first: first, second: second)))
    }

    public mutating func disconnected(_ incoming: UInt64, at frame: Int64) {
        guard source == incoming, disconnectedAt == nil else { return }
        disconnectedAt = max(0, frame)
    }

    /// Only recognized channel-voice messages may be sent to the chosen output.
    /// Reserved bytes are never interpreted as another message or transmitted as SysEx.
    private static func channelVoice(_ first: UInt32, _ second: UInt32) -> Bool {
        guard first >> 28 == 4 else { return false }
        let data = first & 0xffff
        switch (first >> 20) & 15 {
        case 0, 1, 8, 9: return data & 0x8000 == 0
        case 2...5: return data & 0x8080 == 0
        case 6, 10, 11: return data & 0x80ff == 0
        case 12: return data & 0xfffe == 0 && second & 0x80ff_8080 == 0
        case 13, 14: return data == 0
        case 15: return data & 0x80fc == 0 && second == 0
        default: return false
        }
    }

    private struct Sounding {
        var notes = Set<UInt32>()
        var pedals = Set<UInt32>()

        mutating func apply(_ event: Event) {
            let lane = event.first & 0x0f0f_0000
            let key = lane | (event.first & 0x7f00)
            switch (event.first >> 20) & 15 {
            case 8: notes.remove(key)
            case 9: notes.insert(key)
            case 11:
                let cc = (key >> 8) & 127
                if [64, 66, 69].contains(cc) {
                    if event.second >= 0x8000_0000 { pedals.insert(key) } else { pedals.remove(key) }
                }
                if cc == 120 || cc == 123 { notes = notes.filter { $0 & 0x0f0f_0000 != lane } }
                if cc == 121 { pedals = pedals.filter { $0 & 0x0f0f_0000 != lane } }
            default: break
            }
        }
    }

    private static let delta: UInt32 = 0x0040_0000
    private static let maxDelta: Int64 = 0x000f_ffff
    // Bound sparse untrusted durations as well as bytes. Longer than a full day of recording.
    private static let maxFrame: Int64 = 48_000 * 60 * 60 * 30
    private static let preamble: [UInt32] = [
        0x534d4632, 0x434c4950, // SMF2CLIP
        delta, 0x0030_5dc0, // DCTPQ, 24,000
        delta, 0xf020_0000, 0, 0, 0, // Start of Clip
        delta, 0xd010_0000, 50_000_000, 0, 0, // 120 BPM, units of 10 ns
        delta, 0xd010_0001, 0x0402_0800, 0, 0 // 4/4 time signature
    ]

    public func file(until end: Int64) throws -> Data? {
        guard !overflow, (0...Self.maxFrame).contains(end) else { throw MPEPerformance.CaptureError.tooLong }
        guard source != nil else { return nil }
        let stop = min(end, disconnectedAt ?? end)
        var data = Data()
        func word(_ value: UInt32) {
            var big = value.bigEndian
            withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
        }
        Self.preamble.forEach(word)
        var previous: Int64 = 0
        func delta(to frame: Int64) {
            var gap = frame - previous
            while gap > Self.maxDelta {
                word(Self.delta | UInt32(Self.maxDelta))
                word(0) // NOOP after a full DCS, M2-116-U §3.2.2
                gap -= Self.maxDelta
            }
            word(Self.delta | UInt32(gap))
            previous = frame
        }
        var sounding = Sounding()
        // CoreMIDI can deliver an older timestamp after a newer one. Stable sorting
        // preserves the wire order for messages at the same frame.
        for item in pending.sorted(by: { $0.event.frame < $1.event.frame }) {
            let event = item.event
            delta(to: min(event.frame, stop))
            word(event.first)
            word(event.second)
            sounding.apply(event)
        }
        for key in sounding.notes.sorted() {
            delta(to: stop)
            word(0x4080_0000 | key)
            word(0)
        }
        for key in sounding.pedals.sorted() {
            delta(to: stop)
            word(0x40b0_0000 | key)
            word(0)
        }
        delta(to: end)
        [0xf021_0000, 0, 0, 0].forEach(word)
        guard data.count <= MPEPerformance.maximumBytes else { throw MPEPerformance.CaptureError.tooLong }
        return data
    }

    /// Reads the bounded subset written by this recorder. No playback of file headers,
    /// Flex Data, properties, stream control or events after End of Clip.
    public static func read(_ data: Data) throws -> Sequence {
        let invalid = CocoaError(.fileReadCorruptFile)
        guard data.count >= preamble.count * 4 + 20, data.count <= MPEPerformance.maximumBytes,
              data.count.isMultiple(of: 4) else { throw invalid }
        let bytes = Array(data)
        var i = 0
        func word() throws -> UInt32 {
            guard i <= bytes.count - 4 else { throw invalid }
            let value = bytes[i..<i + 4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            i += 4
            return value
        }
        for expected in preamble {
            guard try word() == expected else { throw invalid }
        }
        var frame: Int64 = 0
        var events: [Event] = []
        var sounding = Sounding()
        while i < bytes.count {
            let dcs = try word()
            guard dcs >> 20 == delta >> 20 else { throw invalid }
            frame += Int64(dcs & UInt32(maxDelta))
            guard frame <= maxFrame else { throw invalid }
            let first = try word()
            if first == 0, dcs == delta | UInt32(maxDelta) { continue }
            if first == 0xf021_0000 {
                guard try word() == 0, try word() == 0, try word() == 0, i == bytes.count,
                      sounding.notes.isEmpty, sounding.pedals.isEmpty,
                      events.contains(where: { ($0.first >> 20) & 15 == 9 }) else { throw invalid }
                return Sequence(events: events, endFrame: frame)
            }
            let second = try word()
            guard channelVoice(first, second), events.count < MPEPerformance.maximumEvents + 33_536 else { throw invalid }
            let event = Event(frame: frame, first: first, second: second)
            sounding.apply(event)
            events.append(event)
        }
        throw invalid
    }
}
