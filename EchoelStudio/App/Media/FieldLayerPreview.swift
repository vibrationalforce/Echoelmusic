import AVFoundation
import CoreVideo
import EchoelCore
import EchoelDSP
import EchoelEngine
import MetalKit
import QuartzCore
import SwiftUI
import UIKit

/// The video window's picture with the Field over it (wave W15): the video's frames, placed upright
/// and whole, and the Field laid over them by the same GPU pass and the same formula as the export
/// (`FieldLayerPass`), in real time. It shows the film the export will write: the song as it plays
/// — its beat, its key and the master's level — without the body, which the export leaves out.
///
/// Light on the device: at most `FieldLayerPreview.framesPerSecond` frames a second, a drawable no
/// longer than `FieldLayerPreview.longestSide` pixels, no frame drawn while nothing has changed,
/// and the Field held still under Reduce Motion, Low Power Mode or a warm device. Everything that
/// moves is read in the view's own draw loop, never in a SwiftUI body (Law 6).
struct FieldLayerPicture: UIViewRepresentable {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    let monitor: VideoMonitor
    let layer: FieldLayer
    /// The system's Reduce Motion, read by the SwiftUI parent and handed down cold.
    let reduceMotion: Bool
    let lowFlicker: Bool

    func makeCoordinator() -> FieldLayerPreview { FieldLayerPreview() }

    @Environment(\.scenePhase) private var phase

    func makeUIView(context: Context) -> UIView {
        guard let pass = FieldLayerPass.make() else { return CheckedVideoView(frame: .zero) }
        let view = MTKView()
        let preview = context.coordinator
        view.device = pass.device
        preview.pass = pass
        view.delegate = preview
        view.clearColor = MetalFieldRenderer.ground
        // The pass computes linear light; the sRGB drawable encodes it on write.
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.framebufferOnly = true
        view.preferredFramesPerSecond = FieldLayerPreview.framesPerSecond
        view.isPaused = phase == .background || preview.pass == nil
        view.enableSetNeedsDisplay = false
        view.isOpaque = true
        // The preview sizes its drawable itself, capped (see `FieldLayerPreview.settleDrawable`).
        view.autoResizeDrawable = false
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ container: UIView, context: Context) {
        if let plain = container as? CheckedVideoView {
            plain.follow(monitor.player, frames: monitor.frames, lowFlicker: lowFlicker) { monitor.orientation }
            return
        }
        guard let view = container as? MTKView else { return }
        view.isPaused = phase == .background || context.coordinator.pass == nil
        // References and cold settings only; the playhead, the meter and the frames are read in
        // the draw loop.
        let preview = context.coordinator
        preview.store = store
        preview.engine = engine
        preview.monitor = monitor
        preview.layer = layer
        preview.reduceMotion = reduceMotion || lowFlicker
        preview.lowFlicker = lowFlicker
    }

    /// The view goes: the preview stops asking the engine for the spectrum.
    static func dismantleUIView(_ view: UIView, coordinator: FieldLayerPreview) {
        coordinator.letGo()
    }
}

/// Draws the video window's picture with the Field over it. `MTKView` calls it on the main thread
/// (its display link), so the song, the meter and the video frame are read under
/// `MainActor.assumeIsolated`.
final class FieldLayerPreview: NSObject, MTKViewDelegate {
    /// Half the Field window's rate: a card beside the work, not the stage.
    nonisolated static let framesPerSecond = 30
    /// The drawable's longest side, in pixels: enough for a card, a fraction of the GPU time of a
    /// full-resolution layer.
    nonisolated static let longestSide: CGFloat = 640

    var pass: FieldLayerPass?
    weak var store: ProjectStore?
    weak var engine: AudioEngine?
    weak var monitor: VideoMonitor?
    var layer = FieldLayer()
    var reduceMotion = false
    var lowFlicker = false

