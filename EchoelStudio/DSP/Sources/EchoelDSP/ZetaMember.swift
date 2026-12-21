import Foundation

/// A separate address space for the one selected lower zone. CoreMIDI's 42-bit
/// endpoint, group, channel and key use at most 58 bits in a MIDI 2 owner.
/// Neither those owners nor the score or screen keys may receive a 48-step bend.
public enum ZetaMember {
    public static func owner(channel: UInt8) -> UInt64 {
        guard channel > 0, channel < 16 else { return 0 }
        return 0x8000_0000_0000_0000 | UInt64(channel)
    }

    public static func isOwner(_ owner: UInt64) -> Bool {
        owner > 0x8000_0000_0000_0000 && owner <= 0x8000_0000_0000_000F
    }

    public static func bendRatio(_ value: UInt32) -> Float {
        let centered = Float(Int64(value) - 0x8000_0000) / 2_147_483_648
        return exp2f(centered * 4)
    }
}
