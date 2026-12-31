import AVFoundation
import EchoelCore
import EchoelEngine
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The system movie camera is only for a pad source with microphone sound.
/// A performance take still has its own silent camera and audio-clock alignment.
struct VideoPadCameraButton: View {
    let accept: @MainActor (URL) async -> Void

    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @Environment(JamSession.self) private var jam: JamSession?
    @Environment(ProjectStore.self) private var store
    @Environment(\.scenePhase) private var phase

    @State private var presented = false
    @State private var song = 0
    @State private var audioWasUp = false
    @State private var movie: PadCameraMovie?
    /// The camera closed while the app was inactive; `receive` runs once it is active again.
    @State private var waitsForActive = false
    @State private var problem: String?
    @State private var importing: Task<Void, Never>?

    private var blocked: Bool {
        recording.isRecording || recording.isCommitting || engine.isInputOpen || engine.isPlaying
            || engine.runningCountIn != nil || jam?.startIsPending == true
            || engine.streamReserved || streaming?.isOn == true
    }

    var body: some View {
        Button("Record Video with Sound", systemImage: "video.badge.plus") {
            guard phase == .active, !blocked, !presented, !waitsForActive, importing == nil else { return }
            problem = nil
            song = store.documentGeneration
            audioWasUp = engine.isUp
            presented = true
        }
        .frame(minHeight: Theme.Size.touch)
        .disabled(blocked || presented || waitsForActive || importing != nil)
        .accessibilityHint("Opens the camera and microphone for up to 30 seconds. Camera pulse pauses while filming.")
        .fullScreenCover(isPresented: $presented, onDismiss: { receive(isActive: phase == .active) }) {
            PadCameraCover(canContinue: { presented && !blocked && store.documentGeneration == song }) { kept, reason in
                guard presented else { return }
                movie = kept
                problem = reason
                presented = false
            }
            .interactiveDismissDisabled()
            .onChange(of: blocked || song != store.documentGeneration, initial: true) { _, stop in
                if stop { interrupt() }
            }
        }
        .onChange(of: phase) { _, now in
            if now == .active, waitsForActive { receive(isActive: true) }
        }
        .onDisappear { importing?.cancel() }

        if engine.isInputOpen {
            Text("Choose Close Audio Input in the mixer before filming a pad.")
        } else if blocked {
            Text("Stop playback, recording and streaming before filming a pad.")
        } else if let problem {
            Text(problem)
        }
    }

    private static let stopped = "Capture stopped. Return to the song and try again."

    private func interrupt() {
        movie = nil
        problem = Self.stopped
        presented = false
    }

    /// The picker has relinquished the microphone. Only the engine may reset
    /// its own session, and only when it is still idle and actually needs it. A call or Control
    /// Center over the closing camera is no withdrawal: the movie waits until the app is active.
    private func receive(isActive: Bool) {
        waitsForActive = !isActive
        guard isActive else { return }
        let captured = movie
        movie = nil
        guard !blocked else {
            if captured != nil { problem = Self.stopped }
            return
        }
        let session = AVAudioSession.sharedInstance()
        if audioWasUp && (!engine.isUp || session.category != .playback || session.mode != .default) {
            engine.restartAudio()
        }
        guard let captured else { return }
        guard song == store.documentGeneration else {
            problem = Self.stopped
            return
        }
        importing = Task { @MainActor in
            defer { captured.discard(); importing = nil }
            guard !Task.isCancelled else { return }
            guard !blocked, song == store.documentGeneration else {
                problem = Self.stopped
                return
            }
            await accept(captured.url)
        }
    }
}

/// A retained copy survives the picker dismissing. Destruction also covers a
/// cancelled presentation or a stale result that never reaches the importer.
private final class PadCameraMovie: Sendable {
    let url: URL

    private init?(_ source: URL) {
        guard source.isFileURL, let kept = VideoLibraryPicker.keep(source) else { return nil }
        url = kept
    }

