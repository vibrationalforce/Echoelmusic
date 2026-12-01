import EchoelCore
import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// Observe direct contacts in one editor, including touches that start on different child
/// views. Use window coordinates for distances so scrolling or resizing cannot feed back.
struct CanvasTouchObserver: UIViewRepresentable {
    enum Event {
        case began(CGPoint), changed(CanvasZoom.Scale), ended, cancelled
    }

    let contacts: ArrangeContacts
    let report: (Event) -> Void

    final class Counter: UIGestureRecognizer {
        weak var anchor: UIView?
        var contacts: ArrangeContacts?
        var report: ((Event) -> Void)?
        private var fingers = Set<UITouch>()
        private var initial: CanvasZoom.Scale?
        private var finished = false

        private func pair() -> (CanvasZoom.Scale, CGPoint)? {
            guard fingers.count == 2, let first = fingers.first,
                  let second = fingers.first(where: { $0 !== first }), let window = view,
                  let anchor else { return nil }
            let a = first.location(in: window), b = second.location(in: window)
            let center = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            return (.init(x: abs(a.x - b.x), y: abs(a.y - b.y)), anchor.convert(center, from: window))
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            fingers.formUnion(touches)
            contacts?.began(touches.count)
            guard !finished else { return }
            if fingers.count > 2 {
                finish(cancelled: true)
            } else if fingers.allSatisfy({ $0.type == .direct }), let (span, center) = pair() {
                initial = span
                report?(.began(center))
                state = .began
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let initial, let (span, _) = pair() else { return }
            report?(.changed(CanvasZoom.factors(from: initial, to: span)))
            state = .changed
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            if initial != nil {
                touchesMoved(touches, with: event)
                finish(cancelled: false)
            }
            release(touches, cancelled: false)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            finish(cancelled: true)
            release(touches, cancelled: true)
        }

        private func finish(cancelled: Bool) {
            if initial != nil { report?(cancelled ? .cancelled : .ended) }
            initial = nil
            finished = true
        }

        private func release(_ touches: Set<UITouch>, cancelled: Bool) {
            fingers.subtract(touches)
            contacts?.ended(touches.count, cancelled: cancelled)
            if fingers.isEmpty {
                state = state == .possible ? .failed : (cancelled ? .cancelled : .ended)
            }
        }

        override func reset() {
            super.reset()
            if initial != nil { report?(.cancelled) }
            initial = nil
            finished = false
            fingers.removeAll()
            contacts?.resetContacts()
        }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    }

    final class Anchor: UIView, UIGestureRecognizerDelegate {
        let counter = Counter(target: nil, action: nil)
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard bounds.contains(touch.location(in: self)), let hit = touch.view else { return false }
            // A sheet may cover a canvas while the underlying window remains mounted.
            return presentation(of: self) === presentation(of: hit)
        }

        private func presentation(of view: UIView) -> UIViewController? {
            var next: UIResponder? = view
            while let responder = next {
                if var controller = responder as? UIViewController {
                    while let parent = controller.parent { controller = parent }
                    return controller
                }
                next = responder.next
            }
            return nil
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if counter.view !== window {
                counter.view?.removeGestureRecognizer(counter)
                window?.addGestureRecognizer(counter)
            }
        }
    }

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.isUserInteractionEnabled = false
        anchor.counter.delegate = anchor
        anchor.counter.anchor = anchor
        anchor.counter.allowedTouchTypes = [UITouch.TouchType.direct, .pencil].map { NSNumber(value: $0.rawValue) }
        anchor.counter.delaysTouchesBegan = false
        anchor.counter.delaysTouchesEnded = false
        return anchor
    }

    func updateUIView(_ uiView: Anchor, context: Context) {
        uiView.counter.contacts = contacts
        uiView.counter.report = report
    }

    static func dismantleUIView(_ uiView: Anchor, coordinator: ()) {
        uiView.counter.view?.removeGestureRecognizer(uiView.counter)
        uiView.counter.report = nil
    }
}
