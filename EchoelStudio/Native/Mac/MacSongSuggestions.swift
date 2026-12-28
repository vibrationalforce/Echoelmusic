import AVFoundation
import Dispatch
import EchoelCore
import Foundation
import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

/// The Mac saves edits immediately. Keep both cue and language previews text-only.
@MainActor
struct MacSongSuggestions: View {
    let store: ProjectStore
    @Binding var busy: Bool
    @Binding var player: AVAudioPlayer?
    @Environment(\.scenePhase) private var phase
    @State private var input = ""
    @State private var detail = ""
    @State private var expanded = false
    @State private var work: Task<Void, Never>?
    @State private var token = UUID()

    // One observer for the app, even before a song is opened.
    private static var pressure: (any DispatchSourceMemoryPressure)?
    private static var constrained = false
    private static var warnedAt: ContinuousClock.Instant?

    static func observeMemory() {
        guard pressure == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                guard let event = pressure?.data else { return }
                constrained = !event.intersection([.critical, .warning]).isEmpty
                if constrained { warnedAt = .now }
            }
        }
        pressure = source
        source.activate()
    }

    private var readiness: OnDeviceModelStatus {
        let info = ProcessInfo.processInfo
        let recent = Self.warnedAt.map { $0.duration(to: .now) < .seconds(FieldDetail.memoryWarningSeconds) } ?? false
        let thermal = info.thermalState
        return OnDeviceModelStatus.available.withResources(
            audioBusy: busy || player?.isPlaying == true || phase != .active,
            powerSaving: info.isLowPowerModeEnabled, tooHot: thermal != .nominal && thermal != .fair,
            memoryWarning: Self.constrained || recent)
    }

    var body: some View {
        DisclosureGroup("Preview a song idea", isExpanded: $expanded) {
            VStack(alignment: .leading) {
                TextField("Try 4 bars disco chords, bass, 122 BPM", text: $input)
                    .disabled(work != nil)
                HStack {
                    if work != nil {
                        ProgressView().controlSize(.small)
                        Button("Cancel", action: clear)
                    } else {
                        Group {
                            Button("Preview musical cue", action: previewCue)
                            #if canImport(FoundationModels)
                            if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability {
                                Button("Ask EchoelAI", action: ask)
                            }
                            #endif
                        }
                        .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  input.utf8.count > EchoelAIWire.maximumRequestBytes)
                    }
                }
                Text("Cues use local rules. Ask uses the on-device model when available. Previews never edit the song.")
                    .font(.caption)
                if !detail.isEmpty {
                    ScrollView { Text(detail).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 84)
                }
            }
        }
        .onChange(of: input) { clear() }
        .onChange(of: expanded) { if !expanded { clear() } }
        .onChange(of: phase) { if phase != .active { clear() } }
        .onChange(of: busy) { if busy { clear() } }
        .onChange(of: store.project) { clear() }
        .onDisappear { clear() }
    }

    private func clear() {
        token = UUID()
        work?.cancel()
        work = nil
        detail = ""
    }

    private func previewCue() {
        guard readiness.isAvailable else { detail = readiness.sentence; return }
        do {
            let cue = try VoiceCue.parse(input, hasHum: false)
            detail = try cue.preview(in: store, selected: nil, bar: 1, tones: [], snap: false).edit.detail
        } catch { detail = "Check your cue. Try 4 bars disco chords, bass, 122 BPM." }
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private func ask() {
        guard work == nil else { return }
        guard readiness.isAvailable else { detail = readiness.sentence; return }
        clear()
        let current = token
        work = Task { @MainActor in
            defer { if token == current { work = nil } }
            do {
                let request = try EchoelAIRequest(request: input, store: store)
                let reply = try await request.localResponse(in: store, check: { readiness }) { query in
                    let session = LanguageModelSession(tools: [], instructions: EchoelAIRequest.instructions)
                    return try await session.respond(to: query).content
                }
                guard current == token, !Task.isCancelled else { return }
                detail = try request.prepare(response: reply, in: store).preview.detail
            } catch {
                guard current == token, !Task.isCancelled else { return }
                detail = (error as? OnDeviceModelStatus)?.sentence ?? "No valid preview. Try a musical cue."
            }
        }
    }
    #endif
}
