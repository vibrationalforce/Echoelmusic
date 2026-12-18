import EchoelCore
import Synchronization

/// One producer publishes an entire XYZ gesture in one word. A published snapshot
/// resolves the track IDs once. The render path never looks up an ID or a collection.
public final class VideoPadMixBus: Sendable {
    private let coordinates = Atomic<UInt64>(0)
    // Published once at the beginning of each mixer chunk. A touch arriving
    // between tracks cannot make two opposed corners both play at full level.
    private let latched = Atomic<UInt64>(0)

    func latch() {
        latched.store(coordinates.load(ordering: .acquiring), ordering: .relaxed)
    }

    public let sources: [VideoPadMixSource]

    public init?(tracks: [TrackID], project: Project, pose: VideoPadBlend) {
        guard let resolved = VideoPadMixSource.selection(tracks, in: project) else { return nil }
        sources = resolved
        move(pose)
        latch()
    }

    /// The high bit is a permanent cancellation fence for obsolete snapshots.
    public func close() { coordinates.store(1 << 63, ordering: .releasing) }

    public func move(_ pose: VideoPadBlend) {
        let before = coordinates.load(ordering: .acquiring)
        guard before >> 63 == 0 else { return }
        let word = UInt64((pose.x * 65536).rounded()) | UInt64((pose.y * 65536).rounded()) << 17
            | UInt64((pose.z * 65536).rounded()) << 34
        _ = coordinates.compareExchange(expected: before, desired: word, ordering: .acquiringAndReleasing)
    }

    public func matches(_ project: Project) -> Bool {
        sources.allSatisfy { source in
            guard let track = project.track(source.track) else { return false }
            return VideoPadMixSource(track, in: project) == source
        }
    }

    struct Lane: Sendable {
        let bus: VideoPadMixBus
        let index: Int
        let count: Int

        var gain: Float {
            let word = bus.latched.load(ordering: .relaxed)
            if word >> 63 != 0 { return 1 }
            let point = VideoPadBlend(x: Double(word & 131071) / 65536,
                                      y: Double((word >> 17) & 131071) / 65536,
                                      z: Double((word >> 34) & 131071) / 65536)
            return Float(point.weight(index, count: count))
        }
    }

    func lane(for id: TrackID) -> Lane? {
        guard let index = sources.firstIndex(where: { $0.track == id }) else { return nil }
        return Lane(bus: self, index: index, count: sources.count)
    }
}
