import EchoelCore
import Foundation
import Observation

@MainActor @Observable
final class VisionSong {
    let store = ProjectStore()
    var track: TrackID?
    var message = ""
    private var url: URL?

    var tracks: [Track] { store.project.tracks.filter { $0.kind == .audio || $0.kind == .instrument } }
    var position: SpatialPosition? {
        guard let track, let channel = store.project.track(track) else { return nil }
        return store.project.spatialPosition(of: channel, at: 0)
    }

    /// Captured at the start of one gesture in one volume window.
    struct PlacementOrigin: Equatable {
        let generation: Int
        let track: TrackID
        let object: SpatialObject?
        let position: SpatialPosition
    }

    var placementOrigin: PlacementOrigin? {
        guard let track, let channel = store.project.track(track) else { return nil }
        return PlacementOrigin(generation: store.documentGeneration, track: track,
                               object: channel.spatialObject, position: store.project.spatialPosition(of: channel, at: 0))
    }

    func finishPlacement(_ position: SpatialPosition, from origin: PlacementOrigin) {
        guard placementOrigin == origin else { return }
        place(position)
    }

    func open(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let project = try NativeSongFile.open(url)
            store.open(project)
            self.url = url
            track = tracks.first?.id
            message = ""
        } catch { message = error.localizedDescription }
    }

    func place(_ direction: SpatialPlacement) {
        guard let track, let channel = store.project.track(track) else { return }
        place(direction.position(distance: store.project.spatialPosition(of: channel, at: 0).distance))
    }

    func place(_ position: SpatialPosition) {
        guard let track, let channel = store.project.track(track), position.isValid else { return }
        let changes = SpatialPlacement.commands(for: position, in: store.project, track: channel)
        edit { try store.perform(changes, title: "Place spatial object") }
    }

    func undo() { edit { store.undo() } }

    private func edit(_ change: () throws -> Void) {
        guard let url else { return }
        let old = store.project
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try change()
            try NativeSongFile.save(store.project, replacing: old, at: url)
            message = ""
        } catch {
            store.open(old)
            message = error.localizedDescription
        }
    }
}
