import CoreGraphics
import CoreText
import CoreVideo
import EchoelCore
import EchoelEngine
import Foundation

/// Draw only on the finished, locked output of the Field pass. No frame is
/// retained across callbacks. This path is for the offline portrait film only.
struct LayerReelInk: Sendable {
    private let drawing: LayerReelDrawing

    init(project: Project, range: ClosedRange<Tick>, peaks: [Float]) {
        drawing = LayerReelDrawing(project: project, range: range, peaks: peaks, fps: FieldExport.framesPerSecond)
    }

    func draw(at seconds: Double, into frame: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(frame, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(frame, []) }
        let width = CVPixelBufferGetWidth(frame), height = CVPixelBufferGetHeight(frame)
        let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard width > 0, height > 0, let address = CVPixelBufferGetBaseAddress(frame),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: address, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: CVPixelBufferGetBytesPerRow(frame), space: space,
                                     bitmapInfo: bitmap) else { return false }
        let score = drawing.frame(at: seconds)
        func ink(_ rgb: Int, alpha: Double) -> CGColor {
            CGColor(red: CGFloat((rgb >> 16) & 255) / 255,
                    green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: CGFloat(alpha))
        }
        // Keep a moving camera plate behind the fine lines readable. The
        // uniform veil can only attenuate existing changes in the picture.
        canvas.scaleBy(x: CGFloat(width) / 1080, y: CGFloat(height) / 1920)
        canvas.setFillColor(ink(0x070b19, alpha: 0.53))
        canvas.fill(CGRect(x: 0, y: 0, width: 1080, height: 1920))
        canvas.setLineJoin(.round)
        canvas.setLineCap(.round)
        for stroke in score.strokes {
            canvas.setStrokeColor(ink(stroke.color, alpha: stroke.opacity))
            canvas.setLineWidth(CGFloat(stroke.width))
            canvas.addLines(between: stroke.points.map { CGPoint(x: $0.x, y: 1920 - $0.y) })
            canvas.strokePath()
        }
        for label in score.labels {
            let font = CTFontCreateWithName("Menlo-Bold" as CFString, CGFloat(label.size), nil)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink(label.color, alpha: label.opacity)
            ]
            let text = NSAttributedString(string: label.text, attributes: attributes)
            canvas.textMatrix = .identity
            canvas.textPosition = CGPoint(x: label.x, y: 1920 - label.y)
            CTLineDraw(CTLineCreateWithAttributedString(text as CFAttributedString), canvas)
        }
        canvas.flush()
        return true
    }
}
