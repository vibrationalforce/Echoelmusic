import EchoelCore
import RealityKit
import SwiftUI
import UniformTypeIdentifiers

@main struct EchoelVision: App {
    @State private var song = VisionSong()
    var body: some SwiftUI.Scene {
        WindowGroup("Echoelmusic") { SongWindow(song: song) }
        WindowGroup(id: "object-field") { ObjectField(song: song) }
            .windowStyle(.volumetric)
            .defaultSize(width: 0.5, height: 0.5, depth: 0.5, in: .meters)
    }
}

private struct SongWindow: View {
    @Bindable var song: VisionSong
    @State private var opening = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Button("Open Song…") { opening = true }
            if !song.tracks.isEmpty {
                Section(song.store.project.name) {
                    Picker("Object track", selection: $song.track) {
                        ForEach(song.tracks) { track in Text(track.name).tag(Optional(track.id)) }
                    }
                    if let position = song.position {
                        Text("Song start · \(position.azimuth.formatted())° azimuth · \(position.elevation.formatted())° elevation · distance \(position.distance.formatted())")
                    }
                    Button("Open Spatial Field") { openWindow(id: "object-field") }
                    Text("Drag the green object to set its direction and distance, or select a grey direction.").font(.caption)
                    Menu("Place at song start") {
                        ForEach(SpatialPlacement.allCases, id: \.self) { target in
                            Button(target.rawValue.capitalized) { song.place(target) }
                        }
                    }
                    Button("Undo Last Placement") { song.undo() }.disabled(!song.store.canUndo)
                    Text("Placements save to this song.").font(.caption)
                }
            }
            if !song.message.isEmpty { Text(song.message) }
        }
        .fileImporter(isPresented: $opening, allowedContentTypes: [UTType(importedAs: "com.echoelmusic.song")]) { result in
            do { song.open(try result.get()) }
            catch let error as CocoaError where error.code == .userCancelled { }
            catch { song.message = error.localizedDescription }
        }
        .onOpenURL(perform: song.open)
    }
}

/// Six tappable positions around the listener. The bright object follows the authored radius.
private struct ObjectField: View {
    let song: VisionSong
    private let radius: Float = 0.18
    private struct Drag {
        let origin: VisionSong.PlacementOrigin
        var pose: SpatialPosition
    }
    @State private var drag: Drag?
    @GestureState private var dragging = false

    private var displayed: SpatialPosition? {
        if dragging, let drag, song.placementOrigin == drag.origin { return drag.pose }
        return song.position
    }

    var body: some View {
        GeometryReader3D { geometry in
            RealityView { content in
                let field = Entity()
                for target in SpatialPlacement.allCases {
                    let entity = ModelEntity(mesh: .generateSphere(radius: 0.021),
                                             materials: [SimpleMaterial(color: .gray, isMetallic: false)])
                    entity.name = target.rawValue
                    entity.position = radius * SpatialPlacement.point(for: target.position(distance: 1))
                    entity.components.set(InputTargetComponent())
                    entity.generateCollisionShapes(recursive: false)
                    field.addChild(entity)
                }
                let object = ModelEntity(mesh: .generateSphere(radius: 0.027),
                                         materials: [SimpleMaterial(color: .green, isMetallic: false)])
                object.name = "selected-position"
                object.components.set(InputTargetComponent())
                object.generateCollisionShapes(recursive: false)
                field.addChild(object)
                content.add(field)
            } update: { content in
                guard let field = content.entities.first, let object = field.findEntity(named: "selected-position") else { return }
                let bounds = content.convert(geometry.frame(in: .local), from: .local, to: .scene)
                field.position = bounds.center
                let diameter = 2 * (radius + 0.027)
                let extent = min(bounds.extents.x, bounds.extents.y, bounds.extents.z)
                if extent > 0 { field.scale = SIMD3(repeating: 0.9 * extent / diameter) }
                object.isEnabled = displayed != nil
                if let position = displayed { object.position = radius * SpatialPlacement.point(for: position) }
            }
            .gesture(SpatialTapGesture().targetedToAnyEntity().onEnded { hit in
                if let target = SpatialPlacement(rawValue: hit.entity.name) { song.place(target) }
            })
            .simultaneousGesture(DragGesture(coordinateSpace: .global).targetedToAnyEntity()
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { value in
                    guard value.entity.name == "selected-position", let field = value.entity.parent,
                          let origin = drag?.origin ?? song.placementOrigin, song.placementOrigin == origin else { return }
                    let movement = value.convert(value.translation3D, from: .global, to: .scene)
                    let point = SpatialPlacement.point(for: origin.position) + movement / (radius * field.scale.x)
                    if let pose = SpatialPlacement.position(at: point, previous: origin.position) {
                        drag = Drag(origin: origin, pose: pose)
                    }
                }
                .onEnded { _ in
                    if let drag { song.finishPlacement(drag.pose, from: drag.origin) }
                    drag = nil
                })
        }
        .onChange(of: dragging) { _, active in if !active { drag = nil } }
        .onDisappear { drag = nil }
    }
}
