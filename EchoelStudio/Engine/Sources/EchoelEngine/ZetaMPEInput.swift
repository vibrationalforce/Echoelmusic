import EchoelDSP

/// One physical MIDI 1 lower zone, explicitly chosen for the direct Zeta track.
/// The router serializes this state with screen keys and input changes. Event order
/// is preserved all the way to the existing live ring. Original capture and thru
/// see the original bytes upstream. No member bend is a track pitch-wheel event.
public struct ZetaMPEInput: Sendable {
    public enum Event: Equatable, Sendable {
        case note(channel: UInt8, pitch: UInt8, velocity: UInt8, record: Bool, lift: UInt8 = 0)
        case expression(channel: UInt8, pitch: UInt8, EngineCore.NoteExpression)
        case silence(channel: UInt8)

        public func send(to core: EngineCore, slot: Int) {
            switch self {
            case let .note(channel, pitch, velocity, _, lift):
                let kind: UInt8 = velocity == 0 ? 0x80 : 0x90
                core.playLive(slot: slot, status: kind | channel, pitch, velocity == 0 ? lift : velocity,
                              noteOwner: ZetaMember.owner(channel: channel))
            case let .silence(channel):
                core.silenceZetaMember(slot: slot, channel: channel)
            case let .expression(channel, pitch, value):
                core.applyLiveNoteExpression(value, slot: slot, pitch: pitch, owner: ZetaMember.owner(channel: channel))
            }
        }
    }

    private struct Expression: Sendable {
        var bend: UInt32 = UMP.centre32
        var slide: UInt32 = UMP.centre32
        var pressure: UInt32 = 0
    }

    private struct Member: Sendable {
        var key: UInt8?
        var pitch: UInt8 = 0
        var pedalled = false
        var lift: UInt8 = 0
        var gesture = Expression()
    }

    private var members = Array(repeating: Member(), count: 16)
    private var sustain = false
    private var managerBend: Int64 = 0

    public init() {}

    /// A manager bend spans two semitones. Sum in the member's 48-semitone
    /// range and saturate at the ends. Unrelated keyboards stay in tune.
    private func bend(_ member: Int) -> UInt32 {
        UInt32(clamping: Int64(members[member].gesture.bend) + managerBend)
    }

    private mutating func end(_ member: Int, emit: (Event) -> Void) {
        let tone = members[member]
        members[member] = Member()
        guard tone.key != nil else { return }
        // The editable score holds one note per pitch. Live voices and the
        // original performance keep every channel, including exact unisons.
        let last = !members.contains { $0.key != nil && $0.pitch == tone.pitch }
        emit(.note(channel: UInt8(member), pitch: tone.pitch, velocity: 0, record: last, lift: tone.lift))
    }

    /// Route changes, a disconnect or a panic also clear pre-strike expression.
    public mutating func reset(emit: (Event) -> Void) {
        sustain = false
        managerBend = 0
        for member in 1...15 { end(member, emit: emit) }
    }

    /// Returns false for traffic handled by ordinary MIDI routing. The key is
    /// resolved through the scale lock only on attack. Releases use its latched pitch.
    @discardableResult
    public mutating func receive(_ message: MPEZone.Message, mappedPitch: UInt8,
                                 emit: (Event) -> Void) -> Bool {
        let channel = message.channel
        let member = Int(channel)
        let kind = message.status & 0xF0
        let a = message.data1, b = message.data2
        if channel == MPEZone.masterChannel {
            switch kind {
            case 0xB0 where a == 120 || a == 123:
                reset(emit: emit)
                if a == 120 { emit(.silence(channel: channel)) }
            case 0xB0 where a == 64 || a == 121:
                sustain = a == 64 && b >= 64
                if !sustain {
                    for i in 1...15 where members[i].pedalled { end(i, emit: emit) }
                }
                if a == 121 {
                    managerBend = 0
                    for i in 1...15 {
                        members[i].gesture = Expression()
                        if members[i].key != nil { emit(.expression(channel: UInt8(i), pitch: members[i].pitch, .reset)) }
                    }
                }
            case 0xE0:
                managerBend = (Int64(Self.wheel(a, b)) - Int64(UMP.centre32)) / 24
                for i in 1...15 where members[i].key != nil && !members[i].pedalled {
                    emit(.expression(channel: UInt8(i), pitch: members[i].pitch, .pitchBend(bend(i))))
                }
            default: return false
            }
            return true
        }

        let pitch = members[member].pitch
        let down = members[member].key != nil && !members[member].pedalled
        let expression: EngineCore.NoteExpression
        switch kind {
        case 0x90 where b > 0:
            if members[member].key != nil {
                let pending = members[member].pedalled ? members[member].gesture : Expression()
                end(member, emit: emit)
                members[member].gesture = pending
            }
            members[member].key = a
            let struck = mappedPitch & 127
            members[member].pitch = struck
            emit(.note(channel: channel, pitch: struck, velocity: b, record: true))
            let onset = members[member].gesture
            let wheel = bend(member)
            if wheel != UMP.centre32 { emit(.expression(channel: channel, pitch: struck, .pitchBend(wheel))) }
            if onset.pressure != 0 { emit(.expression(channel: channel, pitch: struck, .pressure(onset.pressure))) }
            if onset.slide != UMP.centre32 { emit(.expression(channel: channel, pitch: struck, .brightness(onset.slide))) }
            return true
        case 0x80, 0x90:
            // A key pressed before this route was armed still belongs to LiveKeys.
            guard members[member].key == a else { return false }
            guard !members[member].pedalled else { return true }
            members[member].lift = kind == 0x80 ? b : 0
            if sustain {
                members[member].pedalled = true
                members[member].gesture = Expression()
            } else {
                end(member, emit: emit)
            }
            return true
        case 0xB0 where a == 120 || a == 123:
            end(member, emit: emit)
            if a == 120 { emit(.silence(channel: channel)) }
            return true
        case 0xB0 where a == 121:
            members[member].gesture = Expression()
            expression = .reset
        case 0xB0 where a == MPEZone.slideController:
            let value = UMP.scaleUp(UInt32(b), from: 7, to: 32)
            members[member].gesture.slide = value
            expression = .brightness(value)
        case 0xD0:
            let value = UMP.scaleUp(UInt32(a), from: 7, to: 32)
            members[member].gesture.pressure = value
            expression = .pressure(value)
        case 0xE0:
            members[member].gesture.bend = Self.wheel(a, b)
            expression = .pitchBend(bend(member))
        default: return false
        }
        if down {
            emit(.expression(channel: channel, pitch: pitch, expression))
            if expression == .reset && managerBend != 0 {
                emit(.expression(channel: channel, pitch: pitch, .pitchBend(bend(member))))
            }
        }
        return true
    }

    private static func wheel(_ low: UInt8, _ high: UInt8) -> UInt32 {
        UMP.scaleUp(UInt32(low) | UInt32(high) << 7, from: 14, to: 32)
    }
}
