import EchoelCore
import SwiftUI

/// The two nested scroll views supply their own origins. Scrolling alone must not redraw an editor.
@MainActor private final class CanvasOrigin {
    var x: CGFloat = 0
    var y: CGFloat = 0
}

@MainActor
struct EditorCanvasZoom: DynamicProperty {
    let kind: CanvasZoom
    @AppStorage private var savedX: Double?
    @AppStorage private var savedY: Double?
    @State private var live: CanvasZoom.Scale?
    @State private var start: Start?
    @State private var origin = CanvasOrigin()
    @State private var xPosition = ScrollPosition(edge: .leading)
    @State private var yPosition = ScrollPosition(edge: .top)
    @State var contacts = ArrangeContacts()

    private struct Start {
        let scale: CanvasZoom.Scale
        let scroll: CGPoint
        let finger: CGPoint
    }

    init(_ kind: CanvasZoom) {
        self.kind = kind
        let keys: (String, String)
        switch kind {
        case .arrange: keys = (ArrangeZoom.storageKey, "arrange.rowZoom")
        case .notes: keys = ("pianoRoll.timeZoom", "pianoRoll.zoom")
        case .steps: keys = ("stepGrid.timeZoom", "stepGrid.rowZoom")
        case .session: keys = ("session.columnZoom", "session.rowZoom")
        }
        _savedX = AppStorage(keys.0)
        _savedY = AppStorage(keys.1)
    }

    var scale: CanvasZoom.Scale { live ?? kind.stored(x: savedX, y: savedY) }
    var isPinching: Bool { start != nil }
    var horizontalPosition: Binding<ScrollPosition> { $xPosition }

    func horizontal<V: View>(_ view: V, didScroll: @escaping (CGRect) -> Void) -> some View {
        view.scrollPosition($xPosition)
            .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in
                origin.x = rect.minX
                didScroll(rect)
            }
    }

    func grid<V: View>(_ view: V) -> some View {
        view.scrollPosition($xPosition)
            .onScrollGeometryChange(for: CGPoint.self) { $0.visibleRect.origin } action: { _, point in
                origin.x = point.x
                origin.y = point.y
            }
    }

    func vertical<V: View>(_ view: V) -> some View {
        view.scrollPosition($yPosition)
            .onScrollGeometryChange(for: CGFloat.self) { $0.visibleRect.minY } action: { _, y in origin.y = y }
    }

    func observer(gutter: CGFloat, header: CGFloat = 0, spacing: CGSize = .zero,
                  unit: CGSize = CGSize(width: 1, height: 1)) -> some View {
        CanvasTouchObserver(contacts: contacts) { event in
            switch event {
            case .began(let point):
                start = Start(scale: scale, scroll: CGPoint(x: origin.x, y: origin.y),
                              finger: CGPoint(x: max(0, point.x - gutter), y: point.y))
            case .changed(let factor):
                guard let start else { return }
                let next = kind.scaled(start.scale, by: factor)
                if next != scale {
                    live = next
                    anchor(start, at: next, header: header, spacing: spacing, unit: unit)
                }
            case .ended:
                if let live { save(live) }
                live = nil
                start = nil
            case .cancelled:
                if let start, live != nil {
                    scroll(to: start.scroll)
                }
                live = nil
                start = nil
            }
        }
    }

    private func anchor(_ start: Start, at next: CanvasZoom.Scale, header: CGFloat,
                        spacing: CGSize, unit: CGSize) {
        let xRatio = (unit.width * next.x + spacing.width) / (unit.width * start.scale.x + spacing.width)
        let yRatio = (unit.height * next.y + spacing.height) / (unit.height * start.scale.y + spacing.height)
        let x = CanvasZoom.offset(start: start.scroll.x, finger: start.finger.x, fixed: 0, ratio: xRatio)
        let y = CanvasZoom.offset(start: start.scroll.y, finger: start.finger.y, fixed: header, ratio: yRatio)
        scroll(to: CGPoint(x: x, y: y))
    }

    private func scroll(to point: CGPoint) {
        if kind == .session {
            xPosition.scrollTo(point: point)
        } else {
            xPosition.scrollTo(x: point.x)
            yPosition.scrollTo(y: point.y)
        }
    }

    func accessible<V: View>(_ view: V) -> some View {
        view
            .accessibilityAction(named: "Wider columns") { adjust(x: 1.5, y: 1) }
            .accessibilityAction(named: "Narrower columns") { adjust(x: 1 / 1.5, y: 1) }
            .accessibilityAction(named: "Taller rows") { adjust(x: 1, y: 1.5) }
            .accessibilityAction(named: "Shorter rows") { adjust(x: 1, y: 1 / 1.5) }
            .accessibilityAction(named: "Reset zoom") { save(kind.stored(x: nil, y: nil)) }
    }

    private func adjust(x: Double, y: Double) { save(kind.scaled(scale, by: .init(x: x, y: y))) }
    private func save(_ value: CanvasZoom.Scale) { savedX = value.x; savedY = value.y }
}

extension View {
    func canvasColumns(_ zoom: EditorCanvasZoom, didScroll: @escaping (CGRect) -> Void = { _ in }) -> some View {
        zoom.horizontal(self, didScroll: didScroll)
    }
    func canvasGrid(_ zoom: EditorCanvasZoom) -> some View { zoom.grid(self) }
    func canvasRows(_ zoom: EditorCanvasZoom) -> some View { zoom.vertical(self) }
    func canvasZoomActions(_ zoom: EditorCanvasZoom) -> some View { zoom.accessible(self) }
}
