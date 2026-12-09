import Foundation

/// An Audio Unit effect on a track's insert chain. The chain runs in order on the track's
/// signal before its fader and pan; a bypassed insert passes the signal through and keeps its
/// place and settings.
public struct Insert: Codable, Equatable, Sendable, Identifiable {
    public var id: InsertID
    public var plugin: PluginComponent
    /// The effect's own settings as it reported them, at most `PluginComponent.maximumStateBytes`.
    public var state: Data?
    public var isBypassed: Bool
    /// The sound the effect's detector hears in place of its own track's; nil: it hears itself.
    /// An effect that hears no key (every one but Echoel's Compressor) plays as without it.
    public var keyInput: KeyInput?

    /// Where a key comes from. An object, so what a later build adds to it (where the sound is
    /// taken, a filter) is a field of it and not a sibling of `keyInput`.
    public struct KeyInput: Codable, Equatable, Sendable {
        /// The track whose sound is the key: taken before that track's own inserts and fader, so
        /// a muted track still keys, and what its effects do to it does not.
        public var track: TrackID

        public init(track: TrackID) {
            self.track = track
        }
    }

    /// Effects on one track. Each one costs a render call per block.
    public static let maximumPerTrack = 8

    public init(id: InsertID = InsertID(), plugin: PluginComponent, state: Data? = nil, isBypassed: Bool = false,
                keyInput: KeyInput? = nil) {
        self.id = id
        self.plugin = plugin
        self.state = state
        self.isBypassed = isBypassed
        self.keyInput = keyInput
    }
}

extension Track {
    public func insertIndex(_ id: InsertID) -> Int? {
        inserts.firstIndex { $0.id == id }
    }
}
