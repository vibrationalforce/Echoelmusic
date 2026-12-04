import EchoelCore
import EchoelKernels
import SwiftUI

struct EffectPadView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(ParameterWriter.self) private var writer
    let owner: ParameterAddress.Owner
    let insert: InsertID
    let rows: [EffectParameter]
    @AppStorage private var mapping: Data
    @State private var point = CGPoint(x: 0.5, y: 0.5)
    @State private var generation: Int?
    @State private var wroteLive = false
    private let labels = ["Top Left", "Top Right", "Bottom Left", "Bottom Right"]

    init(owner: ParameterAddress.Owner, insert: InsertID, effect: StandardEffect) {
        self.owner = owner
        self.insert = insert
        rows = EffectKernel.parameters(for: effect)
        _mapping = AppStorage(wrappedValue: Data(), "effect.xy." + effect.rawValue)
    }

    private var assignments: [String] {
        if let chosen = try? JSONDecoder().decode([String].self, from: mapping), chosen.count == 4 { return chosen }
        return (0..<4).map { $0 < rows.count ? rows[$0].identifier : "" }
    }

    var body: some View {
        VStack {
            GeometryReader { area in
                ZStack {
                    RoundedRectangle(cornerRadius: Theme.Radius.medium).fill(Theme.Color.surfaceRaised)
                    Circle().fill(Theme.Color.accent).frame(width: 14, height: 14)
                        .position(x: point.x * area.size.width, y: (1 - point.y) * area.size.height)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { touch in
                    guard area.size.width > 0, area.size.height > 0 else { return }
                    move(x: touch.location.x / area.size.width, y: 1 - touch.location.y / area.size.height)
                }.onEnded { _ in finish() })
            }
            .frame(height: 154)
            .accessibilityElement()
            .accessibilityLabel("XY Pad")
            .accessibilityValue("X \(Int(point.x * 100)), Y \(Int(point.y * 100))")
            .accessibilityAction(named: "Move Left") { step(-0.1, 0) }
            .accessibilityAction(named: "Move Right") { step(0.1, 0) }
            .accessibilityAction(named: "Move Up") { step(0, 0.1) }
            .accessibilityAction(named: "Move Down") { step(0, -0.1) }

            ForEach(labels.indices, id: \.self) { i in
                Picker(labels[i], selection: Binding(get: { assignments[i] }, set: { choice in
                    var next = assignments
                    if !choice.isEmpty, let used = next.firstIndex(of: choice), used != i { next[used] = next[i] }
                    next[i] = choice
                    if let data = try? JSONEncoder().encode(next) { mapping = data }
                })) {
                    Text("Unassigned").tag("")
                    ForEach(rows, id: \.identifier) { Text($0.title).tag($0.identifier) }
                }
            }
        }
        .disabled(!engine.plugins.isLoaded(.insert(insert)))
        .onDisappear { finish() }
    }

    private func step(_ x: CGFloat, _ y: CGFloat) {
        move(x: point.x + x, y: point.y + y)
        finish()
    }

    private func move(x: CGFloat, y: CGFloat) {
        guard generation == nil || generation == store.documentGeneration else { finish(); return }
        if generation == nil {
            writer.endGesture()
            guard engine.plugins.store(into: store, only: .insert(insert), title: "Plugin Settings") else { return }
            generation = store.documentGeneration
        }
        point = CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
        let weights = EffectPad.weights(x: Double(point.x), y: Double(point.y))
        store.withGesture(key: "xy." + insert.description) {
            for (id, weight) in zip(assignments, weights) {
                guard let row = rows.first(where: { $0.identifier == id }) else { continue }
                let unit = PluginParameter(.insert(insert), address: UInt64(row.address))
                var travel = weight
                if row.unit == .choice || row.unit == .boolean {
                    let span = Double(row.range.upperBound - row.range.lowerBound)
                    travel = span > 0 ? (weight * span).rounded() / span : 0
                }
                if writer.set(ParameterAddress(owner, .plugin(unit)), normalized: travel, gesture: true) == nil {
                    wroteLive = true
                }
            }
        }
    }

    private func finish() {
        guard let generation else { return }
        if generation == store.documentGeneration, wroteLive {
            store.withGesture(key: "xy." + insert.description) {
                _ = engine.plugins.store(into: store, only: .insert(insert), title: "Move XY Pad")
            }
        }
        self.generation = nil
        wroteLive = false
        writer.endGesture()
    }
}
