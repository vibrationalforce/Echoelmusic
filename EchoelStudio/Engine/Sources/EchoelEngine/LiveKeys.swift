import EchoelCore
import Foundation

/// The keys a musician holds on the live instrument. Each held key remembers the slot it went to
/// and the pitch it sounds, so its release ends exactly that note, whatever changed while it was
/// down: the live track, the key, the scale. Pure and fixed-size: the MIDI thread hands it a key
/// and gets back the notes to send, at most three, without allocating.
///
/// The instrument hears no MIDI channel (a built-in kernel takes the bytes without it, a hosted
/// unit gets every note on channel 1), so two keys that sound one pitch in one slot share one
/// note there. Three rules keep every slot's pitches paired, one note-on, then its note-off:
/// - A release ends the pitch latched at the press, never the key's pitch as it maps now.
/// - A key that sounds a pitch another held key already sounds strikes it again (off, then on);
///   the pitch ends with the last key that holds it.
/// - A held key struck again without a release first ends what it held, also in another slot.
/// A release of a key that was never pressed sends nothing: a note-off for a pitch it did not
/// start would cut one the arrangement or another key plays.
///
/// A held key belongs to its SOURCE, channel and key (Codex handover S4): two keyboards on
/// channel 1 holding the same key are two holders of one pitch, so the first to let go sends no
/// note-off while the other still holds it. Sources are small numbers the caller assigns
/// (`sourceCapacity` of them; a larger number folds onto one of those). `defaultSource` is what
/// the channel-only calls use. A source that goes away is released with `releaseNext(source:)`.
/// None of this gives a source its own voice or expression: it only decides when a pitch ends.
public struct LiveKeys: Sendable {
    /// The sources told apart; a source number past this folds onto one of them.
    /// Computed, not stored: a stored static is a lazy global, and the MIDI thread reads it.
    public static var sourceCapacity: Int { 8 }
    /// The source the calls without one use.
    public static let defaultSource: UInt8 = 0

    /// CoreMIDI's connection context carries an endpoint's 32-bit identity plus the
    /// app's flag in bit 40 or 41. Keep the chosen monitor number in unused bits
    /// 32...34. Restore the original identifier before clock, scene, MPE and UMP use.
    public struct PortTag: Sendable {
        public let encoded: UInt

        public init(encoded: UInt) { self.encoded = encoded }
        public var identifier: UInt { encoded & ~(UInt(7) << 32) }
        public var source: UInt8 { UInt8((encoded >> 32) & 7) }

        /// Main thread, once per connection. Reserve zero for the screen. A full table
        /// cannot accept another port: sharing a slot lets either disconnect release
        /// the other port's keys, sustain and bend. Retry after a slot becomes free.
        public init?(identifier: UInt, occupied: some Sequence<UInt8>) {
            let capacity = LiveKeys.sourceCapacity - 1
            let preferred = Int(identifier % UInt(capacity))
            var used: UInt8 = 0
            for number in occupied { used |= 1 << number }
            for offset in 0..<capacity {
                let candidate = 1 + (preferred + offset) % capacity
                if used & (1 << candidate) == 0 {
                    encoded = (identifier & ~(UInt(7) << 32)) | (UInt(candidate) << 32)
                    return
                }
            }
            return nil
        }

        /// Main-thread status for the current scan. Keep device names out of announcements.
        public static func warning(waiting: Int, failed: Int) -> String? {
            var lines: [String] = []
            if waiting > 0 {
                let count = waiting == 1 ? "1 input waiting" : "\(waiting) inputs waiting"
                lines.append("Live MIDI limit \(LiveKeys.sourceCapacity - 1). \(count). Disconnect an unused input.")
            }
            if failed > 0 {
                lines.append(failed == 1 ? "1 MIDI input failed to connect." : "\(failed) MIDI inputs failed to connect.")
            }
            return lines.isEmpty ? nil : lines.joined(separator: " ")
        }
    }

    /// One note to send.
    public struct Message: Equatable, Sendable {
        public let slot: Int
        public let channel: UInt8
        public let pitch: UInt8
        /// 0 ends the note.
        public let velocity: UInt8

        /// Note-on, or note-off for velocity 0.
        public var status: UInt8 { (velocity > 0 ? 0x90 : 0x80) | channel }
    }

    /// The notes one key produces, in the order to send them: none, one, or a release before a strike.
    public struct Output: RandomAccessCollection, Equatable, Sendable {
        public private(set) var count = 0
        private var first = Output.none, second = Output.none, third = Output.none
        private static let none = Message(slot: 0, channel: 0, pitch: 0, velocity: 0)

        public init() {}

        public var startIndex: Int { 0 }
        public var endIndex: Int { count }

        public subscript(position: Int) -> Message {
            switch position {
            case 0: first
            case 1: second
            default: third
            }
        }

