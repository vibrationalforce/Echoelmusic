/// What sounds in each slot's instrument and who started it: the pitches a live key holds and the
/// pitches the sequencer started and has not ended. A seek, a jump or the loop's wrap while the
/// song plays on reads it to end only the sequencer's notes in a slot where a key is held live,
/// instead of sending all notes off there (`EngineCore.releaseNotesAfterMove`). Whenever that is
/// not provably enough, `keepsLiveNotes` is false and the slot is swept as before.
///
/// Render thread only. Everything is allocated in `init`; every method is bit arithmetic on that
/// storage, guarded by the slot's range, so the render thread calls them freely. No stored static.
final class SoundingNotes {
    /// A live port that moved a hosted unit's control last, without retaining the unit.
    struct Writer {
        var source: UInt8
        var unit: ObjectIdentifier
    }

    /// What a hosted unit has only one of for all its ports, and what brings it back to rest.
    enum HostedControl { case wheel, modulation, pressure }

    struct Slot {
        /// Pitches a live note-on put into the instrument and no live note-off has ended.
        var liveLow: UInt64 = 0
        var liveHigh: UInt64 = 0
        /// Pitches the sequencer started and has not ended: what it still owes a note-off for.
        var owedLow: UInt64 = 0
        var owedHigh: UInt64 = 0
        /// The sequencer sent a controller or a bend since the slot was last swept: its pedal or
        /// wheel may be off rest, and only all notes off puts them back.
        var sequencerMoved = false
        /// The sequencer left the wheel off centre and nobody has moved it since.
        var sequencerBent = false
        /// The slot was swept, so what the song set there before the playhead is gone.
        var owesControls = true
        /// The last live sustain pedal (controller 64) was down.
        var livePedal = false
        /// The synth has a shared pitch and modulation wheel. Each follows its last
        /// writer. Sustain stays down as long as any of LiveKeys' eight sources holds it.
        var synthWheel: UInt8?
        var synthModulation: UInt8?
        var synthPedals: UInt8 = 0
        /// A hosted unit receives all channels on a single wheel, one modulation wheel and one
        /// channel pressure. Keep only the most recent writer of each that is off rest.
        var hostedWheel: Writer?
        var hostedModulation: Writer?
        var hostedPressure: Writer?
        /// The last live CC64 writer can be a different port from the wheel.
        var hostedPedal: Writer?
        /// A sequenced note ended while the live pedal was down: the instrument still holds it,
        /// parked under the pedal, although it is no longer owed.
        var parkedUnderPedal = false

        subscript(_ control: HostedControl) -> Writer? {
            get {
                switch control {
                case .wheel: hostedWheel
                case .modulation: hostedModulation
                case .pressure: hostedPressure
                }
            }
            set {
                switch control {
                case .wheel: hostedWheel = newValue
                case .modulation: hostedModulation = newValue
                case .pressure: hostedPressure = newValue
                }
            }
        }
    }

    private let slots: UnsafeMutablePointer<Slot>
    private let targets: UnsafeMutablePointer<Double>

    /// Reuse the sequencer/live masks, so releases, panic and disconnect share one truth.
    /// No allocation on the audio thread, even when starting a chord.
    func anchor(_ slot: Int, excluding pitch: UInt8) -> Double? {
        guard (0..<count).contains(slot) else { return nil }
        let held = slots[slot]
        let lo = (held.liveLow | held.owedLow) & ~(UInt64(1) << Int(pitch))
        let hi = (held.liveHigh | held.owedHigh) & ~(UInt64(1) << (Int(pitch) - 64))
        let index = lo != 0 ? lo.trailingZeroBitCount : 64 + hi.trailingZeroBitCount
        guard index < 128 else { return nil }
        let target = targets[128 * slot + index]
        return target.isFinite ? target : nil
    }

    func remember(_ target: Double?, for pitch: UInt8, slot: Int) {
        guard (0..<count).contains(slot), pitch < 128 else { return }
        targets[slot * 128 + Int(pitch)] = target ?? .nan
    }
    let count: Int

    init(slots count: Int) {
        self.count = Swift.max(count, 1)
        targets = .allocate(capacity: self.count * 128)
        targets.initialize(repeating: .nan, count: self.count * 128)
        slots = .allocate(capacity: self.count)
        slots.initialize(repeating: Slot(), count: self.count)
    }

    deinit {
        targets.deinitialize(count: count * 128)
        targets.deallocate()
        slots.deinitialize(count: count)
        slots.deallocate()
    }

    /// A live key reached the slot's instrument.
    func liveDown(_ slot: Int, _ pitch: UInt8) {
        guard slot >= 0, slot < count else { return }
        let words = Self.setting(slots[slot].liveLow, slots[slot].liveHigh, pitch, true)
        slots[slot].liveLow = words.low
        slots[slot].liveHigh = words.high
    }

