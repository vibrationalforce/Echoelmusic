import Foundation
public enum WCSessionActivationState: Sendable { case activated, notActivated }
public protocol WCSessionDelegate: AnyObject {}
@MainActor public final class WCSession {
    public static let `default` = WCSession()
    public static func isSupported() -> Bool { true }
    public weak var delegate: WCSessionDelegate?
    public var activationState = WCSessionActivationState.activated
    public nonisolated let isReachable = true
    public nonisolated let isCompanionAppInstalled = true
    public struct Outgoing {
        public let bytes: Data
        public let reply: @Sendable (Data) -> Void
        public let error: @Sendable (any Error) -> Void
    }
    public private(set) var outgoing: [Outgoing] = []
    public func activate() { activationState = .activated }
    public func sendMessageData(_ bytes: Data, replyHandler: @escaping @Sendable (Data) -> Void,
                                errorHandler: @escaping @Sendable (any Error) -> Void) {
        outgoing.append(Outgoing(bytes: bytes, reply: replyHandler, error: errorHandler))
    }
}