        mutating func append(_ message: Message) {
            switch count {
            case 0: first = message
            case 1: second = message
            default: third = message
            }
            count = Swift.min(count + 1, 3)
        }
    }

    /// The pitch each key plays, by key: 128 entries. Nil plays every key as itself, and so does a
    /// table of another length.
    public var lock: [UInt8]?

    /// By source × channel × key: the slot a held key sounds in, -1 while it is up, and the pitch
    /// it sounds. Allocated once, here; nothing on the MIDI thread grows them.
    private var slots = [Int16](repeating: -1, count: LiveKeys.nativeStart + LiveKeys.nativeCapacity)
    private var pitches = [UInt8](repeating: 0, count: LiveKeys.nativeStart + LiveKeys.nativeCapacity)

    /// How many notes were struck so far. It only rises, so a look now and then also finds the note
    /// that began and ended since the last one.
    public private(set) var strikes: UInt64 = 0

    /// Whether a key, a pad or the note editor holds a note now.
    public var isHolding: Bool { slots.contains { $0 >= 0 } }

    // A separate holder for the editor. It cannot collide with a MIDI port or an on-screen key.
    private static let previewIndex = sourceCapacity * 16 * 128

    // Native groups and endpoints have their own holders even when two strikes retrigger
    // the same sounding pitch. Only held keys occupy this preallocated controller-thread pool.
    private static let nativeStart = previewIndex + 1
    static let nativeCapacity = 1_024
    private var nativeOwners = [UInt64](repeating: 0, count: LiveKeys.nativeCapacity)

    private func nativeIndex(_ owner: UInt64) -> Int? {
        for i in nativeOwners.indices where nativeOwners[i] == owner && slots[Self.nativeStart + i] >= 0 {
            return Self.nativeStart + i
        }
        return nil
    }

    public mutating func preview(pitch: UInt8, velocity: UInt8, slot: Int) -> Output {
        guard pitch < 128, velocity > 0, velocity < 128, slot >= 0, slot <= Int(Int16.max) else { return Output() }
        return press(at: Self.previewIndex, channel: 0, pitch: pitch, velocity: velocity, slot: slot)
    }

    public mutating func endPreview() -> Output {
        release(at: Self.previewIndex, channel: 0)
    }

    public init(lock: [UInt8]? = nil) {
        self.lock = lock
    }

    /// The table that holds a controller's keys in the song's key and scale: each key to the
    /// nearest pitch in it, a tie to the lower one. Nil — every key as itself — where there is
    /// nothing to hold: a chromatic scale or one this build does not know, and a drum kit, whose
    /// keys pick a drum rather than a pitch. A plugin is held like the synth; a drum plugin cannot
    /// be told apart, so the musician turns the switch off for it.
    public static func lock(for context: MusicalContext, device: InstrumentDevice) -> [UInt8]? {
        guard context.scale != .chromatic else { return nil }
        switch device {
        case .synth, .sampler, .plugin: return (0...127).map { (key: Int) -> UInt8 in UInt8(context.nearest(key)) }
        case .drums, .unrecognized: return nil
        }
    }

    /// The table for a track's instrument: as `lock(for:device:)`, except that a sampler whose file
    /// is cut into slices is not held. Its keys pick a slice rather than a pitch, as a drum kit's
    /// pick a drum; bent to the scale, a key would play its neighbour's slice and some slices
    /// could not be played at all.
    public static func lock(for context: MusicalContext, instrument: InstrumentSettings) -> [UInt8]? {
        if instrument.device == .sampler, let slices = instrument.slices, !slices.isEmpty { return nil }
        return lock(for: context, device: instrument.device)
    }

    /// No key is held any more; sends nothing. For a new engine core, which has none of the notes.
    public mutating func reset() {
        for index in slots.indices { slots[index] = -1 }
    }

    /// No key is held in `slot` any more; sends nothing. For all sound off or all notes off on that
    /// slot, which end its notes without their releases: a latch left there would make a later key
    /// on the same pitch hold its note on. Keys held in other slots keep theirs, and their notes.
    public mutating func reset(slot: Int) {
        let slot = Int16(clamping: slot)
        for index in slots.indices where slots[index] == slot { slots[index] = -1 }
    }

    /// A key went down on `channel`, to sound in `slot`. Velocity 0 is a release.
    public mutating func press(channel: UInt8, key: UInt8, velocity: UInt8, slot: Int) -> Output {
        press(source: Self.defaultSource, channel: channel, key: key, velocity: velocity, slot: slot)
    }

    /// A key came up on `channel`.
    public mutating func release(channel: UInt8, key: UInt8) -> Output {
        release(source: Self.defaultSource, channel: channel, key: key)
    }

