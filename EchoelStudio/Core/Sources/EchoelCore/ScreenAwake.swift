import Foundation

/// One idle timer serves every window. The first active owner saves the old setting
/// and only the last owner gives it back. Owners report changes with a stable ID.
public struct ScreenAwake: Sendable {
    public enum Activity: Sendable {
        case camera(VideoTakeLifecycle)
        case stream(StreamLifecycle)
        case pictureExport

        fileprivate var needsScreen: Bool {
            switch self {
            case .camera(let take): take.keepsScreenAwake
            case .stream(let stream): stream.canStop // Connecting or live, never closing.
            case .pictureExport: true
            }
        }
    }

    private var owners: Set<UUID> = []
    private var previous = false

    public init() {}

    /// Reapply after activation only while the app owns the timer.
    public var onActivation: Bool? { owners.isEmpty ? nil : true }

    /// The new idle-timer setting, or nil to leave it untouched. Passing nil ends this owner.
    public mutating func update(_ activity: Activity?, for owner: UUID, idleTimerDisabled: Bool) -> Bool? {
        if activity?.needsScreen == true {
            if owners.isEmpty { previous = idleTimerDisabled }
            owners.insert(owner)
            return true
        }
        guard owners.remove(owner) != nil else { return nil }
        return owners.isEmpty ? previous : true
    }
}
