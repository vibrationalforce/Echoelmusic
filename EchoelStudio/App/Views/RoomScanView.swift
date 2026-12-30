import Foundation
import SwiftUI

#if canImport(RoomPlan) && os(iOS) && !targetEnvironment(macCatalyst)
import Observation
import RoomPlan
import UIKit

/// A separate optical pass. Only the three dimensions that the musician accepts
/// leave this page. The acoustic measurement still needs its own microphone pass.
struct RoomScanView: View {
    let onDimensions: (Double, Double, Double) -> Void
    @Environment(CameraPulseSource.self) private var camera
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var scan = WallScan()

    var body: some View {
        VStack(spacing: Theme.Space.m) {
            if let preview = scan.preview {
                ScanPreview(view: preview)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .accessibilityLabel("Room camera")
                if scan.processing {
                    ProgressView("Checking the walls…")
                } else {
                    Button("Finish scan") { scan.finish() }
                        .buttonStyle(ToolButtonStyle(isActive: true))
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Space.m) {
                        if let size = scan.size { review(size) }
                        if let issue = scan.issue { Text(issue) }
                        if scan.denied { OpenSettingsButton() }
                        if RoomCaptureSession.isSupported {
                            Text("In a well-lit room, turn slowly to show every wall and corner. Keep your path clear.")
                            Text("LiDAR estimates the room shape. The camera pulse pauses during the scan. No images or floor plans are saved.")
                                .foregroundStyle(Theme.Color.textSecondary)
                            if scan.requested {
                                ProgressView("Checking camera access…")
                            } else {
                                Button(scan.size == nil ? "Start scan" : "Scan again") { scan.requested = true }
                                    .buttonStyle(ToolButtonStyle(isActive: scan.size == nil))
                            }
                        } else {
                            Text("This device has no RoomPlan support. Go back to enter the dimensions by hand.")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Button("Cancel") {
                scan.close()
                dismiss()
            }
            .buttonStyle(ToolButtonStyle())
        }
        .padding(Theme.Space.m)
        .navigationTitle("Scan room")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scan.requested) {
            if scan.requested { await scan.open(camera) }
        }
        .task(id: scan.processing) {
            guard scan.processing else { return }
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            if scan.processing { scan.close(issue: "The scan timed out. Try again or enter the dimensions by hand.") }
        }
        .onChange(of: scenePhase) { _, phase in
            if (phase == .background && scan.requested) || (phase != .active && scan.preview != nil) {
                scan.close(issue: "Scan interrupted. Start again when the camera is available.")
            }
        }
        .onDisappear { scan.close() }
    }

    private func review(_ size: WallEstimate) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text("Check these estimates. Alcoves, sloped ceilings and open spaces can change the result.")
            LabeledContent("Length", value: NumberText.string(size.length, decimals: 2, unit: "m"))
            LabeledContent("Width", value: NumberText.string(size.width, decimals: 2, unit: "m"))
            LabeledContent("Height", value: NumberText.string(size.height, decimals: 2, unit: "m"))
            Button("Use dimensions") {
                onDimensions(size.length, size.width, size.height)
                dismiss()
            }
            .buttonStyle(ToolButtonStyle(isActive: true))
            .disabled(scan.requested)
        }
    }
}

private struct ScanPreview: UIViewRepresentable {
    let view: RoomCaptureView
    func makeUIView(context: Context) -> RoomCaptureView { view }
    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}

@MainActor
@Observable
private final class WallScan {
    var requested = false
    private(set) var processing = false
    private(set) var denied = false
    private(set) var issue: String?
    private(set) var size: WallEstimate?
    private(set) var preview: RoomCaptureView?
    private var owner: CameraPulseSource?
    private var generation: UInt64?
    private var receiver: WallReceiver?
    private var idleTimerBefore: Bool?

