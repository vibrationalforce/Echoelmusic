import EchoelCore
import Foundation

/// A snapshot for the picture. Audio stays polyphonic, the most recent pad owns the frame.
/// Timing and expression never come from the UI or from a second MIDI connection.
public struct VideoPadSignal: Equatable, Sendable {
    public let index: Int
    public let began: ContinuousClock.Instant
    public let velocity: Double
    public fileprivate(set) var held = true
    public fileprivate(set) var pressure = 0.0
    public fileprivate(set) var slide = 0.5
    public fileprivate(set) var bendSemitones = 0.0
    public var bend: Double { min(1, max(-1, bendSemitones / 48)) }
    /// Optional draft only. The musician decides whether to write the pose into the song.
    public var spatialPosition: SpatialPosition {
        SpatialPosition(azimuth: -180 * bend, elevation: 180 * slide - 90, distance: 1 - 0.8 * pressure)
    }
    fileprivate let source: UInt8
    fileprivate let channel: UInt8
    fileprivate var owner: UInt64
    fileprivate var polyPressure = 0.0
    fileprivate var brightness = 0.0
    fileprivate var noteBend = 0.0
}

/// Owned by the existing live MIDI producer, never read or written on the render thread.
/// Remember controller positions before a strike, independently for each port and MPE channel.
public struct VideoPadMonitor: Sendable {
    private struct Controls: Sendable {
        var bend = 0.0
        var slide = 0.0
        var pressure = 0.0
    }

    private var controls = [Controls](repeating: Controls(), count: 16 * LiveKeys.sourceCapacity)
    public private(set) var signal: VideoPadSignal?
    public let count: Int

    public init(count: Int) {
        self.count = max(0, min(count, SampleSlice.maximumCount))
    }

    /// Notes are the merged, mapped messages sent to the engine. A final key-up can come
    /// from a different physical port than the last strike on a unison pitch.
    public mutating func receive(source: UInt8, status: UInt8, _ first: UInt8, _ second: UInt8, owner: UInt64 = 0) {
        let port = UInt8(Int(source) % LiveKeys.sourceCapacity)
        let channel = status & 15
        let member = Int(port) * 16 + Int(channel)
        let a = Int(first & 127), b = Int(second & 127)
        let index = a - SampleSlice.firstNote
        switch status & 0xF0 {
        case 0x90 where b > 0:
            guard index >= 0, index < count else { return }
            signal = VideoPadSignal(index: index, began: .now, velocity: Double(b) / 127, source: port, channel: channel, owner: owner)
        case 0x80, 0x90:
            if signal?.index == index { signal?.held = false }
            return
        case 0xA0:
            guard signal?.index == index, signal?.source == port, signal?.channel == channel, signal?.held == true else { return }
            signal?.polyPressure = Double(b) / 127
        case 0xD0:
            controls[member].pressure = Double(a) / 127
        case 0xB0 where a == 74:
            controls[member].slide = Double(b - 64) / (b < 64 ? 64 : 63)
        case 0xB0 where a == 120 || a == 123:
            signal = nil
            for i in controls.indices { controls[i] = Controls() }
            return
        case 0xB0 where a == 121:
            controls[member] = Controls()
            if signal?.source == port && signal?.channel == channel { signal?.polyPressure = 0 }
        case 0xE0:
            let delta = a + b * 128 - 8192
            controls[member].bend = Double(delta) / 8192
        default:
            return
        }
        guard let note = signal, note.held, note.source == port,
              channel == note.channel || channel == 0 else { return }
        update(note)
    }

    /// MIDI 2 per-note controllers belong to one physical note, including its endpoint and group.
    public mutating func express(_ value: EngineCore.NoteExpression, pitch: UInt8, owner: UInt64) {
        guard owner != 0, var note = signal, note.held, note.owner == owner,
              note.index == Int(pitch) - SampleSlice.firstNote else { return }
        switch value {
        case .pitchBend(let bend): note.noteBend = (Double(bend) - 2_147_483_648) * 48 / 2_147_483_648
        case .bend(let semitones): note.noteBend = Double(semitones)
        case .pressure(let amount): note.polyPressure = Double(amount) / Double(UInt32.max)
        case .brightness(let amount): note.brightness = (Double(amount) - 2_147_483_648) / 2_147_483_648
        case .reset:
            note.noteBend = 0
            note.polyPressure = 0
            note.brightness = 0
        case .detach: note.owner = 0
        }
        update(note)
    }

    private mutating func update(_ strike: VideoPadSignal) {
        var note = strike
        let base = Int(note.source) * 16
        let master = controls[base]
        let voice = note.channel == 0 ? Controls() : controls[base + Int(note.channel)]
        note.pressure = max(note.polyPressure, max(master.pressure, voice.pressure))
        note.slide = min(1, max(0, 0.5 + (master.slide + voice.slide + note.brightness) * 0.5))
        note.bendSemitones = max(-50, min(50, 2 * master.bend + 48 * voice.bend + note.noteBend))
        signal = note
    }

    public mutating func disconnect(_ source: UInt8) {
        let port = UInt8(Int(source) % LiveKeys.sourceCapacity)
        if signal?.source == port { signal = nil }
        let start = Int(port) * 16
        for i in start..<(start + 16) { controls[i] = Controls() }
    }
}

/// Follow the live mixer, even in a project with an enabled take. Only an offline render
/// can choose the recorded motion instead. Gaps in that take contribute nothing.
/// A frame for another device needs consent AND a shareable reading.
public enum VideoPadPan {
    public enum Destination: Sendable {
        case local
        case outgoing(BioEgressPolicy.Consent)
    }

    public static func offset(track: TrackID, in project: Project, inputs: ModulationInputs,
                              at position: Double?, destination: Destination,
                              renderRecordedMotion: Bool = false) -> Double? {
        var sum = 0.0
        var measured = false
        let target = ParameterAddress.pan(track)
        for route in project.modRoutes where route.enabled && route.target == target && route.depth != 0 {
            let source = route.source
            guard BioEgressPolicy.measuresBody(source) else { continue }
            if case .outgoing(let consent) = destination,
               !BioEgressPolicy.allowsLeaving(of: source, consent: consent) { continue }
            let reading: Double?
            if renderRecordedMotion, PhoneMotion.sources.contains(source),
               let take = project.bodyTakes.first(where: { $0.source == source && $0.enabled }) {
                reading = position.flatMap { take.value(atPosition: $0) }
            } else {
                switch destination {
                case .local: reading = inputs.value(source)
                case .outgoing: reading = inputs.shareableValue(source)
                }
            }
            guard let reading, (0...1).contains(reading) else { continue }
            sum += Modulation.contribution(of: reading, depth: route.depth, curve: route.curve, polarity: route.polarity)
            measured = true
        }
        return measured && sum.isFinite ? min(1, max(-1, 2 * sum)) : nil
    }
}
