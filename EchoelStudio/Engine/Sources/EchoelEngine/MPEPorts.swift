import EchoelCore
import EchoelDSP

/// The MPE zones the connected keyboards announce (registered parameter 6), per source, and what
/// each member channel is bent, pressed and slid to. On such a channel one finger plays, so its
/// wheel, pressure and controller 74 belong to that finger's note and never to the whole
/// instrument. A keyboard that announces no zone is played exactly as before.
///
/// Pure and fixed-size: the MIDI thread hands it every channel message, and nothing here allocates.
public struct MPEPorts: Sendable {
    public enum Reading: Equatable, Sendable {
        /// The message plays the instrument as it would without a zone.
        case ordinary
        /// It only addresses a registered parameter: there is nothing to hear.
        case parameter
        /// It moves the notes held on its own channel.
        case finger(Expression)
    }

    /// One finger's change: what the voice does, and what a take keeps of it.
    public struct Expression: Equatable, Sendable {
        public let voice: EngineCore.NoteExpression
        public let take: LoopRecording.NoteControl?
    }

    private struct Channel: Sendable {
        var parameterHigh: UInt8 = 127
        var parameterLow: UInt8 = 127
        var addressed = false
        var bend = ControlChange.bendCentre
        var pressure: UInt8 = 0
        var slide: UInt8 = 64
    }

    private struct Port: Sendable {
        var zones = MPEFileZones()
        /// Full bend of a member, in cents: the lower zone's, the upper zone's.
        var lowerCents = 4_800
        var upperCents = 4_800
    }

    private var ports = [Port](repeating: Port(), count: LiveKeys.sourceCapacity)
    private var channels = [Channel](repeating: Channel(), count: LiveKeys.sourceCapacity * 16)

    public init() {}

    /// The name of the note a member channel plays, never zero; zero on any other channel. The top
    /// bit keeps it apart from a MIDI 2.0 key and from the sequencer.
    public func owner(source: UInt8, channel: UInt8) -> UInt64 {
        guard manager(source, channel) != nil else { return 0 }
        return 1 << 63 | UInt64(Int(source) % LiveKeys.sourceCapacity) << 8 | UInt64(channel & 15) << 1 | 1
    }

    /// The zone whose member `channel` is.
    private func manager(_ source: UInt8, _ channel: UInt8) -> Int? {
        let zones = ports[Int(source) % LiveKeys.sourceCapacity].zones, channel = Int(channel & 15)
        if zones.lower > 0, zones.members(of: 0).contains(channel) { return 0 }
        if zones.upper > 0, zones.members(of: 15).contains(channel) { return 15 }
        return nil
    }

    public mutating func receive(source: UInt8, status: UInt8, _ data1: UInt8, _ data2: UInt8) -> Reading {
        let port = Int(source) % LiveKeys.sourceCapacity, number = status & 15
        let at = port * 16 + Int(number)
        let member = manager(source, number) != nil
        switch status & 0xF0 {
        case 0xB0:
            switch data1 {
            case 101:
                channels[at].parameterHigh = data2
                channels[at].addressed = data2 != 127
                return .parameter
            case 100:
                channels[at].parameterLow = data2
                channels[at].addressed = data2 != 127
                return .parameter
            case 98, 99:
                (channels[at].parameterHigh, channels[at].parameterLow) = (127, 127)
                channels[at].addressed = true
                return .parameter
            case 6, 38, 96, 97:
                guard channels[at].addressed else { return .ordinary }
                enter(data1, data2, port: port, channel: Int(number), at: at)
                return .parameter
            case 74 where member:
                channels[at].slide = data2
                return .finger(slide(at))
            case 121 where member:
                (channels[at].bend, channels[at].pressure, channels[at].slide) = (ControlChange.bendCentre, 0, 64)
                return .finger(Expression(voice: .reset, take: .bend(0x8000_0000)))
            default: return .ordinary
            }
        case 0xD0 where member:
            channels[at].pressure = data1
            return .finger(pressure(at))
        case 0xE0 where member:
            channels[at].bend = Int(data1 & 0x7F) | Int(data2 & 0x7F) << 7
            return .finger(bend(at, source, number))
        default: return .ordinary
        }
    }

    /// What a note struck on `channel` starts with: the finger's place is sent before the strike.
    public func onset(source: UInt8, channel: UInt8, _ body: (Expression) -> Void) {
        guard manager(source, channel) != nil else { return }
        let at = Int(source) % LiveKeys.sourceCapacity * 16 + Int(channel & 15)
        if channels[at].bend != ControlChange.bendCentre { body(bend(at, source, channel)) }
        if channels[at].pressure != 0 { body(pressure(at)) }
        if channels[at].slide != 64 { body(slide(at)) }
    }

    /// The port went away; whatever comes in its place announces itself.
    public mutating func disconnect(_ source: UInt8) {
        let port = Int(source) % LiveKeys.sourceCapacity
        ports[port] = Port()
        for channel in port * 16..<(port + 1) * 16 { channels[channel] = Channel() }
    }

    private mutating func enter(_ entry: UInt8, _ value: UInt8, port: Int, channel: Int, at: Int) {
        guard channels[at].parameterHigh == 0 else { return }
        switch (channels[at].parameterLow, entry) {
        case (6, 6) where channel == 0 || channel == 15:
            ports[port].zones.announce(manager: channel, members: Int(value))
            // A new zone starts at rest and at ±48 semitones.
            if channel == 0 { ports[port].lowerCents = 4_800 } else { ports[port].upperCents = 4_800 }
            for index in port * 16..<(port + 1) * 16 {
                (channels[index].bend, channels[index].pressure, channels[index].slide) = (ControlChange.bendCentre, 0, 64)
            }
        case (0, 6), (0, 38):
            guard let zone = manager(UInt8(port), UInt8(channel)) else { return }
            let before = zone == 0 ? ports[port].lowerCents : ports[port].upperCents
            let cents = entry == 6 ? Int(value) * 100 : before / 100 * 100 + Swift.min(Int(value), 99)
            if zone == 0 { ports[port].lowerCents = cents } else { ports[port].upperCents = cents }
        default: break
        }
    }

    private func bend(_ at: Int, _ source: UInt8, _ channel: UInt8) -> Expression {
        let port = ports[Int(source) % LiveKeys.sourceCapacity]
        let cents = manager(source, channel) == 15 ? port.upperCents : port.lowerCents
        let point = Note.PitchBend(offset: 0, wheel: channels[at].bend, cents: cents)
        return Expression(voice: .bend(semitones: Float(point.semitones(own: 2))), take: .bend(point.value, range: point.range))
    }

    private func pressure(_ at: Int) -> Expression {
        Expression(voice: .pressure(UMP.scaleUp(UInt32(channels[at].pressure & 0x7F), from: 7, to: 32)), take: nil)
    }

    private func slide(_ at: Int) -> Expression {
        Expression(voice: .brightness(UMP.scaleUp(UInt32(channels[at].slide & 0x7F), from: 7, to: 32)), take: nil)
    }
}
