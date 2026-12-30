import EchoelCore
import EchoelEngine
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// The one place the app asks the platform whether its language model can answer. Screens read
/// `OnDeviceModel.status` and never `SystemLanguageModel` themselves, so the reason a musician sees
/// is the same everywhere.
enum OnDeviceModel {
    /// Capture the controllers, never a one-time snapshot of their flags. No work on the audio thread.
    /// Make a new one for every request: a file listened to since then counts as audio even when it
    /// is over by the next look.
    @MainActor
    static func check(engine: AudioEngine, recording: RecordController,
                      streaming: StreamingController?, documents: DocumentController) -> OnDeviceModelStatus.Check {
        let files = engine.preview.started
        return {
            readiness(audioBusy: engine.preview.started != files
                || audioRuns(engine: engine, recording: recording, streaming: streaming, documents: documents))
        }
    }

    /// Whether sound, a recording or file work runs now. Whatever else computes on this device's
    /// models waits for it too: speech recognition and image generation.
    @MainActor
    static func audioRuns(engine: AudioEngine, recording: RecordController,
                          streaming: StreamingController?, documents: DocumentController) -> Bool {
        recording.isRecording || recording.isCommitting || engine.isPlaying || engine.isStalled
            || engine.liveSet.busy || engine.liveSet.opening || engine.liveSet.stopping
            || engine.isTrackInputOpen || engine.liveInputReserved || engine.voiceInputReserved || engine.streamReserved
            || engine.isSounding || engine.preview.isPlaying
            || streaming?.isOn == true || documents.packageIsBusy
    }

    @MainActor
    static func readiness(audioBusy: Bool) -> OnDeviceModelStatus {
        let info = ProcessInfo.processInfo
        let tooHot: Bool = switch info.thermalState {
        case .nominal, .fair: false
        case .serious, .critical: true
        @unknown default: true
        }
        #if canImport(MetalKit) && canImport(UIKit)
        FieldMemory.observe()
        let warned = Date.timeIntervalSinceReferenceDate - FieldMemory.warnedAt < FieldDetail.memoryWarningSeconds
        #else
        let warned = false
        #endif
        return status.withResources(audioBusy: audioBusy, powerSaving: info.isLowPowerModeEnabled,
                                    tooHot: tooHot, memoryWarning: warned)
    }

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