    /// A live key let go (a note-off, or a note-on at velocity 0).
    func liveUp(_ slot: Int, _ pitch: UInt8) {
        guard slot >= 0, slot < count else { return }
        let words = Self.setting(slots[slot].liveLow, slots[slot].liveHigh, pitch, false)
        slots[slot].liveLow = words.low
        slots[slot].liveHigh = words.high
    }

    /// Whether a live key put `pitch` into the slot's instrument and has not let go of it.
    func isLive(_ slot: Int, _ pitch: UInt8) -> Bool {
        guard slot >= 0, slot < count else { return false }
        let note = pitch & 0x7F
        let bit: UInt64 = 1 << UInt64(note & 63)
        return note < 64 ? slots[slot].liveLow & bit != 0 : slots[slot].liveHigh & bit != 0
    }

    /// A live all notes off (123) or all sound off (120): no live key holds anything there.
    func liveCleared(_ slot: Int) {
        guard slot >= 0, slot < count else { return }
        slots[slot].liveLow = 0
        slots[slot].liveHigh = 0
    }

    /// Record the writer before passing the bytes to the built-in synth. A nil
    /// source means a sequenced event took control of just this parameter.
    func synthBend(_ slot: Int, source: UInt8?) {
        guard slot >= 0, slot < count else { return }
        slots[slot].synthWheel = source
    }

    /// False suppresses a physical pedal-up while a second pedal is still down.
    /// CC120 only silences voices in PolySynth, so it leaves controller owners intact.
    @discardableResult
    func synthControl(_ slot: Int, number: UInt8, value: UInt8, source: UInt8?) -> Bool {
        guard slot >= 0, slot < count else { return false }
        switch number {
        case 1:
            slots[slot].synthModulation = value == 0 ? nil : source
        case 64:
            if let source {
                let bit = Self.pedalBit(source)
                if value >= 64 {
                    slots[slot].synthPedals |= bit
                } else {
                    slots[slot].synthPedals &= ~bit
                    if slots[slot].synthPedals != 0 { return false }
                }
            } else {
                slots[slot].synthPedals = 0
            }
            setLivePedal(slot, down: slots[slot].synthPedals != 0)
        case 121, 123:
            slots[slot].synthPedals = 0
            slots[slot].synthWheel = nil
            slots[slot].synthModulation = nil
            setLivePedal(slot, down: false)
        default: break
        }
        return true
    }

    /// Match LiveKeys' source folding. No collection or lazy storage on the render thread.
    private static func pedalBit(_ source: UInt8) -> UInt8 {
        1 << (Int(source) % LiveKeys.sourceCapacity)
    }

    func disconnectSynth(_ slot: Int, source: UInt8) -> (pedal: Bool, otherPedal: Bool, wheel: Bool, modulation: Bool) {
        guard slot >= 0, slot < count else { return (false, false, false, false) }
        let bit = Self.pedalBit(source)
        let held = slots[slot].synthPedals & bit != 0
        slots[slot].synthPedals &= ~bit
        let lift = held && slots[slot].synthPedals == 0
        if lift { setLivePedal(slot, down: false) }
        let wheel = slots[slot].synthWheel == source
        let modulation = slots[slot].synthModulation == source
        if wheel { slots[slot].synthWheel = nil }
        if modulation { slots[slot].synthModulation = nil }
        return (lift, slots[slot].synthPedals != 0, wheel, modulation)
    }

    /// `writer` moved a control of the slot's hosted unit off rest; nil when it is at rest again,
    /// or the sequencer took it over.
    func setHosted(_ control: HostedControl, _ slot: Int, _ writer: Writer?) {
        guard slot >= 0, slot < count else { return }
        slots[slot][control] = writer
    }

    /// Whether `source` left the control of this very unit off rest. It is let go of either way.
    func releaseHosted(_ control: HostedControl, _ slot: Int, source: UInt8, unit: ObjectIdentifier) -> Bool {
        guard slot >= 0, slot < count, let writer = slots[slot][control],
              writer.source == source else { return false }
        slots[slot][control] = nil
        return writer.unit == unit
    }

    func setHostedPedal(_ slot: Int, source: UInt8, unit: ObjectIdentifier) {
        guard slot >= 0, slot < count else { return }
        slots[slot].hostedPedal = Writer(source: source, unit: unit)
    }

    func releaseHostedPedal(_ slot: Int, source: UInt8, unit: ObjectIdentifier) -> Bool {
        guard slot >= 0, slot < count, let pedal = slots[slot].hostedPedal,
              pedal.source == source else { return false }
        slots[slot].hostedPedal = nil
        guard pedal.unit == unit else { return false }
        setLivePedal(slot, down: false)
        return true
    }

    /// The live sustain pedal went down or up. Up lets every parked note go, so nothing is parked.
    func setLivePedal(_ slot: Int, down: Bool) {
        guard slot >= 0, slot < count else { return }
        slots[slot].livePedal = down
        if !down {
            slots[slot].hostedPedal = nil
            slots[slot].parkedUnderPedal = false
        }
    }

