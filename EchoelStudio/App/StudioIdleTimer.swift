import EchoelCore
import Foundation
import UIKit

/// UIKit has one idle timer for the entire app, including every iPad window.
@MainActor
enum StudioIdleTimer {
    private static var policy = ScreenAwake()

    static func update(_ activity: ScreenAwake.Activity?, for owner: UUID) {
        apply(policy.update(activity, for: owner, idleTimerDisabled: UIApplication.shared.isIdleTimerDisabled))
    }

    static func becameActive() {
        apply(policy.onActivation)
    }

    private static func apply(_ disabled: Bool?) {
        if let disabled { UIApplication.shared.isIdleTimerDisabled = disabled }
    }

    /// The caller releases its own export in a defer, including failure and cancellation.
    static func beginPictureExport() -> UUID {
        let owner = UUID()
        update(.pictureExport, for: owner)
        return owner
    }
}
