import CoreGraphics
import CoreText
import CoreVideo
import EchoelCore
import Foundation

/// Burn the two independent text lanes into the offline film. Core Text runs
/// only when a label changes. The film's draw lock owns these two small images,
/// never a source frame or a live graphics context.
struct ReelLettering {
    private let track: ReelTextTrack
    private var banner: Tile?
    private var lyric: Tile?

    init(track: ReelTextTrack) {
        self.track = track
    }

    mutating func draw(at seconds: Double, overScore: Bool, into frame: CVPixelBuffer) -> Bool {
        guard seconds.isFinite, seconds >= 0 else { return false }
        let title = track.banner(at: seconds)
        let words = track.text(at: seconds)
        guard title != nil || words != nil else { return true }
        guard CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(frame, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(frame, []) }
        let width = CVPixelBufferGetWidth(frame), height = CVPixelBufferGetHeight(frame)
        guard width > 0, height > 0, let address = CVPixelBufferGetBaseAddress(frame),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: address, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: CVPixelBufferGetBytesPerRow(frame), space: space,
                                     bitmapInfo: Self.bitmap) else { return false }

        // At 1080 × 1920 the live rectangle spans x 112–894, y 420–1190
        // between the score header and the first instrument row. Reserve more
        // room on the right and at the bottom for players' controls.
        let w = CGFloat(width), h = CGFloat(height)
        let scale = min(w / 1080, h / 1920)
        let center = (w * 503 / 1080).rounded()
        func paint(_ line: ReelTextTrack.Line, at y: CGFloat, cached: inout Tile?) -> Bool {
            if cached?.line != line { cached = Tile(line: line, space: space) }
            guard let image = cached?.image else { return false }
            let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            let origin = CGPoint(x: (center - size.width / 2).rounded(), y: (h * (1 - y) - size.height / 2).rounded())
            canvas.draw(image, in: CGRect(origin: origin, size: size))
            return true
        }
        if let title, !paint(title, at: 0.305, cached: &banner) { return false }
        if let words, !paint(words, at: overScore ? 0.53 : 0.61, cached: &lyric) { return false }
        canvas.flush()
        return true
    }

    private static let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    private struct Tile {
        let line: ReelTextTrack.Line
        let image: CGImage

        init?(line: ReelTextTrack.Line, space: CGColorSpace) {
            let isLyric = line.role == .lyric
            let face = isLyric ? "AvenirNext-DemiBold" : "AvenirNext-Bold"
            for size: CGFloat in [68, 60, 54, 48, 42, 38, 34, 30, 26] {
                if isLyric && size > 54 { continue }
                let font = CTFontCreateWithName(face as CFString, size, nil)
                let attributes: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.98, alpha: 1)
                ]
                let text = NSAttributedString(string: line.text, attributes: attributes)
                if let result = Self.render(text, space: space, accent: !isLyric) {
                    self.line = line
                    image = result
                    return
                }
            }
            // Do not export a cropped cue or silently lose a word.
            return nil
        }

        /// Core Text breaks the original UTF-16 string using the chosen font
        /// and fallback glyphs. Fit by measured widths, including overhangs.
        private static func render(_ text: NSAttributedString, space: CGColorSpace, accent: Bool) -> CGImage? {
            let typesetter = CTTypesetterCreateWithAttributedString(text as CFAttributedString)
            var rows: [(line: CTLine, bounds: CGRect)] = []
            var position = 0
            var widest: CGFloat = 0
            var total: CGFloat = 0
            let gap: CGFloat = 5
            while position < text.length {
                let count = CTTypesetterSuggestLineBreak(typesetter, position, 710)
                guard count > 0, count <= text.length - position else { return nil }
                let row = CTTypesetterCreateLine(typesetter, CFRange(location: position, length: count))
                var up: CGFloat = 0, down: CGFloat = 0
                let advance = CTLineGetTypographicBounds(row, &up, &down, nil) - CTLineGetTrailingWhitespaceWidth(row)
                let box = CGRect(x: 0, y: -down, width: CGFloat(advance), height: up + down)
                    .union(CTLineGetBoundsWithOptions(row, .useGlyphPathBounds)).integral
                guard box.width.isFinite, box.height.isFinite, box.width <= 726, box.height > 0 else { return nil }
                widest = max(widest, box.width)
                total += box.height + (rows.isEmpty ? 0 : gap)
                guard total <= 276 else { return nil }
                rows.append((row, box))
                position += count
            }
            guard widest > 0, !rows.isEmpty else { return nil }
            let width = max(132, widest + 56), height = total + (accent ? 56 : 40)
            guard let panel = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8,
                                        bytesPerRow: 0, space: space, bitmapInfo: ReelLettering.bitmap) else { return nil }
            let plate = CGRect(x: 0, y: 0, width: width, height: height)
            panel.clear(plate)
            panel.setFillColor(CGColor(red: 0.023, green: 0.033, blue: 0.078, alpha: 0.86))
            panel.addPath(CGPath(roundedRect: plate, cornerWidth: 18, cornerHeight: 18, transform: nil))
            panel.fillPath()
            if accent {
                panel.setFillColor(CGColor(red: 0.51, green: 0.875, blue: 0.875, alpha: 1))
                panel.fill(CGRect(x: (plate.midX - 36).rounded(), y: height - 19, width: 72, height: 4))
            }
            var top = total + 20
            for row in rows {
                panel.textMatrix = .identity
                panel.textPosition = CGPoint(x: (plate.midX - row.bounds.midX).rounded(), y: top - row.bounds.maxY)
                CTLineDraw(row.line, panel)
                top -= row.bounds.height + gap
            }
            return panel.makeImage()
        }
    }
}