    private var motion = FieldMotion()
    /// The looks of the Field window, as a film draws them (`FieldLookMotion.step(drawing:)`),
    /// hearing the master live while a shown look listens; and the plate while one is the plate.
    private var lookMotion = FieldLookMotion()
    private var chladniMotion = ChladniMotion()
    private weak var listeningTo: AudioEngine?
    private var display = DisplayFlickerCompensation()
    private var lastPicture: CVPixelBuffer?
    /// What the last drawn frame showed: the same again is not drawn again.
    private var lastDrawn: Drawn?

    private struct Drawn: Equatable {
        let shown: FieldMotion.Shown
        let look: FieldLookMotion.Shown
        let plate: ChladniMotion.Shown?
        let layer: FieldLayer
        let gain: Double
        let compensation: Float
        let orientation: CGAffineTransform
        let width: Int
        let height: Int
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        MainActor.assumeIsolated {
            drawFrame(in: view, at: CACurrentMediaTime())
        }
    }

    @MainActor
    private func drawFrame(in view: MTKView, at now: Double) {
        guard let pass, let store, let engine else { return }
        settleDrawable(of: view)
        guard let monitor else { return }
        var proposed = display
        let timing = proposed.advance(at: now, lowFlicker: lowFlicker)
        let seconds = timing.motionSeconds
        guard lastDrawn == nil || seconds > 0 else { return }
        // Decode and count transitions against real presentation time, even on a slow device.
        let frameForDisplay = monitor.frames.frame(from: monitor.player.currentItem, at: now, blended: true)
        let picture = frameForDisplay.picture
        // The film the export will write: the song as it plays, without the body (`FieldExport`).
        let frame = FieldFrame.current(store: store, engine: engine).withoutBody
        let still = reduceMotion || Self.deviceAsksForStillness()
        // A missing texture or refused pass must not bank up a hidden change in the Field.
        var nextMotion = motion
        var nextLook = lookMotion
        var nextPlate = chladniMotion
        let shown = nextMotion.step(frame, after: seconds, still: still, patternScale: 1)
        // The looks chosen in the Field window, drawn as the export draws them; a look that listens
        // hears the master live here, where the export hears its mix.
        let choice = FieldLookChoice.onThisDevice
        listen(to: choice.listening.isEmpty ? nil : engine)
        let peaks = listeningTo?.fieldSpectrum.peaks ?? .silent
        let heard = FieldLookMotion.hearing(frequencies: peaks.frequencies, amplitudes: peaks.amplitudes, count: peaks.count)
        let look = nextLook.step(drawing: choice, from: frame, hertz: heard.hertz, drive: heard.drive,
                                   fieldPhase: shown.fieldPhase, after: seconds, still: still, patternScale: 1,
                                   cloudInput: .init(frequencies: peaks.frequencies, amplitudes: peaks.amplitudes, count: peaks.count))
        var plate: ChladniMotion.Shown?
        if look.primary == .chladni || look.partner == .chladni {
            plate = nextPlate.step(towards: ChladniPlate.modes(frequencies: peaks.frequencies, amplitudes: peaks.amplitudes,
                                                                   count: peaks.count),
                                       after: seconds, still: still)
        }
        let size = view.drawableSize
        // Compared as drawn: what no shown look reads (an unshown moiré's drift) does not wake the GPU.
        let drawn = Drawn(shown: shown, look: look.onScreen, plate: plate, layer: layer,
                          gain: frameForDisplay.gain, compensation: Float(timing.strength), orientation: monitor.orientation,
                          width: Int(size.width), height: Int(size.height))
        // Nothing changed: the last frame stays on the layer, and the GPU rests.
        if drawn == lastDrawn, picture === lastPicture {
            display = proposed
            motion = nextMotion
            lookMotion = nextLook
            chladniMotion = nextPlate
            return
        }
        guard let drawable = view.currentDrawable, let buffer = pass.queue.makeCommandBuffer() else { return }
        let wrapped = picture.flatMap { pass.texture($0) }
        if picture != nil, wrapped == nil { return }
        let placement = picture.flatMap { pixel -> FieldLayerPlacement? in
            let natural = CGSize(width: CVPixelBufferGetWidth(pixel), height: CVPixelBufferGetHeight(pixel))
            let placing = VideoExport.placement(natural: natural, transform: monitor.orientation,
                                                in: size, fit: .fit)
            return FieldLayerPlacement(placing: placing, sourceWidth: Double(natural.width),
                                       sourceHeight: Double(natural.height))
        }
        guard pass.encode(field: shown, look: look, plate: plate, over: wrapped.flatMap { CVMetalTextureGetTexture($0) },
                          placement: placement, layer: layer, gain: frameForDisplay.gain, compensation: drawn.compensation,
                          into: drawable.texture, on: buffer) else { return }
        // The frame's texture stays alive until the GPU has read it.
        let held = HeldTexture(texture: wrapped)
        buffer.addCompletedHandler { @Sendable _ in _ = held }
        buffer.present(drawable)
        buffer.commit()
        display = proposed
        motion = nextMotion
        lookMotion = nextLook
        chladniMotion = nextPlate
        lastDrawn = drawn
        lastPicture = picture
    }

