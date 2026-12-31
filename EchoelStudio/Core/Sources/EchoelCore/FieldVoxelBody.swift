import Foundation

/// Two optional accents for the voxel material. Pass the same frame used to step the
/// motion, already filtered for its destination. A stopped clock can retain its phase
/// and a breath can keep gliding after consent is withdrawn, so the frame gates both.
public struct FieldVoxelBody: Equatable, Sendable {
    public static let neutral = FieldVoxelBody()

    /// Signed displacement from the resting breath estimate, −1 ... 1.
    public let breath: Double
    /// One smooth accent per turn of the Field's rate-limited heart clock, 0 ... 1.
    public let pulse: Double

    private init() {
        breath = 0
        pulse = 0
    }

    public init(frame: FieldFrame, shown: FieldMotion.Shown, still: Bool) {
        guard !still else {
            self = .neutral
            return
        }
        if Self.valid(frame.breath), Self.valid(shown.breath) {
            breath = 2 * shown.breath - 1
        } else {
            breath = 0
        }
        if shown.hasPulse, Self.valid(frame.pulse), Self.valid(shown.pulsePhase) {
            pulse = 0.5 - 0.5 * cos(2 * Double.pi * shown.pulsePhase)
        } else {
            pulse = 0
        }
    }

    private static func valid(_ value: Double?) -> Bool {
        guard let value else { return false }
        return value.isFinite && (0...1).contains(value)
    }
}
