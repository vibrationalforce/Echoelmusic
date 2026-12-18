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

    private let sources: [(TrackID, MediaID)]

    public init?(tracks: [TrackID], project: Project, pose: VideoPadBlend) {
        guard (2...VideoPadBlend.limit).contains(tracks.count), Set(tracks).count == tracks.count else { return nil }
        let resolved = tracks.compactMap { id -> (TrackID, MediaID)? in
            guard let track = project.track(id), let audio = track.instrument.sample,
                  VideoPadPlan.source(for: track, in: project) != nil else { return nil }
            return (id, audio)
        }
        guard resolved.count == tracks.count else { return nil }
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
        sources.allSatisfy { id, sample in
            guard let track = project.track(id), track.instrument.sample == sample else { return false }
            return VideoPadPlan.source(for: track, in: project) != nil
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
        guard let index = sources.firstIndex(where: { $0.0 == id }) else { return nil }
        return Lane(bus: self, index: index, count: sources.count)
    }
}
