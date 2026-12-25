import EchoelCore
import EchoelDSP
import Foundation

/// The live camera's control-rate glide. When capture expires every dependent
/// route loses its source at once. Fresh contact starts from the new measurement.
public struct CameraPulseModulation {
    public static let stepSeconds = 1.0 / 30
    private static let factor = 1 - exp(-stepSeconds / 0.6)
    private static let feeds: [ModulationSource] = [.heartRate, .hrv, .coherence, .breath]
    private var values: [ModulationSource: Double] = [:]

    public init() {}

    public mutating func clear(output: ModulationInputs?) {
        for source in Self.feeds { output?.set(source, nil) }
        values.removeAll(keepingCapacity: true)
    }

    @discardableResult
    public mutating func update(pulse: BodyChannel, at milliseconds: Int64, history: CameraBeatHistory,
                                output: ModulationInputs?) -> Set<ModulationSource> {
        let fresh = pulse.freshValue(at: milliseconds)
        for source in Self.feeds {
            let target: Double? = switch source {
            case .heartRate: fresh
            case .hrv: fresh == nil ? nil : history.readings.hrv
            case .coherence: fresh == nil ? nil : history.readings.coherence
            case .breath: fresh == nil ? nil : history.breath
            default: nil
            }
            guard let target else {
                if values.removeValue(forKey: source) != nil { output?.set(source, nil) }
                continue
            }
            // Breath is a curve already sampled at the current time.
            let next: Double
            if source != .breath, let previous = values[source] {
                next = previous + (target - previous) * Self.factor
            } else {
                next = target
            }
            values[source] = next
            output?.set(source, next)
        }
        return Set(values.keys)
    }
}
