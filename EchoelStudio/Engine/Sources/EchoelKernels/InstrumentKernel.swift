import EchoelCore
import EchoelDSP
import Foundation

/// One parameter of an instrument kernel, as a plugin publishes it: the address is its index.
public struct InstrumentKernelParameter: Sendable, Equatable {
    /// Stable: hosts store automation and presets under it.
    public let identifier: String
    public let title: String
    public let unit: ParameterUnit
    public let range: ClosedRange<Double>
    public let defaultValue: Double
    public let choices: [String]

    public init(identifier: String, title: String, unit: ParameterUnit, range: ClosedRange<Double>,
                defaultValue: Double, choices: [String] = []) {
        self.identifier = identifier
        self.title = title
        self.unit = unit
        self.range = range
        self.defaultValue = defaultValue
        self.choices = choices
    }

    /// A row of a built-in device's Core table as its plugin publishes it. The ONE identifier rule:
    /// the key with "." written "_" (`synth.cutoff` → `synth_cutoff`); hosts store it, so it never
    /// changes for an existing row.
    public init(_ row: InstrumentParameter) {
        self.init(identifier: row.key.rawValue.replacingOccurrences(of: ".", with: "_"),
                  title: row.title, unit: row.unit, range: row.range,
                  defaultValue: row.defaultValue, choices: row.choices)
    }
}

/// What an Echoel instrument plugin plays: MIDI bytes in, stereo out, parameters by index.
/// One Audio Unit class serves every kernel, so the demo lock, the busses and the event loop
/// exist once.
///
/// Threading: `setParameter` and `parameter` may be called from any thread; `receive` and
/// `render` only from the render thread, and neither may allocate.
public protocol InstrumentKernel: AnyObject, Sendable {
    static var parameters: [InstrumentKernelParameter] { get }
    /// The starting sounds a host lists as factory presets, numbered by their place. None by default.
    static var factoryPresets: [InstrumentKernelPreset] { get }
    init(sampleRate: Double, maximumFrames: Int)
    var sampleRate: Double { get }
    func setParameter(_ address: Int, _ value: Float)
    func parameter(_ address: Int) -> Float
    func receive(status: UInt8, _ data1: UInt8, _ data2: UInt8)
    /// Whether `rampParameter` glides `address` over its frames, rather than taking the end value
    /// at once. What a plugin tells a host (`.flag_CanRamp`): a host ramps a parameter itself when
    /// the kernel cannot. False by default, and always for a choice.
    static func canRamp(_ address: Int) -> Bool
    /// Render thread: a host's parameter ramp — `address` reaches `value` over the next `frames`
    /// frames. A kernel that cannot glide takes the value at once (the default).
    func rampParameter(_ address: Int, to value: Float, frames: Int)
    /// Overwrites `frames` of `left` and `right`; `gain` scales the output (the demo lock).
    func render(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, gain: Float)
}

extension InstrumentKernel {
    public static var factoryPresets: [InstrumentKernelPreset] { [] }

    public static func canRamp(_ address: Int) -> Bool { false }

    public func rampParameter(_ address: Int, to value: Float, frames: Int) { setParameter(address, value) }

    /// Render thread: one MIDI 1.0 channel message as a host delivers it, `length` bytes. Channel
    /// pressure and program change are two bytes long; they used to be dropped with every message
    /// shorter than three, and a system message (status 0xF0 and up) is not a channel message.
    /// The kernel's `receive` gets 0 for a data byte the message does not have.
    public func receive(midi length: Int, _ status: UInt8, _ data1: UInt8, _ data2: UInt8) {
        guard length >= 1, status >= 0x80, status < 0xF0 else { return }
        let kind = status & 0xF0
        let needed = kind == 0xC0 || kind == 0xD0 ? 2 : 3
        guard length >= needed else { return }
        receive(status: status, data1 & 0x7F, needed == 3 ? data2 & 0x7F : 0)
    }
}

/// What the app's engine needs from a built-in kernel beyond what a plugin host gives it (S-26 D2).
/// Engine only, render thread only, and nothing here allocates. The Audio Unit keeps using
/// `InstrumentKernel` alone, so a host sees no difference.
public protocol EngineInstrumentKernel: InstrumentKernel {
    /// A live note from a named MIDI 2.0 source. Zero is the ordinary unaddressed path.
    func liveNoteOn(pitch: UInt8, velocity: UInt8, owner: UInt64)
    func liveNoteOff(pitch: UInt8, source: UInt8)
    /// The plan preserves the original overlap before normalising same-pitch MIDI pairs.
    func sequencedNoteOff(pitch: UInt8, continuesIntoOverlap: Bool)
    func releasePedalledSource(_ source: UInt8)
    func bendLiveNote(pitch: UInt8, owner: UInt64, value: UInt32, detach: Bool)
    func applyLiveNoteExpression(_ expression: SynthNoteExpression, pitch: UInt8, owner: UInt64)

