import Accelerate
import AVFoundation
import CoreImage
import EchoelCore
import Observation
import QuartzCore
import SwiftUI
import UIKit

/// Decodes at the player's time, but only the view's draw callback can publish a frame.
/// The measuring grid is downsampled from that very pixel buffer. A failed lock, scale
/// or measurement leaves the previous approved picture in place.
@MainActor
final class CheckedVideoFrames {
    let flashGate = VideoFlashGate()
    private weak var item: AVPlayerItem?
    private var output: AVPlayerItemVideoOutput?
    private var presentation = VideoFramePresentation<CVPixelBuffer>()
    private let side = VideoFlashCells.pixelsPerSide
    private var grid = [UInt8](repeating: 0, count: VideoFlashCells.pixelsPerSide * VideoFlashCells.pixelsPerSide * 4)

    func detach() {
        replaceOutput(for: nil)
        presentation.discardPicture()
    }

    private func replaceOutput(for current: AVPlayerItem?) {
        if let output, let item, item.outputs.contains(output) { item.remove(output) }
        item = current
        output = nil
        guard let current else { return }
        let attributes: [String: any Sendable] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let made = AVPlayerItemVideoOutput(pixelBufferAttributes: attributes)
        made.suppressesPlayerRendering = true
        current.add(made)
        output = made
    }

    func frame(from current: AVPlayerItem?, at now: Double, blended: Bool) -> (picture: CVPixelBuffer?, gain: Double) {
        if current !== item { replaceOutput(for: current) }
        if let output, current != nil {
            let target = output.itemTime(forHostTime: now)
            if target.isNumeric, output.hasNewPixelBuffer(forItemTime: target),
               let pixel = output.copyPixelBuffer(forItemTime: target, itemTimeForDisplay: nil),
               accept(pixel, blended: blended, at: now) {
                return approved()
            }
        }
        if current == nil { presentation.discardPicture() }
        presentation.hold(blended: blended, at: now)
        return approved()
    }

    private func approved() -> (picture: CVPixelBuffer?, gain: Double) {
        flashGate.update(presentation.gain)
        return (presentation.picture, presentation.gain)
    }

    private func accept(_ pixel: CVPixelBuffer, blended: Bool, at now: Double) -> Bool {
        guard CVPixelBufferGetPixelFormatType(pixel) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixel) else { return false }
        var source = vImage_Buffer(data: base, height: vImagePixelCount(CVPixelBufferGetHeight(pixel)),
                                   width: vImagePixelCount(CVPixelBufferGetWidth(pixel)),
                                   rowBytes: CVPixelBufferGetBytesPerRow(pixel))
        let size = side
        return grid.withUnsafeMutableBytes { bytes -> Bool in
            guard let address = bytes.baseAddress else { return false }
            var small = vImage_Buffer(data: address, height: vImagePixelCount(size), width: vImagePixelCount(size),
                                      rowBytes: size * 4)
            // The four interleaved channels retain their BGRA order when scaled.
            guard vImageScale_ARGB8888(&source, &small, nil, vImage_Flags(kvImageHighQualityResampling)) == kvImageNoError else {
                return false
            }
            return presentation.present(pixel, measuring: UnsafeRawBufferPointer(bytes), width: size, height: size,
                                        bytesPerRow: small.rowBytes, blended: blended, at: now)
        }
    }
}

/// Only the note in the window's bar observes this value.
@MainActor @Observable
final class VideoFlashGate {
    private(set) var isLimiting = false
    func update(_ gain: Double) {
        let limiting = gain < 1
        if limiting != isLimiting { isLimiting = limiting }
    }
}

/// The plain picture commits one still image and its opacity in one nonanimated layer transaction.
/// No player is attached to a visible layer or able to enqueue a later frame.
@MainActor
final class CheckedVideoView: UIView {
    private static let imageContext = CIContext(options: [.cacheIntermediates: false])
    private static let displaySpace = CGColorSpace(name: CGColorSpace.sRGB)
    private let still = CALayer()
    private var displayLink: CADisplayLink?
    private weak var player: AVPlayer?
    private weak var frames: CheckedVideoFrames?
    private var orientation: (() -> CGAffineTransform)?
    private var display = DisplayFlickerCompensation()
    private var lowFlicker = false
    private var lastPicture: CVPixelBuffer?
    private var lastOrientation: CGAffineTransform = .identity

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isOpaque = true
        still.contentsGravity = .resizeAspect
        layer.addSublayer(still)
    }

    required init?(coder: NSCoder) { nil }

    func follow(_ player: AVPlayer, frames: CheckedVideoFrames, lowFlicker: Bool,
                orientation: @escaping () -> CGAffineTransform) {
        self.player = player
        self.frames = frames
        self.lowFlicker = lowFlicker
        self.orientation = orientation
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        still.frame = bounds
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        guard window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(drawPicture))
        link.preferredFramesPerSecond = 60
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func drawPicture() {
        guard let frames else { return }
        let now = CACurrentMediaTime()
        let frame = frames.frame(from: player?.currentItem, at: now, blended: false)
        let timing = display.advance(at: now, lowFlicker: lowFlicker)
        let opacity = Float(timing.opacity(approvedGain: frame.gain))
        let transform = orientation?() ?? .identity
        let changed = frame.picture !== lastPicture || transform != lastOrientation
        guard changed || opacity != still.opacity else { return }
        var image: CGImage?
        if changed, let picture = frame.picture {
            // AVFoundation's track transform counts from the top left. Core Image counts from
            // the bottom left. The card's raster is capped independently of the source size.
            guard let space = Self.displaySpace else { return }
            let source = CIImage(cvPixelBuffer: picture, options: [.colorSpace: space])
            let flip = CGAffineTransform(scaleX: 1, y: -1)
            let upright = source.transformed(by: flip.concatenating(transform).concatenating(flip))
            let edge = max(upright.extent.width, upright.extent.height)
            guard edge.isFinite, edge > 0 else { return }
            let scale = min(1, FieldLayerPreview.longestSide / edge)
            let card = upright.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
            guard let made = Self.imageContext.createCGImage(card, from: card.extent, format: .RGBA8, colorSpace: space) else { return }
            image = made
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if changed { still.contents = image }
        still.opacity = opacity
        CATransaction.commit()
        lastPicture = frame.picture
        lastOrientation = transform
    }
}

struct CheckedPlayerPicture: UIViewRepresentable {
    let monitor: VideoMonitor
    let lowFlicker: Bool
    func makeUIView(context: Context) -> CheckedVideoView { CheckedVideoView(frame: .zero) }
    func updateUIView(_ view: CheckedVideoView, context: Context) {
        view.follow(monitor.player, frames: monitor.frames, lowFlicker: lowFlicker) { monitor.orientation }
    }
}
