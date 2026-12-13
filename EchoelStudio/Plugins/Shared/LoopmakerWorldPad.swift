import AudioToolbox
import SwiftUI

struct LoopmakerWorldPad: View {
    let model: PluginControlsModel
    let x: AUParameter
    let y: AUParameter
    @State private var editing = false
    private let names = ["Self-observation", "Still tones", "Broken Beat", "House"]

    private var horizontal: CGFloat { CGFloat(model.values[x.address] ?? x.value) }
    private var vertical: CGFloat { CGFloat(model.values[y.address] ?? y.value) }
    private func select(_ h: CGFloat, _ v: CGFloat) {
        model.set(x, Float(min(1, max(0, h))))
        model.set(y, Float(min(1, max(0, v))))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sound world").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 135))]) {
                ForEach(names.indices, id: \.self) { i in
                    Button { select(CGFloat(i % 2), CGFloat(i / 2)) } label: {
                        Text(names[i]).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityAddTraits(horizontal == CGFloat(i % 2) && vertical == CGFloat(i / 2) ? .isSelected : [])
                }
            }
            Button { editing = true } label: {
                Text("Open XY pad").frame(minHeight: 44)
            }
                .accessibilityHint("Opens a separate touch surface. The two World controls also adjust each axis.")
        }
        .sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Sound world").font(.headline)
                    Spacer()
                    Button("Done") { editing = false }.frame(minWidth: 52, minHeight: 44)
                }
                Text("Top: Broken Beat to House. Bottom: Self-observation to Still tones.")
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
                        select($0.location.x / width, 1 - $0.location.y / height)
                    })
                }
                .accessibilityHidden(true)
                Slider(value: Binding(get: { Double(horizontal) }, set: { select(CGFloat($0), vertical) }), in: 0...1)
                    .accessibilityLabel("World X").frame(minHeight: 44)
                Slider(value: Binding(get: { Double(vertical) }, set: { select(horizontal, CGFloat($0)) }), in: 0...1)
                    .accessibilityLabel("World Y").frame(minHeight: 44)
            }.padding()
        }
    }
}
