import AVFoundation
import EchoelCore
import SwiftUI
import UIKit

/// The camera take, in the one sheet slot (wave W7, C4): the camera's picture, the lens (back or
/// front, changed only while no take runs), Record and Stop. Record plays the song from where it
/// stands and films with it; Stop ends both, whichever door stops the song, and the take lands on
/// the video track at the tick its first frame was heard. While the camera is open the pulse
/// camera waits; it comes back when this sheet closes. The sheet cannot be swiped away
/// while a take is being written, so no take is ever lost to a gesture. A call or Siri mid-take
/// ends it: the take lands with what was filmed, and the caption says it was cut short. A take
/// the song could not take is never said to be on it (`lastTakeNotPlaced`).
struct CameraTakeView: View {
    /// The video track the take lands on; nil makes one.
    let track: TrackID?
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    @Environment(CameraPulseSource.self) private var pulse
    @Environment(\.dismiss) private var dismiss
    @State private var recorder = VideoTakeRecorder()
    /// Closing this sheet must leave another window's stream or movie export alone.
    @State private var screenID = UUID()

    var body: some View {
        VStack(spacing: Theme.Space.m) {
            preview
            Text(caption)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
                .multilineTextAlignment(.center)
            if recorder.state == .denied { OpenSettingsButton() }
            HStack(spacing: Theme.Space.m) {
                Button("Close") { dismiss() }
                    .buttonStyle(ToolButtonStyle())
                    .disabled(isBusy)
                Spacer(minLength: 0)
                whiteBalanceMenu
                lensButton
                recordButton
            }
        }
        .padding(Theme.Space.m)
        .background(Theme.Color.background)
        .interactiveDismissDisabled(isBusy)
        .onAppear {
            StudioIdleTimer.update(.camera(recorder.life), for: screenID)
            recorder.open(pulse: pulse, engine: engine, store: store, documents: documents)
        }
        // Auto-Lock would send the app away mid-take, and iOS would take the camera with it.
        .onChange(of: recorder.life) { _, take in
            StudioIdleTimer.update(.camera(take), for: screenID)
        }
        // Stop on the watch, a pause from the headphones or a followed clock's Stop: the song
        // stops, and the film with it.
        .onChange(of: engine.isPlaying) { _, plays in
            if !plays { recorder.songStopped() }
        }
        .onDisappear {
            recorder.close()
            StudioIdleTimer.update(nil, for: screenID)
        }
    }

    @ViewBuilder private var preview: some View {
        if let session = recorder.session, recorder.state != .opening {
            CameraPreview(session: session)
                .aspectRatio(9 / 16, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.large))
                .accessibilityLabel("Camera Picture")
        } else {
            RoundedRectangle(cornerRadius: Theme.Radius.large)
                .fill(Theme.Color.background)
                .aspectRatio(9 / 16, contentMode: .fit)
                .accessibilityHidden(true)
        }
    }

    private var recordButton: some View {
        Button {
            if recorder.state == .recording { recorder.stopRecording() } else { recorder.record(onto: track) }
        } label: {
            Label(recorder.state == .recording ? "Stop" : "Record", systemImage: recorder.state == .recording ? "stop.fill" : "record.circle")
        }
        .buttonStyle(ToolButtonStyle(isActive: recorder.state == .recording, fill: .recording))
        .disabled(!recorder.canRecord && recorder.state != .recording)
        .accessibilityHint("Plays the song and films with it; Stop ends both.")
    }

    /// Auto, or one colour temperature for the takes; changing it mid-take is allowed (a lamp
    /// switched on the set), and it stays through a lens change.
    private var whiteBalanceMenu: some View {
        Menu {
            Picker("White Balance", selection: Binding(get: { recorder.whiteBalance },
                                                        set: { recorder.setWhiteBalance($0) })) {
                Text("Auto").tag(Int?.none)
                ForEach(TakeWhiteBalance.kelvins, id: \.self) { kelvin in
                    Text(TakeWhiteBalance.label(kelvin)).tag(Int?.some(kelvin))
                }
            }
        } label: {
            Label(TakeWhiteBalance.label(recorder.whiteBalance), systemImage: "thermometer.sun")
        }
        .menuStyle(.button)
        .buttonStyle(ToolButtonStyle())
        .disabled(recorder.session == nil)
        .accessibilityLabel("White Balance")
        .accessibilityValue(TakeWhiteBalance.label(recorder.whiteBalance))
        .accessibilityHint("Auto, or one colour temperature for the takes.")
    }

    private var lensButton: some View {
        Button {
            recorder.flipLens()
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera")
        }
        .buttonStyle(ToolButtonStyle())
        .disabled(!recorder.canRecord)
        .accessibilityLabel("Switch Camera")
        .accessibilityValue(recorder.lens == .back ? "Back camera" : "Front camera")
        .accessibilityHint("Films through the other lens. Not while a take is filmed.")
    }

    private var isBusy: Bool { recorder.state == .recording || recorder.state == .finishing }

    private var caption: String {
        switch recorder.state {
        case .closed, .opening: "Opening the camera…"
        case .ready where recorder.life.lostLastTake: "The last take could not be saved. Record films a new one."
        case .ready where recorder.life.lastTakeNotPlaced: "The last take is not on the song. Record films a new one."
        case .ready: "Record plays the song and films with it. The take has no sound of its own: the song's mix is its sound."
        case .recording: "Filming. Stop ends the take and the song."
        case .finishing: "Saving the take…"
        case .landed(cutShort: true): "The take was cut short by a call or another app. It is on the song with what was filmed."
        case .landed(cutShort: false): "The take is on the song. Record films the next one."
        case .interrupted where recorder.life.lostLastTake: "The take was cut short and could not be saved. The picture comes back when the call or other app lets go of the camera."
        case .interrupted where recorder.life.lastTakeNotPlaced: "The last take is not on the song. The picture comes back when the call or other app lets go of the camera."
        case .interrupted: "Another app or a call is using the camera. The picture comes back when it lets go."
        case .failed where recorder.life.lastTakeNotPlaced: "The camera stopped with an error, and the last take is not on the song. Close and open it again."
        case .failed: "The camera stopped with an error. Close and open it again."
        case .denied: "Camera access is off for Echoelmusic. Turn it on in Settings › Privacy › Camera."
        case .unavailable(let reason): reason
        }
    }
}

/// The camera's live picture.
private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer? { layer as? AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer?.videoGravity = .resizeAspectFill
        view.previewLayer?.session = session
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        if view.previewLayer?.session !== session { view.previewLayer?.session = session }
    }
}
