/// Scope of a single, user-initiated Share Song copy, never a setting saved in the project.
/// Existing projects and normal saves are not modified. Unknown and physiological takes are
/// excluded even when the musician explicitly shares recorded phone motion.
public enum RecordedBodySharing: Sendable {
    case omit
    case includePhoneMotion

    public func retains(_ source: ModulationSource) -> Bool {
        switch self {
        case .omit: return false
        case .includePhoneMotion:
            // Deliberately exhaustive allowlist of the four reviewed stored motion channels.
            // Do not automatically allow future PhoneMotion.sources or other body sources.
            switch source {
            case .motionTiltX, .motionTiltY, .motionRotation, .motionEnergy: return true
            default: return false
            }
        }
    }
}

extension Project {
    public var hasRecordedBodyData: Bool { !bodyTakes.isEmpty || keptBodyTakeCount > 0 }
    public var hasRecordedPhoneMotion: Bool {
        bodyTakes.contains { RecordedBodySharing.includePhoneMotion.retains($0.source) }
    }

    /// A derived document value for this specific export. Drop unknown retained entries as well
    /// as known entries: they have no reviewed provenance. Keep the routes, instruments, clips,
    /// automation and all media references; this is NOT anonymization of derived art or media.
    public func copyForSharing(recordedBodyData: RecordedBodySharing = .omit) -> Project {
        var copy = self
        copy.storedBodyTakes = nil
        copy.bodyTakes = bodyTakes.filter { recordedBodyData.retains($0.source) }
        return copy
    }
}
