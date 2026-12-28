import EchoelCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// The one place the app asks the platform whether its language model can answer. Screens read
/// `OnDeviceModel.status` and never `SystemLanguageModel` themselves, so the reason a musician sees
/// is the same everywhere.
enum OnDeviceModel {
    static var status: OnDeviceModelStatus {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let availability = SystemLanguageModel.default.availability
            if case .available = availability { return .available }
            if case .unavailable(.deviceNotEligible) = availability { return .deviceNotEligible }
            if case .unavailable(.appleIntelligenceNotEnabled) = availability { return .intelligenceTurnedOff }
            if case .unavailable(.modelNotReady) = availability { return .modelNotReady }
            return .otherReason
        }
        return .systemTooOld
        #else
        return .frameworkAbsent
        #endif
    }
}