    static func checkedCopy(of source: URL) async -> PadCameraMovie? {
        guard let movie = PadCameraMovie(source) else { return nil }
        let asset = AVURLAsset(url: movie.url)
        guard let pictures = try? await asset.loadTracks(withMediaType: .video), !pictures.isEmpty,
              let sounds = try? await asset.loadTracks(withMediaType: .audio), !sounds.isEmpty else { return nil }
        return movie
    }

    func discard() { try? FileManager.default.removeItem(at: url) }
    deinit { discard() }
}

private struct PadCameraCover: View {
    let canContinue: @MainActor () -> Bool
    let finish: @MainActor (PadCameraMovie?, String?) -> Void

    @Environment(CameraPulseSource.self) private var pulse
    @Environment(\.scenePhase) private var phase
    @State private var granted = false
    @State private var holder: UInt64?

    var body: some View {
        ZStack {
            if let holder {
                PadMoviePicker { movie, reason in
                    guard pulse.isCameraCurrent(holder), pulse.takeHoldsCamera else { return }
                    finish(movie, reason)
                }
                .ignoresSafeArea()
            } else {
                VStack {
                    ProgressView("Opening the camera and microphone…")
                    Button("Cancel") { finish(nil, nil) }.frame(minHeight: Theme.Size.touch)
                }
            }
        }
        .task { await requestAccess() }
        .onChange(of: phase) { _, state in
            if state == .background { finish(nil, "Capture stopped when Echoelmusic went into the background.") }
        }
        .onChange(of: granted && phase == .active) { _, ready in
            guard ready, holder == nil, canContinue() else { return }
            guard let stamp = pulse.beginTake() else {
                finish(nil, "Another take is using the camera.")
                return
            }
            holder = stamp
        }
        .onDisappear {
            if let holder, pulse.isCameraCurrent(holder), pulse.takeHoldsCamera { pulse.endTake() }
            holder = nil
        }
    }

    private func requestAccess() async {
        guard holder == nil, !granted, canContinue() else { return }
        guard CameraCapture.hasUsageDescription,
              let purpose = Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String,
              !purpose.isEmpty, !pulse.takeHoldsCamera, PadMoviePicker.available else {
            finish(nil, "The video camera is unavailable. Import a movie with sound instead.")
            return
        }
        let camera = await CameraCapture.requestAccess()
        guard !Task.isCancelled, canContinue() else { return }
        guard camera else {
            finish(nil, "Allow camera access in Settings to film a pad.")
            return
        }
        let mic = await AVAudioApplication.requestRecordPermission()
        guard !Task.isCancelled, canContinue() else { return }
        guard mic else {
            finish(nil, "Allow microphone access in Settings to record a video with sound.")
            return
        }
        granted = true
    }
}

private struct PadMoviePicker: UIViewControllerRepresentable {
    let finish: @MainActor (PadCameraMovie?, String?) -> Void

    static var available: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
            && UIImagePickerController.availableMediaTypes(for: .camera)?.contains(UTType.movie.identifier) == true
    }

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeUIViewController(context: Context) -> UIViewController {
        guard Self.available else {
            Task { @MainActor in finish(nil, "The camera became unavailable.") }
            return UIViewController()
        }
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.movie.identifier]
        picker.cameraCaptureMode = .video
        picker.videoMaximumDuration = VideoPadPlan.maximumSeconds
        picker.videoQuality = .typeHigh
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) {
        (controller as? UIImagePickerController)?.delegate = nil
        coordinator.copy?.cancel()
    }

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let owner: PadMoviePicker
        var copy: Task<Void, Never>?

        init(owner: PadMoviePicker) { self.owner = owner }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            copy?.cancel()
            owner.finish(nil, nil)
        }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            guard copy == nil else { return }
            guard let source = info[.mediaURL] as? URL, source.isFileURL else {
                owner.finish(nil, "The camera returned no movie.")
                return
            }
            // Keep the picker presented until its file has been copied off the main thread.
            copy = Task { [weak self] in
                let movie = await Task.detached(priority: .userInitiated) {
                    await PadCameraMovie.checkedCopy(of: source)
                }.value
                guard !Task.isCancelled else { return }
                self?.owner.finish(movie, movie == nil ? "Could not keep a video with sound. Check storage and microphone access." : nil)
            }
        }
    }
}
