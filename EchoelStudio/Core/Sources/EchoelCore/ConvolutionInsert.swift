import Foundation

/// An offline insert. Its state is a reference to a regular media file in the portable song.
public enum ConvolutionInsert {
    public static let component = PluginComponent(type: PluginComponent.code("aufx"), subtype: PluginComponent.code("eIR1"),
                                                 manufacturer: PluginComponent.code("Echo"), name: "Convolution (Render)",
                                                 manufacturerName: "Echoelmusic")
    public static let maximumSeconds = 1.0
    public static let maximumSourceFrames = 192_000

    public static func accepts(_ file: MediaFile) -> Bool {
        file.kind == .audio && file.hasUsableFormat && file.duration <= maximumSeconds && file.frameCount <= maximumSourceFrames
    }

    private struct State: Codable {
        let impulseMedia: MediaID
    }

    /// The song's usual property-list insert state. The actual PCM stays in Media/.
    public static func state(for media: MediaID) -> Data? {
        try? PropertyListEncoder().encode(State(impulseMedia: media))
    }

    public static func media(of insert: Insert) -> MediaID? {
        guard insert.plugin == component, let state = insert.state, state.count <= 1024 else { return nil }
        return try? PropertyListDecoder().decode(State.self, from: state).impulseMedia
    }

    /// Change the response in place. A stale file chooser must never overwrite a later
    /// choice, a different plug-in or a removed insert.
    public static func replacement(for expected: Insert, on track: TrackID, with file: MediaFile,
                                   in project: Project) -> Command? {
        guard expected.plugin == component, accepts(file),
              let current = project.track(track)?.inserts.first(where: { $0.id == expected.id }),
              current.plugin == component, current.state == expected.state,
              let encoded = state(for: file.id) else { return nil }
        return .setInsertState(track: track, current.id, encoded)
    }

    public static func commands(file: MediaFile, on track: TrackID, id: InsertID = InsertID()) -> [Command] {
        [.addMedia(file), .addInsert(track: track, id: id, plugin: component, index: nil),
         .setInsertState(track: track, id, state(for: file.id))]
    }
}
