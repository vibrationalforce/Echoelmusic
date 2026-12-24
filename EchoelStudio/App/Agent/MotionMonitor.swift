import CoreGraphics
import EchoelCore
import Metal
import MetalKit
import MetalPerformanceShaders
import SwiftUI
import UIKit

/// No independent playback clock. The parent chooses the exact frame to preview,
/// including during a paused scrub or when Reduce Motion is on.
struct MotionMonitor: View {
    let stage: AvatarStage
    let moment: AvatarStage.Moment
    @State private var useCanvas = false

    var body: some View {
        Group {
            if useCanvas {
                Canvas { canvas, size in
                    canvas.withCGContext { context in
                        AvatarDrawing.paint(stage, moment, in: context, size: size)
                    }
                }
            } else {
                MotionSurface(stage: stage, moment: moment) { useCanvas = true }
            }
        }
        .background(Color(.sRGB, red: 4.0 / 255, green: 12.0 / 255, blue: 25.0 / 255))
        .allowsHitTesting(false)
        .clipped()
    }
}

private struct MotionSurface: UIViewRepresentable {
    let stage: AvatarStage
    let moment: AvatarStage.Moment
    let fallback: @MainActor @Sendable () -> Void

    func makeUIView(context: Context) -> MotionMetalView {
        let view = MotionMetalView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm
        view.contentMode = .redraw
        view.configure(fallback: fallback)
        return view
    }

    func updateUIView(_ view: MotionMetalView, context: Context) {
        view.show(stage, moment)
    }
}

/// Rasterize the same vector paths as the writer directly into shared memory.
/// Metal resolves the supersampled image into the drawable using a built-in
/// bilinear kernel. No shader source, blocking GPU wait or per-frame upload.
private final class MotionMetalView: MTKView {
    private var fallback: (@MainActor @Sendable () -> Void)?
    private var queue: MTLCommandQueue?
    private var resolve: MPSImageBilinearScale?
    private var surface: MotionPixels?
    private var stage: AvatarStage?
    private var moment: AvatarStage.Moment?
    private var busy = false
    private var pending = false

    func configure(fallback: @escaping @MainActor @Sendable () -> Void) {
        self.fallback = fallback
        guard let device, MPSSupportsMTLDevice(device), let queue = device.makeCommandQueue() else {
            fail()
            return
        }
        self.queue = queue
        resolve = MPSImageBilinearScale(device: device)
    }

    func show(_ stage: AvatarStage, _ moment: AvatarStage.Moment) {
        guard self.stage != stage || self.moment != moment else { return }
        self.stage = stage
        self.moment = moment
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard window != nil, !bounds.isEmpty, let stage, let moment, let queue, let resolve else { return }
        // Coalesce updates while Metal owns the shared buffer. Even the last
        // frame of a scrub is redrawn once the previous command completes.
        guard !busy else { pending = true; return }
        guard let drawable = currentDrawable, let command = queue.makeCommandBuffer() else {
            fail()
            return
        }
        let target = drawable.texture
        let ratio = min(2, 1536.0 / Double(max(target.width, target.height)))
        let width = max(1, Int((Double(target.width) * ratio).rounded()))
        let height = max(1, Int((Double(target.height) * ratio).rounded()))
        if surface?.texture.width != width || surface?.texture.height != height {
            surface = MotionPixels(device: queue.device, width: width, height: height)
        }
        guard let surface else { fail(); return }
        let size = CGSize(width: width, height: height)
        let ctx = surface.context
        ctx.setFillColor(red: 4.0 / 255, green: 12.0 / 255, blue: 25.0 / 255, alpha: 1)
        ctx.fill(CGRect(origin: .zero, size: size))
        AvatarDrawing.paint(stage, moment, in: ctx, size: size)
        ctx.flush()
        resolve.encode(commandBuffer: command, sourceTexture: surface.texture, destinationTexture: target)
        busy = true
        command.addCompletedHandler { [weak self] result in
            let failed = result.status == .error
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.busy = false
                if failed { self.fail() }
                else if self.pending { self.pending = false; self.setNeedsDisplay() }
            }
        }
        command.present(drawable)
        command.commit()
    }

    private func fail() {
        guard let fallback else { return }
        self.fallback = nil
        queue = nil
        Task { @MainActor in fallback() }
    }
}

private struct MotionPixels {
    let buffer: MTLBuffer
    let texture: MTLTexture
    let context: CGContext

    init?(device: MTLDevice, width: Int, height: Int) {
        let format = MTLPixelFormat.bgra8Unorm
        let alignment = max(64, device.minimumLinearTextureAlignment(for: format))
        let row = ((4 * width + alignment - 1) / alignment) * alignment
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let buffer = device.makeBuffer(length: row * height, options: .storageModeShared),
              let texture = buffer.makeTexture(descriptor: descriptor, offset: 0, bytesPerRow: row),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: buffer.contents(), width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: row, space: space,
                                      bitmapInfo: bitmap) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        self.buffer = buffer
        self.texture = texture
        self.context = context
    }
}
