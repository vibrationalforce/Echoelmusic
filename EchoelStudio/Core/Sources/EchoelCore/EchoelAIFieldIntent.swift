import Foundation

/// The one additional allowlisted operation. This is data, never an executable model tool.
/// No sensor, file, network, arbitrary command, dependency or code-update fields are accepted.
public struct EchoelAIFieldIntent: Equatable, Sendable {
    public static let operation = "Create Field Sketch"
    public static let fields: Set<String> = ["Bars", "Seed", "Rhythm Feel", "Sketch Scale", "Virtual Distance", "Arrival Difference MS", "Melody Interval", "Interference Pulse"]
    public static let instructions = """
    Additional operation (must be the only step): Create Field Sketch: Bars, Seed, Rhythm Feel, Sketch Scale, Virtual Distance, Arrival Difference MS, Melody Interval, Interference Pulse.
    Use this only when the musician requests a new field sketch. All eight fields are required. Bars: integer 1...8. Seed: unsigned integer. Rhythm Feel: Sparse, Balanced or Driving. Sketch Scale: Major or Minor, only used for a chromatic song. Virtual Distance: metres 1...60. Arrival Difference MS: signed left minus right in milliseconds -250...250. Melody Interval: target mean semitones 0...12. Interference Pulse: on or off. The operation appends five editable tracks; it never replaces the existing arrangement. The preview reports the attainable difference, not a guarantee of reaching the target. Do not combine it with other steps.
    """
    public let bars: Int
    public let seed: UInt64
    public let feel: CreativePhrase.Feel
    public let fallbackMinor: Bool
    public let distance: Double
    public let targetSeconds: Double
    public let targetInterval: Double
    public let interferencePulse: Bool

    public enum Failure: Error, Equatable, Sendable { case invalidArguments, mustBeSingleOperation }

    public static func parse(_ arguments: [String: String]) throws -> Self {
        guard Set(arguments.keys) == fields, arguments.values.allSatisfy({ $0.utf8.count <= 64 }) else { throw Failure.invalidArguments }
        func value(_ key: String) -> String { arguments[key] ?? "" }
        guard let bars = Int(value("Bars")), (1...8).contains(bars),
              let seed = UInt64(value("Seed")), let feel = CreativePhrase.Feel(rawValue: value("Rhythm Feel")),
              ["Major", "Minor"].contains(value("Sketch Scale")),
              let distance = Double(value("Virtual Distance")), distance.isFinite, (1...60).contains(distance),
              let milliseconds = Double(value("Arrival Difference MS")), milliseconds.isFinite, (-250...250).contains(milliseconds),
              let interval = Double(value("Melody Interval")), interval.isFinite, (0...12).contains(interval),
              ["on", "off"].contains(value("Interference Pulse")) else { throw Failure.invalidArguments }
        return Self(bars: bars, seed: seed, feel: feel, fallbackMinor: value("Sketch Scale") == "Minor",
                    distance: distance, targetSeconds: milliseconds / 1000, targetInterval: interval,
                    interferencePulse: value("Interference Pulse") == "on")
    }
}
