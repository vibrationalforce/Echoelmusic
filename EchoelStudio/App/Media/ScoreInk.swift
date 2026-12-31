import CoreGraphics
import CoreText
import EchoelCore
import Foundation

/// Draws a page of the score, on screen and into a PDF, from the outlines `ScorePages` laid out.
enum ScoreInk {
    enum Failure: Error { case cannotWrite }

    /// Draws in a context whose origin is at the top left with y down.
    static func draw(_ page: ScorePages.Page, in context: CGContext, ink: CGColor) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(ink)
        context.setStrokeColor(ink)
        context.setLineCap(.butt)
        context.setLineJoin(.miter)
        for shape in page.shapes {
            context.beginPath()
            for element in shape.elements {
                switch element {
                case let .move(point): context.move(to: point.cg)
                case let .line(point): context.addLine(to: point.cg)
                case let .curve(one, two, end): context.addCurve(to: end.cg, control1: one.cg, control2: two.cg)
                case .close: context.closePath()
                }
            }
            if let width = shape.lineWidth {
                context.setLineWidth(CGFloat(width))
                context.strokePath()
            } else {
                context.fillPath(using: .evenOdd)
            }
        }
        for label in page.labels {
            // The app's own face; every view has registered it before a score can be asked for.
            let face = label.style == .bold ? "AtkinsonHyperlegible-Bold" : "AtkinsonHyperlegible-Regular"
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(face as CFString, CGFloat(label.size), nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink,
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: label.text, attributes: attributes) as CFAttributedString)
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let left: CGFloat = switch label.anchor {
            case .start: 0
            case .middle: width / 2
            case .end: width
            }
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = CGPoint(x: CGFloat(label.x) - left, y: CGFloat(label.y))
            CTLineDraw(line, context)
        }
    }

    /// Writes every page as vectors, black on white, and opens the file again: on a full disk the
    /// context reports nothing.
    static func writePDF(_ pages: ScorePages, title: String, to url: URL, checkpoint: () throws -> Void) throws {
        var box = CGRect(x: 0, y: 0, width: pages.layout.width, height: pages.layout.height)
        let info = [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: "Echoelmusic"] as CFDictionary
        guard let context = CGContext(url as CFURL, mediaBox: &box, info) else { throw Failure.cannotWrite }
        for page in pages.pages {
            do { try checkpoint() } catch {
                context.closePDF()
                throw error
            }
            context.beginPDFPage(nil)
            context.translateBy(x: 0, y: box.height)
            context.scaleBy(x: 1, y: -1)
            draw(page, in: context, ink: CGColor(gray: 0, alpha: 1))
            context.endPDFPage()
        }
        context.closePDF()
        guard CGPDFDocument(url as CFURL)?.numberOfPages == pages.pages.count else { throw Failure.cannotWrite }
    }
}

private extension ScorePages.Point {
    var cg: CGPoint { CGPoint(x: x, y: y) }
}
