import Foundation

extension EchoelResonance {
    public enum Picture: Sendable, CaseIterable {
        case still, text, wave
    }

    /// The four oscillators of the stereo loop. Purely a colour choice, even in silence.
    public enum Reference: Int, CaseIterable, Sendable {
        case d = 147, lowA = 220, e = 330, highA = 440

        public var colour: ToneLight.RGB {
            ToneLight.shade(ToneLight.colour(forToneHz: Double(rawValue)), saturation: 0.36, luminance: 0.14)
        }

        public var label: String {
            let hz = Double(rawValue)
            guard let up = ToneLight.octaves(forToneHz: hz), let nm = ToneLight.wavelength(forToneHz: hz) else {
                return "\(rawValue) Hz"
            }
            return "\(rawValue) Hz · +\(up) octaves · ≈ \(Int(nm.rounded())) nm"
        }
    }

    /// Geometry and linear RGB are limited separately. A stopped clock earns no movement,
    /// and a stalled clock earns at most 100 ms. A hold lasts to the end of this run.
    public struct PictureState: Equatable, Sendable {
        public private(set) var scale = 0.72
        public private(set) var colour: ToneLight.RGB
        public private(set) var moving: Bool
        private let base: ToneLight.RGB
        private let readsPulse: Bool
        public var acceptsPulse: Bool { moving && readsPulse }

        public init(_ options: Options, reduced: Bool) {
            base = options.reference.colour
            colour = base
            moving = options.picture == .wave && !reduced
            readsPulse = options.mode == .solo && options.pulseColour && options.valid
        }

        public mutating func hold() { moving = false }

        public mutating func advance(amplitude: Double, pulse: Double?, seconds: Double) {
            guard moving, seconds.isFinite, seconds > 0, amplitude.isFinite else { return }
            let dt = min(0.1, seconds)
            let desired = 0.35 + 0.62 * min(1, max(0, amplitude))
            scale += min(0.35 * dt, max(-0.35 * dt, desired - scale))
            guard acceptsPulse else { return }
            let target: ToneLight.RGB
            if let pulse, pulse.isFinite, (0...1).contains(pulse) {
                let blue = ToneLight.RGB(red: 0.16, green: 0.28, blue: 1)
                let green = ToneLight.RGB(red: 0.08, green: 0.92, blue: 0.6)
                let mixture = ToneLight.RGB(red: blue.red + (green.red - blue.red) * pulse,
                                             green: blue.green + (green.green - blue.green) * pulse,
                                             blue: blue.blue + (green.blue - blue.blue) * pulse)
                target = ToneLight.shade(mixture, saturation: 0.65, luminance: 0.14)
            } else {
                target = base
            }
            // One interpolation weight preserves the common relative luminance of the endpoints.
            let r = target.red - colour.red, g = target.green - colour.green, b = target.blue - colour.blue
            let distance = max(abs(r), max(abs(g), abs(b)))
            guard distance > 0 else { return }
            let weight = min(1, 0.08 * dt / distance)
            colour = ToneLight.RGB(red: colour.red + weight * r, green: colour.green + weight * g,
                                   blue: colour.blue + weight * b)
        }
    }
}
