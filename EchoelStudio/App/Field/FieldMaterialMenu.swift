import EchoelCore
import SwiftUI

extension FieldVoxelMaterial {
    /// Read once when capturing a shot or starting an offline export.
    static var current: Self {
        let defaults = UserDefaults.standard
        return Self(stored: defaults.string(forKey: surfaceKey), percent: defaults.object(forKey: mixKey) as? Int)
    }
}

/// Cold settings. Only an explicit storyboard action copies them into a shot.
struct FieldMaterialSettings: DynamicProperty {
    @AppStorage(FieldVoxelMaterial.surfaceKey) var surface = FieldVoxelMaterial.Surface.glass.rawValue
    @AppStorage(FieldVoxelMaterial.mixKey) var percent = FieldVoxelMaterial.standardMix

    var material: FieldVoxelMaterial {
        get { .init(stored: surface, percent: percent) }
        nonmutating set {
            surface = newValue.surface.rawValue
            percent = newValue.mixPercent
        }
    }
}

struct FieldMaterialMenu: View {
    private var settings = FieldMaterialSettings()

    var body: some View {
        let material = settings.material
        Menu("Material Designer", systemImage: "square.3.layers.3d") {
            Picker("Voxel surface", selection: Binding(get: { material.surface.rawValue }, set: { settings.surface = $0 })) {
                ForEach(FieldVoxelMaterial.Surface.allCases, id: \.self) { surface in
                    Text(surface.title).tag(surface.rawValue)
                }
            }
            Picker("Mix over ceramic", selection: Binding(get: { material.mixPercent }, set: { settings.percent = $0 })) {
                ForEach(0...10, id: \.self) { index in
                    Text("\(index * 10)%").tag(index * 10)
                    if index == 7 { Text("75%").tag(75) }
                }
            }
            Button("Reset Material") { settings.material = .init() }
            Text("Breath moves the surface. Pulse adds light. Both are optional and left out of exported video.")
        }
        .accessibilityValue("\(material.surface.title), \(material.mixPercent) percent over ceramic")
        .accessibilityIdentifier("field.material")
    }
}
