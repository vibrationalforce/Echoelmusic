import AudioToolbox
import SwiftUI

struct LoopmakerWorldPad: View {
    let model: PluginControlsModel
    let x: AUParameter
    let y: AUParameter
    @State private var editing = false
    var acoustic = false
    private var names: [String] {
        acoustic ? ["Nylon", "Marimba", "Steel", "Glockenspiel"] : ["Self-observation", "Still tones", "Broken Beat", "House"]
    }
    private var heading: String { acoustic ? "Acoustic Morph XY" : "Sound world" }
    private var directions: String {
        acoustic ? "Steel and glockenspiel above, nylon and marimba below."
                 : "Broken Beat and House above, Self-observation and Still tones below."
    }

    private var horizontal: CGFloat { CGFloat(model.values[x.address] ?? x.value) }
    private var vertical: CGFloat { CGFloat(model.values[y.address] ?? y.value) }
    private func select(_ h: CGFloat, _ v: CGFloat) {
        model.set(x, Float(min(1, max(0, h))))
        model.set(y, Float(min(1, max(0, v))))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(heading).font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 135))]) {
                ForEach(names.indices, id: \.self) { i in
                    Button { select(CGFloat(i % 2), CGFloat(i / 2)) } label: {
                        Text(names[i]).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityAddTraits(horizontal == CGFloat(i % 2) && vertical == CGFloat(i / 2) ? .isSelected : [])
                }
            }
            if acoustic {
                Button("Center both axes") { select(0.5, 0.5) }.frame(minHeight: 44)
            }
            Button { editing = true } label: {
                Text("Open XY pad").frame(minHeight: 44)
            }
                .accessibilityHint("Opens a separate touch surface. The X and Y controls also adjust each axis.")
        }
        .sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(heading).font(.headline)
                    Spacer()
                    Button("Done") { editing = false }.frame(minWidth: 52, minHeight: 44)
                }
                Text(directions)
                GeometryReader { area in
                    let width = max(1, area.size.width), height = max(1, area.size.height)
                    ZStack {
                        RoundedRectangle(cornerRadius: 12).fill(LinearGradient(colors: [.secondary.opacity(0.12), .accentColor.opacity(0.30)], startPoint: .bottomLeading, endPoint: .topTrailing))
                        RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary)
                        Circle().fill(Color.accentColor).frame(width: 20, height: 20)
                            .position(x: 10 + horizontal * max(0, width-20),
                                      y: 10 + (1-vertical) * max(0, height-20))
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged {
                        guard width > 20, height > 20 else { return }
                        select(($0.location.x - 10) / (width - 20), 1 - ($0.location.y - 10) / (height - 20))
                    })
                }
                .accessibilityHidden(true)
                Slider(value: Binding(get: { Double(horizontal) }, set: { select(CGFloat($0), vertical) }), in: 0...1)
                    .accessibilityLabel(acoustic ? "Morph X" : "World X").frame(minHeight: 44)
                Slider(value: Binding(get: { Double(vertical) }, set: { select(horizontal, CGFloat($0)) }), in: 0...1)
                    .accessibilityLabel(acoustic ? "Morph Y" : "World Y").frame(minHeight: 44)
            }.padding()
        }
    }
}