    func open(_ camera: CameraPulseSource) async {
        guard preview == nil, RoomCaptureSession.isSupported, CameraCapture.hasUsageDescription else {
            close(issue: "Room scanning is unavailable in this build.")
            return
        }
        issue = nil
        denied = false
        size = nil
        let allowed = await CameraCapture.requestAccess()
        guard requested, !Task.isCancelled else { return }
        guard allowed else {
            denied = true
            close(issue: "Camera access is off. Enable it in Settings or enter the dimensions by hand.")
            return
        }
        // Share the exclusive take slot with video, including pulse/sky suspension and recovery.
        guard let stamp = camera.beginTake() else {
            close(issue: "The camera is in use. Close the video take before scanning.")
            return
        }
        owner = camera
        generation = stamp
        requested = false
        let view = RoomCaptureView(frame: .zero)
        guard let session = view.captureSession else {
            close(issue: "The camera could not start.")
            return
        }
        let delegate = WallReceiver { [weak self] estimate in
            guard let self, self.generation == stamp, self.owner?.isCameraCurrent(stamp) == true else { return }
            guard self.processing, let estimate else {
                self.close(issue: "Could not identify two pairs of opposite walls. Scan the corners again or enter the dimensions by hand.")
                return
            }
            self.size = estimate
            self.close()
        }
        receiver = delegate
        view.delegate = delegate
        preview = view
        idleTimerBefore = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        session.run(configuration: RoomCaptureSession.Configuration())
    }

    func finish() {
        guard !processing, let preview else { return }
        processing = true
        preview.captureSession?.stop(pauseARSession: true)
    }

    func close(issue: String? = nil) {
        requested = false
        self.issue = issue
        preview?.delegate = nil
        if !processing { preview?.captureSession?.stop(pauseARSession: true) }
        preview = nil
        receiver = nil
        processing = false
        if let idleTimerBefore { UIApplication.shared.isIdleTimerDisabled = idleTimerBefore }
        idleTimerBefore = nil
        if let generation, let owner, owner.isCameraCurrent(generation) { owner.endTake() }
        generation = nil
        owner = nil
    }
}

/// RoomPlan may deliver callbacks outside the main actor. Reduce the result here
/// and send only dimensions. The delegate has no persistent representation.
private final class WallReceiver: NSObject, RoomCaptureViewDelegate, Sendable {
    let reply: @MainActor @Sendable (WallEstimate?) -> Void

    init(_ reply: @escaping @MainActor @Sendable (WallEstimate?) -> Void) {
        self.reply = reply
        super.init()
    }

    required init?(coder: NSCoder) { return nil }
    func encode(with coder: NSCoder) {}

    func captureView(shouldPresent data: CapturedRoomData, error: (any Error)?) -> Bool {
        if error == nil { return true }
        Task { @MainActor [reply] in reply(nil) }
        return false
    }

    func captureView(didPresent result: CapturedRoom, error: (any Error)?) {
        let estimate = error == nil ? WallEstimate(result) : nil
        Task { @MainActor [reply] in reply(estimate) }
    }
}

private struct WallEstimate: Sendable {
    let length: Double
    let width: Double
    let height: Double

    /// Project wall centres onto the longest wall's horizontal axes. A room
    /// rotated relative to the phone keeps its size, even with split walls.
    init?(_ room: CapturedRoom) {
        let walls = room.walls.filter { wall in
            if case .low = wall.confidence { return false }
            return wall.curve == nil && wall.dimensions.x.isFinite && wall.dimensions.x > 0
                && wall.dimensions.y.isFinite && wall.dimensions.y > 0
        }
        guard walls.count >= 4, let reference = walls.max(by: { $0.dimensions.x < $1.dimensions.x }) else { return nil }
        let axis = reference.transform.columns.0
        let magnitude = hypot(Double(axis.x), Double(axis.z))
        guard magnitude.isFinite, magnitude > 0.9 else { return nil }
        let x = Double(axis.x) / magnitude
        let z = Double(axis.z) / magnitude
        var ends: [Double] = []
        var sides: [Double] = []
        var heights: [Double] = []
        for wall in walls {
            let tangent = wall.transform.columns.0
            let centre = wall.transform.columns.3
            let alignment = abs(Double(tangent.x) * x + Double(tangent.z) * z)
            guard centre.x.isFinite, centre.z.isFinite, alignment.isFinite else { return nil }
            if alignment > 0.98 {
                sides.append(Double(centre.z) * x - Double(centre.x) * z)
            } else if alignment < 0.2 {
                ends.append(Double(centre.x) * x + Double(centre.z) * z)
            } else { continue }
            heights.append(Double(wall.dimensions.y))
        }
        guard let left = ends.min(), let right = ends.max(),
              let front = sides.min(), let back = sides.max(),
              right - left > 0.5, back - front > 0.5 else { return nil }
        length = max(right - left, back - front)
        width = min(right - left, back - front)
        height = heights.sorted()[heights.count / 2]
    }
}
#else
struct RoomScanView: View {
    let onDimensions: (Double, Double, Double) -> Void
    var body: some View { Text("Room scanning is unavailable. Go back to enter the dimensions by hand.") }
}
#endif
