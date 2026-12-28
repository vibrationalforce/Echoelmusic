import CoreGraphics
import CoreVideo
import EchoelCore
import EchoelEngine
import Foundation

/// Rasterize identical paths on the editor canvas and on the completed Metal frame.
enum AvatarDrawing {
    static func draw(_ stage: AvatarStage, progress: Double, beat: Double, level: Double,
                     in context: CGContext, size: CGSize, inspectionDegrees: Double? = nil) {
        let moment = AvatarStage.Moment(progress: progress, beat: beat, level: level)
        paint(stage, moment, in: context, size: size, inspectionDegrees: inspectionDegrees)
    }

    static func paint(_ stage: AvatarStage, _ moment: AvatarStage.Moment, in context: CGContext, size: CGSize,
                      inspectionDegrees: Double? = nil) {
        context.saveGState()
        defer { context.restoreGState() }
        let scale = min(size.width / 800, size.height / 1080)
        context.translateBy(x: size.width / 2, y: size.height / 2)
        context.scaleBy(x: scale, y: scale)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        let paths = inspectionDegrees.map { AvatarScene.inspection(stage, at: moment, degrees: $0) }
            ?? AvatarScene.paths(for: stage, at: moment)
        for path in paths {
            guard let first = path.points.first else { continue }
            let r = CGFloat((path.rgb >> 16) & 255) / 255
            let g = CGFloat((path.rgb >> 8) & 255) / 255
            let b = CGFloat(path.rgb & 255) / 255
            context.beginPath()
            context.move(to: CGPoint(x: first.x, y: first.y))
            for p in path.points.dropFirst() { context.addLine(to: CGPoint(x: p.x, y: p.y)) }
            if path.width > 0 {
                context.setStrokeColor(red: r, green: g, blue: b, alpha: CGFloat(path.alpha))
                context.setLineWidth(CGFloat(path.width))
                context.strokePath()
            } else {
                context.setFillColor(red: r, green: g, blue: b, alpha: CGFloat(path.alpha))
                context.fillPath()
            }
        }
    }
}

/// Frozen scalar samples only. No cached pixels or time-dependent integrator.
struct AvatarFilm: Sendable {
    let stage: AvatarStage
    let moments: [AvatarStage.Moment]

    init(stage: AvatarStage, frames: [FieldFrame], endBar: Double) {
        self.stage = stage
        let clock = AvatarStage.Clock(startBar: frames.first?.bars ?? 0, endBar: endBar)
        moments = frames.map { frame in
            AvatarStage.Moment(progress: clock.progress(at: frame.bars), beat: frame.beatPhase,
                               level: frame.level, bars: frame.bars)
        }
    }

    func draw(at seconds: Double, into frame: CVPixelBuffer) -> Bool {
        guard seconds.isFinite, seconds >= 0, stage.enabled, stage.isValid, !moments.isEmpty,
              CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(frame, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(frame, []) }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
        let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard w > 0, h > 0, let data = CVPixelBufferGetBaseAddress(frame),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: data, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(frame), space: space,
                                  bitmapInfo: bitmap) else { return false }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        let moment = moments[FieldExport.index(at: seconds, count: moments.count)]
        AvatarDrawing.paint(stage, moment, in: ctx, size: CGSize(width: w, height: h))
        ctx.flush()
        return true
    }
}