    /// A key of `source` went down on `channel`, to sound in `slot`. Velocity 0 is a release.
    public mutating func press(source: UInt8, channel: UInt8, key: UInt8, velocity: UInt8, slot: Int, owner: UInt64 = 0) -> Output {
        guard velocity & 0x7F > 0 else { return release(source: source, channel: channel, key: key, owner: owner) }
        let channel = channel & 0x0F
        let index: Int
        if owner == 0 {
            index = Self.index(source, channel, key)
        } else if let held = nativeIndex(owner) {
            index = held
        } else {
            guard let free = nativeOwners.indices.first(where: { slots[Self.nativeStart + $0] < 0 }) else { return Output() }
            nativeOwners[free] = owner
            index = Self.nativeStart + free
        }
        return press(at: index, channel: channel, pitch: sounding(key & 0x7F), velocity: velocity, slot: slot)
    }

    private mutating func press(at index: Int, channel: UInt8, pitch: UInt8, velocity: UInt8, slot: Int) -> Output {
        let slot = Int16(clamping: slot)
        var output = Output()
        if slots[index] >= 0 {
            // Struck again without a release: what it held ends first, in its own slot.
            output = release(at: index, channel: channel)
        }
        if holder(slot: slot, pitch: pitch, besides: index) != nil {
            output.append(Message(slot: Int(slot), channel: channel, pitch: pitch, velocity: 0))
        }
        slots[index] = slot
        pitches[index] = pitch
        strikes &+= 1
        output.append(Message(slot: Int(slot), channel: channel, pitch: pitch, velocity: velocity & 0x7F))
        return output
    }

    /// A key of `source` came up on `channel`.
    public mutating func release(source: UInt8, channel: UInt8, key: UInt8, owner: UInt64 = 0) -> Output {
        if owner != 0 {
            guard let index = nativeIndex(owner) else { return Output() }
            return release(at: index, channel: channel & 0x0F)
        }
        let channel = channel & 0x0F
        return release(at: Self.index(source, channel, key), channel: channel)
    }

    /// `source` went away (unplugged, or its connection reset): ends one of its held keys and
    /// returns what to send for it — nothing when another holder keeps the pitch. Nil once the
    /// source holds no key; call it until nil. Keys of other sources keep theirs.
    public mutating func releaseNext(source: UInt8) -> Output? {
        let base = Self.index(source, 0, 0)
        for index in base..<(base + 16 * 128) where slots[index] >= 0 {
            return release(at: index, channel: UInt8((index - base) / 128))
        }
        return nil
    }

    /// Release one physical endpoint's MIDI 2 holders across all groups. The packed owner
    /// is made by UMP.Message.liveNoteOwner before the scale lock maps its key.
    public mutating func releaseNext(nativeSource: UInt64) -> Output? {
        for i in nativeOwners.indices where slots[Self.nativeStart + i] >= 0 && nativeOwners[i] >> 16 == nativeSource {
            return release(at: Self.nativeStart + i, channel: UInt8((nativeOwners[i] >> 8) & 15))
        }
        return nil
    }

    private mutating func release(at index: Int, channel: UInt8) -> Output {
        let slot = slots[index]
        var output = Output()
        guard slot >= 0 else { return output }
        slots[index] = -1
        let pitch = pitches[index]
        if holder(slot: slot, pitch: pitch, besides: index) == nil {
            output.append(Message(slot: Int(slot), channel: channel, pitch: pitch, velocity: 0))
        }
        return output
    }

    /// Where a held key's poly pressure belongs: the slot its press went to and the pitch the press
    /// latched, so under a key lock the pressure reaches the note the key sounds, whatever the key
    /// maps to now. Nil while the key is up.
    public func held(source: UInt8, channel: UInt8, key: UInt8, owner: UInt64 = 0) -> (slot: Int, pitch: UInt8)? {
        let index: Int
        if owner == 0 {
            index = Self.index(source, channel & 0x0F, key)
        } else {
            guard let held = nativeIndex(owner) else { return nil }
            index = held
        }
        guard slots[index] >= 0 else { return nil }
        return (Int(slots[index]), pitches[index])
    }

    /// The pitch `key` sounds now, as a press would latch it.
    public func pitch(forKey key: UInt8) -> UInt8 { sounding(key & 0x7F) }

    /// The pitch `key` sounds now.
    private func sounding(_ key: UInt8) -> UInt8 {
        guard let lock, lock.count == 128 else { return key }
        return lock[Int(key)] & 0x7F
    }

    /// Another held key that sounds `pitch` in `slot`, on any channel of any source.
    private func holder(slot: Int16, pitch: UInt8, besides index: Int) -> Int? {
        for other in slots.indices where other != index && slots[other] == slot && pitches[other] == pitch {
            return other
        }
        return nil
    }

    private static func index(_ source: UInt8, _ channel: UInt8, _ key: UInt8) -> Int {
        (Int(source) % sourceCapacity * 16 + Int(channel & 0x0F)) * 128 + Int(key & 0x7F)
    }
}