    /// Whether any voice is sounding. The engine renders a silent kernel not at all, as it never
    /// rendered a silent instrument: a synth that renders while silent glides its pitch wheel and
    /// vibrato on, and the next note would start somewhere else.
    var isSounding: Bool { get }
    /// Applies parameter values set since the last render now, so the next event already hears
    /// them. `render` does the same at its top.
    func commitParameters()
    /// Starts the kernel over for a new owner; the engine calls it when a slot changes hands or
    /// instrument. Every voice falls silent at once (CC 120, all sound off) and every controller
    /// comes to rest without a glide (pedal up, wheels centred), so the next note sounds as on a
    /// fresh kernel and nothing the last owner did with its wheels carries over.
    func reset()
    /// Render thread: the song's tuning (`Temperament`) for the notes that start from now on.
    /// The engine hands it over with every snapshot; a plugin in another host never gets one and
    /// plays twelve equal steps at A = 440 Hz. A sounding note keeps its pitch.
    func retune(_ temperament: Temperament)
    /// Render thread: the live membrane every voice sounds through from now on (`.off`: none).
    func setMembrane(_ setting: MembraneSetting)
    /// Render thread: how voice `index`'s membrane swings now, nil for a voice without one.
    func membraneState(at index: Int) -> MembraneVoiceState?
}

extension EngineInstrumentKernel {
    public func liveNoteOn(pitch: UInt8, velocity: UInt8, owner: UInt64) {
        receive(status: 0x90, pitch, velocity)
    }

    public func liveNoteOff(pitch: UInt8, source: UInt8) {
        receive(status: 0x80, pitch, 0)
    }

    public func sequencedNoteOff(pitch: UInt8, continuesIntoOverlap: Bool) {
        receive(status: 0x80, pitch, 0)
    }

    public func releasePedalledSource(_ source: UInt8) {}

    /// An instrument without a membrane ignores it and shows none.
    public func setMembrane(_ setting: MembraneSetting) {}
    public func membraneState(at index: Int) -> MembraneVoiceState? { nil }

    /// An instrument without independent voice pitch ignores this message.
    public func bendLiveNote(pitch: UInt8, owner: UInt64, value: UInt32, detach: Bool) {}

    public func applyLiveNoteExpression(_ expression: SynthNoteExpression, pitch: UInt8, owner: UInt64) {
        switch expression {
        case .pitchBend(let value): bendLiveNote(pitch: pitch, owner: owner, value: value, detach: false)
        case .reset: bendLiveNote(pitch: pitch, owner: owner, value: 0x8000_0000, detach: false)
        case .detach: bendLiveNote(pitch: pitch, owner: owner, value: 0x8000_0000, detach: true)
        case .pressure, .brightness, .bend: break
        }
    }
}

/// A built-in kernel the engine hands a wavetable on the render thread (the synth).
public protocol WavetableAssigningKernel: EngineInstrumentKernel {
    /// Render thread: plays `bank` on the wavetable engine from now on (nil: the factory shapes).
    /// The caller keeps the bank alive until it knows rendering moved on.
    func assignWavetable(_ bank: WavetableBank?)
}

/// A built-in kernel the engine hands a sample on the render thread (the sampler). The Audio Unit
/// loads through `SampleLoadingKernel` instead; never mix the two on one kernel.
public protocol SampleAssigningKernel: EngineInstrumentKernel {
    /// Render thread: plays `buffer` from now on (nil: no sample). The caller keeps the buffer
    /// alive until it knows rendering moved on.
    func assign(_ buffer: SampleBuffer?)
    /// Render thread: the pads `buffer` is cut into from the next note on (`.none`: none).
    func assign(slices: SampleSlices)
    /// Preserves the live port and member channel on video or generated rhythm pads.
    func receiveVideoPad(source: UInt8, status: UInt8, _ first: UInt8, _ second: UInt8, owner: UInt64) -> Bool
    func resetVideoPadSource(_ source: UInt8)
    /// Finish only the sequencer bank on a transport move. False asks for a full sweep.
    func releaseVideoPadScore() -> Bool
    func videoPadPosition() -> (index: Int, frame: Int)?
}

extension SampleAssigningKernel {
    public func releaseVideoPadScore() -> Bool { false }
}

extension SynthKernel: InstrumentKernel {
    public static var parameters: [InstrumentKernelParameter] {
        InstrumentDevice.synth.parameters.map(InstrumentKernelParameter.init)
    }

    /// The synth's presets of the app (`InstrumentPreset.all`).
    public static var factoryPresets: [InstrumentKernelPreset] { InstrumentKernelPreset.factory(for: .synth) }

    /// Every number glides; a choice (engine, waveform, filter, rule, profile) and the seed, which
    /// step, take their value at once.
    public static func canRamp(_ address: Int) -> Bool {
        guard address >= 0, address < patchParameters.count else { return false }
        return patchParameters[address].taper != .stepped
    }
}

extension SynthKernel: EngineInstrumentKernel {}
extension SynthKernel: WavetableAssigningKernel {}
extension DrumKernel: EngineInstrumentKernel {
    /// The kit is not retuned, on purpose: a General MIDI drum note names a drum (36 kick, 38
    /// snare), not a pitch, so a tone system has nothing to move here.
    public func retune(_ temperament: Temperament) {}
}
extension SamplerKernel: SampleAssigningKernel {}

extension Temperament {
    /// The song's tone system and concert pitch as the voices play them. Builds arrays: call it
    /// where the snapshot is compiled, never on the render thread. An unknown tone system plays
    /// twelve equal steps (`TuningSystem.named`), a system that does not repeat at the octave too.
    public init(_ context: MusicalContext) {
        var lanes = SIMD16<Float>.zero
        for (index, value) in context.centsTable().prefix(12).enumerated() { lanes[index] = Float(value) }
        self.init(cents: lanes)
    }
}
