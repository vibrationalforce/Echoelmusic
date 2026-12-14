/// Local rendering decisions. Values describe a black overlay, never nits or PWM.
public enum StudioDisplayPolicy {
    public static let dimmerKey = "studio.contentLevel"
    public static let stillKey = "studio.stillFieldAndVideo"
    public static let levels = [100, 80, 60, 45, 30]

    public static let levelRange = 30...100

    public static func level(_ stored: Int) -> Int {
        levelRange.contains(stored) ? stored : 100
    }

    public static func shade(level stored: Int, covered: Bool) -> Double {
        covered ? 1 : 1 - Double(level(stored)) / 100
    }

    public enum Preview: Sendable, Equatable { case adaptive, lowFlicker, still }

    public static func preview(low: Bool, still: Bool, system: Bool, localCover: Bool,
                               external: Bool) -> Preview {
        if still || system || (localCover && !external) { return .still }
        return low ? .lowFlicker : .adaptive
    }

    /// The black listening view belongs to one window and is never restored on launch.
    /// Keep touches away from the hidden instrument until the reveal is complete.
    public enum Cover: Sendable, Equatable {
        case open, listening, revealing
        public var interceptsTouches: Bool { self != .open }
        public var hidesPicture: Bool { self == .listening }

        public mutating func listen() {
            if self == .open { self = .listening }
        }
        public mutating func reveal() {
            if self == .listening { self = .revealing }
        }
        public mutating func didReveal() {
            if self == .revealing { self = .open }
        }
    }
}
