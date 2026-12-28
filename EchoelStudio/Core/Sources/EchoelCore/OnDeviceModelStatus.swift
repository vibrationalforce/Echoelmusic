/// Whether the on-device language model can answer, and if not, why. Portable on purpose: the app's
/// one adapter (`App/Agent/OnDeviceModel.swift`) maps the platform's availability into it, and every
/// screen that offers the model decides by it. Ask EchoelAI says the reason; Film Director does not
/// show it, and only its acceptance report records the sentence.
public enum OnDeviceModelStatus: Equatable, Sendable, CaseIterable {
    case available
    case deviceNotEligible
    case intelligenceTurnedOff
    case modelNotReady
    case systemTooOld
    case frameworkAbsent
    case otherReason

    public var isAvailable: Bool { self == .available }

    public var sentence: String {
        switch self {
        case .available: "The on-device language model is ready."
        case .deviceNotEligible: "This device cannot run the on-device language model."
        case .intelligenceTurnedOff: "The on-device language model needs Apple Intelligence, which is turned off in Settings."
        case .modelNotReady: "The on-device language model is still being prepared. Try again later."
        case .systemTooOld: "The on-device language model needs a newer system version."
        case .frameworkAbsent: "This build does not include the on-device language model."
        case .otherReason: "The on-device language model cannot answer right now."
        }
    }
}