    /// The sequencer started a note in the slot.
    func sequencedOn(_ slot: Int, _ pitch: UInt8) {
        guard slot >= 0, slot < count else { return }
        let words = Self.setting(slots[slot].owedLow, slots[slot].owedHigh, pitch, true)
        slots[slot].owedLow = words.low
        slots[slot].owedHigh = words.high
    }

    /// The sequencer ended a note in the slot. Under the live pedal the instrument parks it.
    func sequencedOff(_ slot: Int, _ pitch: UInt8) {
        guard slot >= 0, slot < count else { return }
        let words = Self.setting(slots[slot].owedLow, slots[slot].owedHigh, pitch, false)
        slots[slot].owedLow = words.low
        slots[slot].owedHigh = words.high
        if slots[slot].livePedal { slots[slot].parkedUnderPedal = true }
    }

    /// The sequencer sent the slot a controller or a bend.
    func sequencerMovedControllers(_ slot: Int) {
        guard slot >= 0, slot < count else { return }
        slots[slot].sequencerMoved = true
    }

    /// Where the sequencer left the wheel. A live wheel takes it over: `false`.
    func setSequencerBent(_ slot: Int, _ bent: Bool) {
        guard slot >= 0, slot < count else { return }
        slots[slot].sequencerBent = bent
    }

    func isSequencerBent(_ slot: Int) -> Bool {
        slot >= 0 && slot < count && slots[slot].sequencerBent
    }

    /// Whether a sweep took the song's controllers since the last call, which settles it.
    func takeOwedControls(_ slot: Int) -> Bool {
        guard slot >= 0, slot < count, slots[slot].owesControls else { return false }
        slots[slot].owesControls = false
        return true
    }

    /// The song's controllers stand where the playhead has them. The next move puts them right
    /// again by itself, so only a pedal it holds down still needs the sweep there.
    func controlsRestored(_ slot: Int, pedalDown: Bool) {
        guard slot >= 0, slot < count else { return }
        slots[slot].sequencerMoved = pedalDown
    }

    /// A video sampler can finish its clip bank without touching the live bank.
    func scoreReleased(_ slot: Int) {
        guard slot >= 0, slot < count else { return }
        slots[slot].owedLow = 0
        slots[slot].owedHigh = 0
        slots[slot].sequencerMoved = false
        slots[slot].parkedUnderPedal = false
    }

    /// All notes off reached the slot (or its devices were reset): nothing sounds there and
    /// nothing is owed. A hosted unit may have been told only its keys' releases, and all notes off
    /// leaves modulation and pressure where they are, so who moved those stays known until the port
    /// brings them back or is lost.
    func swept(_ slot: Int) {
        guard slot >= 0, slot < count else { return }
        var fresh = Slot()
        fresh.hostedWheel = slots[slot].hostedWheel
        fresh.hostedModulation = slots[slot].hostedModulation
        fresh.hostedPressure = slots[slot].hostedPressure
        slots[slot] = fresh
    }

    /// The pitches the sequencer still owes a note-off for, as two 64-bit words (0…63, 64…127).
    func owed(_ slot: Int) -> (low: UInt64, high: UInt64) {
        guard slot >= 0, slot < count else { return (0, 0) }
        return (slots[slot].owedLow, slots[slot].owedHigh)
    }

    /// On an ordinary loop, a hosted instrument with only tracked note traffic needs
    /// individual key releases. Pedal/controller state still requires the safety sweep.
    func canReleaseKeysAtWrap(_ slot: Int) -> Bool {
        guard slot >= 0, slot < count else { return false }
        let state = slots[slot]
        return !state.sequencerMoved && !state.livePedal && !state.parkedUnderPedal
    }

    /// Whether a move may end only the sequencer's notes here: a key is held live, the sequencer
    /// moved no controller since the last sweep, and the live pedal does not hold a sequenced note
    /// (one still sounding, or one that ended under it).
    func keepsLiveNotes(_ slot: Int) -> Bool {
        guard slot >= 0, slot < count else { return false }
        let state = slots[slot]
        let held = state.liveLow != 0 || state.liveHigh != 0
        let owes = state.owedLow != 0 || state.owedHigh != 0
        return held && !state.sequencerMoved && !(state.livePedal && (owes || state.parkedUnderPedal))
    }

    /// Two 64-bit words of pitches with `pitch` (masked to 0…127) set or cleared.
    private static func setting(_ low: UInt64, _ high: UInt64, _ pitch: UInt8,
                                _ on: Bool) -> (low: UInt64, high: UInt64) {
        let note = pitch & 0x7F
        let bit: UInt64 = 1 << UInt64(note & 63)
        if note < 64 { return (on ? low | bit : low & ~bit, high) }
        return (low, on ? high | bit : high & ~bit)
    }
}