    /// Asks `engine` for the master's spectrum (nil: no one), letting go of the one asked before.
    @MainActor
    private func listen(to engine: AudioEngine?) {
        guard listeningTo !== engine else { return }
        listeningTo?.listenForSpectrum(false, by: ObjectIdentifier(self))
        engine?.listenForSpectrum(true, by: ObjectIdentifier(self))
        listeningTo = engine
    }

    /// The preview goes: no analysis runs for a picture nobody draws.
    @MainActor
    func letGo() {
        listen(to: nil)
    }

    /// A warm device or Low Power Mode holds the layer still, as the Field window sheds its motion.
    @MainActor
    private static func deviceAsksForStillness() -> Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    }

    /// The drawable at the card's size on screen, its longest side capped at `longestSide`.
    @MainActor
    private func settleDrawable(of view: MTKView) {
        let traitScale = view.traitCollection.displayScale
        let scale = traitScale > 0 ? traitScale : view.contentScaleFactor
        var width = view.bounds.width * scale
        var height = view.bounds.height * scale
        let longest = Swift.max(width, height)
        if longest > Self.longestSide {
            width *= Self.longestSide / longest
            height *= Self.longestSide / longest
        }
        let want = CGSize(width: Swift.max(1, width.rounded()), height: Swift.max(1, height.rounded()))
        let have = view.drawableSize
        if Swift.abs(want.width - have.width) > 0.5 || Swift.abs(want.height - have.height) > 0.5 {
            view.drawableSize = want
        }
    }
}

/// Carries a frame's Metal texture to the GPU's completion thread, where nothing touches it but
/// its release, so the unchecked crossing is safe.
private struct HeldTexture: @unchecked Sendable {
    let texture: CVMetalTexture?
}

extension FieldLayer {
    /// The layer as kept on this device — the export's Field Layer and Field Opacity, in percent —
    /// held at Off where it cannot be drawn: what the export takes, and what the video window shows.
    static func stored(blend: FieldLayer.Blend, percent: Int) -> FieldLayer {
        MetalField.isAvailable ? FieldLayer(blend: blend, opacity: Double(percent) / 100) : FieldLayer()
    }
}

extension FieldLookChoice {
    /// The looks chosen in the Field window on this device, read from its settings as the window
    /// reads them (`@AppStorage`; a share nobody set is the standard one).
    static var onThisDevice: FieldLookChoice {
        let defaults = UserDefaults.standard
        return FieldLookChoice(storedPattern: defaults.string(forKey: FieldPattern.storageKey),
                               storedPartner: defaults.string(forKey: FieldPattern.blendStorageKey),
                               mixPercent: defaults.object(forKey: FieldPattern.blendMixStorageKey) as? Int
                                   ?? FieldPattern.standardMixPercent,
                               storedFold: defaults.object(forKey: FieldFold.storageKey) as? Int, material: .current)
    }
}
