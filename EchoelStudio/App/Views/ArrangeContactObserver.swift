import EchoelCore
import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// Observe direct touches at their shared window so fingers on two different clips, handles
/// or nested scroll views still belong to one sequence. Never claim a touch or delay a control.
struct ArrangeContactObserver: UIViewRepresentable {
    let contacts: ArrangeContacts

    final class Counter: UIGestureRecognizer {
        var contacts: ArrangeContacts?
        private var down = 0

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            down += touches.count
            contacts?.began(touches.count)
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            down -= touches.count
            contacts?.ended(touches.count)
            if down == 0 { state = .failed }
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            down -= touches.count
            contacts?.ended(touches.count, cancelled: true)
            if down <= 0 { state = .failed }
        }
        override func reset() {
            super.reset()
            down = 0
            contacts?.resetContacts()
        }
        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    }

    final class Anchor: UIView, UIGestureRecognizerDelegate {
        let counter = Counter(target: nil, action: nil)
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            bounds.contains(touch.location(in: self))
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
        anchor.counter.contacts = contacts
        anchor.counter.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        anchor.counter.delaysTouchesBegan = false
        anchor.counter.delaysTouchesEnded = false
        anchor.counter.cancelsTouchesInView = false
        return anchor
    }
    func updateUIView(_ uiView: Anchor, context: Context) {}
    static func dismantleUIView(_ uiView: Anchor, coordinator: ()) {
        uiView.counter.view?.removeGestureRecognizer(uiView.counter)
    }
}
