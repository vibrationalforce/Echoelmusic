import Foundation

/// A public, deterministic musical gesture. It has no reference to a private run or sensor.
public enum AcousticArc: String, CaseIterable, Sendable {
    case harp = "Chamber Harp"
    case bronze = "Bronze Strings"
    case wood = "Hollow Wood"
    case bells = "Glass Bells"

    public enum Depth: String, CaseIterable, Sendable {
        case still = "Still", gentle = "Gentle", full = "Full"
        var amount: Double {
            switch self { case .still: 0; case .gentle: 0.4; case .full: 1 }
        }
    }

    public struct Position: Equatable, Sendable {
        public let x: Double
        public let y: Double
        public init(_ x: Double, _ y: Double) {
            self.x = x.isFinite ? min(1, max(0, x)) : 0.5
            self.y = y.isFinite ? min(1, max(0, y)) : 0.5
        }
    }

    /// The endpoints are independent of any session. Use the same patch in Studio and solo.
    public var settings: InstrumentSettings? {
        guard let preset = InstrumentPreset.named(rawValue) else { return nil }
        return InstrumentSettings(preset: rawValue, values: preset.values)
    }

    public var crest: Position {
        switch self {
        case .harp: Position(0.20, 0.84)
        case .bronze: Position(0.86, 0.69)
        case .wood: Position(0.08, 0.27)
        case .bells: Position(0.66, 0.09)
        }
    }

    public func position(from origin: Position, wave: Double, depth: Depth) -> Position {
        let span = wave.isFinite ? min(1, max(0, wave)) * depth.amount : 0
        return Position(origin.x + (crest.x - origin.x) * span,
                        origin.y + (crest.y - origin.y) * span)
    }

    public static let phrase = 16 * MusicalTime.ticksPerQuarter

    /// A 16-quarter-note phrase for both transport visualisation and the song editor.
    public static func amplitude(atTick tick: Double) -> Double {
        guard tick.isFinite, tick >= 0 else { return 0 }
        let phase = tick.truncatingRemainder(dividingBy: Double(phrase)) / Double(phrase)
        return 0.5 - 0.5 * cos(2 * Double.pi * phase)
    }

    /// Start on the phrase containing the playhead. Never overwrite another lane.
    /// The first and last points are the instrument values, including outside this phrase.
    public func proposal(for track: TrackID, in song: Project, at tick: Tick, depth: Depth, cycles: Int = 1) -> [Command]? {
        guard (1...8).contains(cycles), depth != .still, tick >= 0, tick < MusicalTime.maximumTick,
              let voice = song.track(track)?.instrument, voice.device == .synth,
              voice.value(.engine) == Double(SynthParameter.acousticEngineIndex) else { return nil }
        let start = tick / Self.phrase * Self.phrase
        guard start <= MusicalTime.maximumTick - Tick(cycles) * Self.phrase else { return nil }
        let x = ParameterAddress(.track(track), SynthParameter.morphX.key)
        let y = ParameterAddress(.track(track), SynthParameter.morphY.key)
        let engine = ParameterAddress(.track(track), SynthParameter.engine.key)
        guard song.automation(for: x) == nil, song.automation(for: y) == nil,
              song.automation(for: engine) == nil else { return nil }
        let initial = Position(voice.value(.morphX), voice.value(.morphY))
        guard initial != crest else { return nil }
        var horizontal = [AutomationPoint](), vertical = [AutomationPoint]()
        for step in 0...(cycles * 64) {
            let at = start + Tick(step) * (Self.phrase / 64)
            let point = position(from: initial, wave: Self.amplitude(atTick: Double(at)), depth: depth)
            horizontal.append(AutomationPoint(tick: at, value: point.x))
            vertical.append(AutomationPoint(tick: at, value: point.y))
        }
        return [.setAutomation(x, points: horizontal), .setAutomation(y, points: vertical)]
    }
}
