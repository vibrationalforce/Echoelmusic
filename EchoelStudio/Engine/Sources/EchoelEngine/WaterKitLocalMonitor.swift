import EchoelCore
import EchoelDSP
import Synchronization

/// One private preview lane for one stereo output graph. The device node that calls render must
/// not be the program source node, an input, an export renderer, or a stream source. This type
/// does not attach a device or expose its private player's PCM to another output path.
///
/// Invalidating a route is final. Retain the old monitor until its graph no longer calls it, and
/// make a new empty monitor for the next graph. Neither a pending pad nor a tail follows a route.
public final class WaterKitLocalMonitor: @unchecked Sendable {
    private let valid = Atomic<Bool>(true)
    private let player: PreviewPlayer
    public let sampleRate: Double

    // −18 dB on the private lane independent of the normal browser/cue path. Water Kit's
    // prepared peaks are below −3 dBFS, so even adding a full peak to Studio's −1 dBFS
    // output ceiling leaves headroom. There is no monitor-level control in this slice.
    public static let level: Double = -18

    public init?(sampleRate: Double, channelCount: Int) {
        guard channelCount == 2, (8_000...192_000).contains(sampleRate) else { return nil }
        self.sampleRate = sampleRate
        player = PreviewPlayer()
        player.setLevel(decibels: Self.level)
    }

    /// Issue only in the foreground on the matching graph, after checking recording, playback
    /// and ownership on the main actor. No fallback to a shared PreviewPlayer.
    @MainActor
    public func play(_ audition: WaterKitAudition, role: WaterKit.Role,
                     in project: Project, documentGeneration: Int) -> UInt64? {
        guard valid.load(ordering: .acquiring),
              let buffer = audition.buffer(for: role, in: project,
                                            documentGeneration: documentGeneration) else { return nil }
        return player.play(buffer)
    }

    @MainActor
    public func invalidate() {
        valid.store(false, ordering: .releasing)
        player.stop()
    }

    /// Render callback, once per block on the private destination only; never feed program
    /// pointers. Uses the same bounded playback as the native PreviewPlayer, with no monitor
    /// allocation, waits or device calls. A format mismatch produces silence, not a resampled
    /// continuation from an old route. Source-file rate conversion is still supported.
    public func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                       frames: Int, routeSampleRate: Double) {
        guard frames > 0 else { return }
        left.update(repeating: 0, count: frames)
        right.update(repeating: 0, count: frames)
        guard routeSampleRate == sampleRate else {
            valid.store(false, ordering: .releasing)
            return
        }
        guard frames <= EngineCore.maximumFrames, valid.load(ordering: .acquiring) else { return }
        player.render(left: left, right: right, frames: frames, outputRate: sampleRate)
        // If a route notification caught this block in flight, don't publish its private PCM.
        if !valid.load(ordering: .acquiring) {
            left.update(repeating: 0, count: frames)
            right.update(repeating: 0, count: frames)
        }
    }
}
