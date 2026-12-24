import CoreGraphics
import EchoelCore
import Foundation
import SwiftUI

/// The same four shots drive the rehearsal, the reviewed reel and the movie.
struct AvatarStageEditor: View {
    @Environment(ProjectStore.self) private var store
    @Binding var stage: AvatarStage
    var shape: VideoExportPlan.Shape = .vertical
    var focus: Binding<Int>? = nil
    // Fixed-frame guide only. Music Clips intentionally conforms paths to bars.
    var shotFrames: [Int]? = nil
    @State private var localSelection = 0
    private var selected: Int {
        get { focus?.wrappedValue ?? localSelection }
        nonmutating set {
            if let focus { focus.wrappedValue = newValue } else { localSelection = newValue }
        }
    }
    @State private var previous: AvatarStage?
    @AppStorage("film.avatar.stage.v1") private var saved = Data()
    @State private var feedback = ""

    private func fits(_ candidate: AvatarStage) -> Bool {
        guard let shotFrames else { return true }
        guard shotFrames.count == candidate.shots.count else { return false }
        return candidate.shots.indices.allSatisfy { i in
            guard let track = candidate.shots[i].track else { return true }
            return track.frames == shotFrames[i]
        }
    }

    private func canSwap(with index: Int) -> Bool {
        var copy = stage
        copy.shots.swapAt(selected, index)
        return fits(copy)
    }

    var body: some View {
        Section {
            if focus == nil {
                Toggle("Avatar animation", isOn: $stage.enabled)
                    .frame(minHeight: Theme.Size.touch)
                    .accessibilityIdentifier("studio.avatar.enabled")
            }
            if stage.enabled {
                direction
                if stage.shots.count == 4, stage.shots.indices.contains(selected) {
                    storyboard
                    if focus == nil {
                        AvatarRehearsal(stage: stage, index: selected, shape: shape, tempo: store.project.tempo)
                    }
                    controls($stage.shots[selected])
                    productionSheet
                }
                if !stage.isValid {
                    Text("Check the concept and shot notes before exporting.")
                        .foregroundStyle(Theme.Color.warning)
                }
                storage
            }
        } footer: {
            if stage.enabled && focus == nil {
                Text("One performer across all four shots. Your concept and notes stay off screen. The exported animation follows the song and its mix.")
            }
        }
    }

    @ViewBuilder private var direction: some View {
        TextField("Concept or preset name", text: limited($stage.concept, to: 160), axis: .vertical)
            .lineLimit(1...3)
        Picker("Performer", selection: $stage.performer) {
            ForEach(AvatarStage.Performer.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Stepper("Body motion · \(stage.strength)%", value: $stage.strength, in: 0...100)
            .frame(minHeight: Theme.Size.touch)
        Menu("Replace four shots") {
            ForEach(AvatarStage.Arc.allCases, id: \.self) { arc in
                Button(arc.title) {
                    previous = stage
                    stage.arrange(arc)
                    selected = 0
                }
            }
        }
        .frame(minHeight: Theme.Size.touch)
        .accessibilityHint("Replace the staging and clear reference paths. Keep your performer and notes.")
        Button("Suggest takes for the cut", systemImage: "film.stack") {
            previous = stage
            stage = AvatarScene.suggestedCut(stage, shape: shape)
        }
        .frame(minHeight: Theme.Size.touch)
        .disabled(!stage.isValid)
        .accessibilityHint("Compare 81 edits in rehearsal. You can restore the previous setup.")
        Text("Compares horizontal head position and framing across four shots, including the loop. Review each take before export.")
            .font(.footnote)
        if let prior = previous {
            Button("Restore previous setup") {
                stage = prior
                previous = nil
            }
            .frame(minHeight: Theme.Size.touch)
            .disabled(!fits(prior))
            if !fits(prior) { Text("Restore the original shot lengths first.").font(.footnote) }
        }
    }

    private var storyboard: some View {
        HStack(spacing: Theme.Space.xs) {
            ForEach(stage.shots.indices, id: \.self) { i in
                let shot = stage.shots[i]
                Button { selected = i } label: {
                    VStack(spacing: Theme.Space.xs) {
                        AvatarStill(stage: stage, shape: shape, index: i, fraction: 0.32)
                            .frame(height: 76)
                        Text("\(i + 1)").font(.headline)
                    }
                    .frame(maxWidth: .infinity, minHeight: Theme.Size.touch)
                    .padding(.vertical, Theme.Space.xs)
                    .background(Theme.Color.background)
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.medium)
                        .strokeBorder(i == selected ? Theme.Color.accent : Theme.Color.borderStrong,
                                      lineWidth: i == selected ? 3 : 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Shot \(i + 1), \(shot.move.title), \(shot.camera.title), take \(shot.take.title)")
                .accessibilityAddTraits(i == selected ? .isSelected : [])
                .accessibilityIdentifier("studio.avatar.shot.\(i)")
            }
        }
    }

    @ViewBuilder private func controls(_ shot: Binding<AvatarStage.Shot>) -> some View {
        VStack(alignment: .leading) {
            Text("Shot \(selected + 1) · Take").font(.headline)
            EchoelSegments("Take", selection: shot.take, options: AvatarStage.Take.allCases.map {
                SegmentOption($0, $0.title)
            })
        }
        Picker("Movement", selection: shot.move) {
            ForEach(AvatarStage.Move.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Picker("Camera", selection: shot.camera) {
            ForEach(AvatarStage.Camera.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Picker("Prop", selection: shot.prop) {
            ForEach(AvatarStage.Prop.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        if let track = shot.wrappedValue.track {
            Text("Reference · \(track.target.rawValue) · \(track.keys.count) keyframes · \(track.frames) frames")
                .font(.footnote)
            Button("Remove reference path from shot \(selected + 1)") {
                previous = stage
                shot.wrappedValue.track = nil
            }
            .frame(minHeight: Theme.Size.touch)
            .accessibilityHint("Use Restore previous setup to undo.")
        }
        TextField("Shot note", text: limited(shot.note, to: 64), axis: .vertical)
            .lineLimit(1...2)
            .id(selected)
        Menu("Swap shot \(selected + 1) with…") {
            ForEach(stage.shots.indices, id: \.self) { i in
                if i != selected {
                    Button("Shot \(i + 1) · \(stage.shots[i].move.title)") {
                        guard canSwap(with: i) else { return }
                        previous = stage
                        stage.shots.swapAt(selected, i)
                        selected = i
                    }
                    .disabled(!canSwap(with: i))
                }
            }
        }
        .frame(minHeight: Theme.Size.touch)
    }

    private func limited(_ value: Binding<String>, to limit: Int) -> Binding<String> {
        Binding(get: { value.wrappedValue }, set: { value.wrappedValue = String($0.prefix(limit)) })
    }

    private var productionSheet: some View {
        DisclosureGroup("Production notes") {
            let props = AvatarStage.Prop.allCases.filter { prop in
                prop != .none && stage.shots.contains { $0.prop == prop }
            }
            let inventory = props.isEmpty ? "No props" : props.map(\.title).joined(separator: ", ")
            let lines = stage.shots.enumerated().map { index, shot in
                let cue = shot.note.isEmpty ? "" : " — " + shot.note
                return "\(index + 1). \(shot.camera.title) · \(shot.move.title) · \(shot.prop.title) · Take \(shot.take.title)" + cue
            }
            let notes = [stage.concept, shape.title + " · " + stage.performer.title, inventory] + lines
            Text(verbatim: notes.filter { !$0.isEmpty }.joined(separator: "\n"))
                .textSelection(.enabled)
        }
    }

    private var storage: some View {
        DisclosureGroup("Preset on this device") {
            if !saved.isEmpty {
                if saved.count <= 16_384, let preset = try? JSONDecoder().decode(AvatarStage.self, from: saved),
                   preset.enabled, preset.isValid {
                    let name = preset.concept.isEmpty ? preset.performer.title : preset.concept
                    Button("Load \(name)") {
                        previous = stage
                        stage = preset
                        selected = 0
                        feedback = "Loaded."
                    }
                    .frame(minHeight: Theme.Size.touch)
                    .disabled(!fits(preset))
                    if !fits(preset) {
                        Text("Preset paths need matching shot lengths. Import the original EchoelAI plan instead.")
                    }
                } else {
                    Text("This preset cannot be loaded.")
                }
            }
            if stage.hasTracks {
                Text("This preset also saves your motion coordinates on this device. Music Clips follows the song’s bars.")
                    .font(.footnote)
            }
            Button(saved.isEmpty ? "Save setup and notes" : "Replace saved setup and notes") {
                guard stage.isValid, let bytes = try? JSONEncoder().encode(stage), bytes.count <= 16_384 else {
                    feedback = "Shorten the concept or notes and try again."
                    return
                }
                saved = bytes
                feedback = "Saved on this device."
            }
            .frame(minHeight: Theme.Size.touch)
            .disabled(!stage.isValid)
            if !saved.isEmpty {
                Button("Clear saved preset", role: .destructive) {
                    saved = Data()
                    feedback = "Preset cleared. The current setup is unchanged."
                }
                .frame(minHeight: Theme.Size.touch)
            }
            if !feedback.isEmpty { Text(feedback).font(.footnote) }
        }
        .buttonStyle(.borderless)
    }
}

/// Two silent, illustrative 4/4 bars per shot at the initial project tempo. The clock stays inside this leaf.
private struct AvatarRehearsal: View {
    let stage: AvatarStage
    let index: Int
    let shape: VideoExportPlan.Shape
    let tempo: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDimFlashingLights) private var dimFlashes
    @Environment(\.scenePhase) private var phase
    @Environment(\.isEnabled) private var isEnabled
    @State private var started: Date?
    @State private var cursor = 0.32

    var body: some View {
        VStack(spacing: Theme.Space.xs) {
            ForegroundTimeline(.animation(minimumInterval: 1.0 / 24, paused: started == nil)) { date in
                let shown = min(0.999, position(at: date))
                VStack(spacing: Theme.Space.xs) {
                    AvatarStill(stage: stage, shape: shape, index: index, fraction: shown)
                        .frame(height: 220)
                        .accessibilityHidden(true)
                    HStack {
                        if !reduceMotion && !dimFlashes { transport }
                        Slider(value: Binding(get: { shown }, set: { started = nil; cursor = $0 }),
                               in: 0...0.999)
                            .frame(minHeight: Theme.Size.touch)
                            .accessibilityLabel("Shot \(index + 1) position")
                            .accessibilityValue("\(Int(shown * 100)) percent")
                    }
                }
            }
            Text("Silent rehearsal · shot \(index + 1) · 4/4 at \(NumberText.string(tempo, decimals: 2, unit: "BPM"))").font(.footnote)
        }
        .onChange(of: phase) { _, value in if value != .active { pause() } }
        .onChange(of: dimFlashes) { _, value in if value { pause() } }
        .onChange(of: reduceMotion) { _, value in if value { pause() } }
        .onChange(of: isEnabled) { _, value in if !value { pause() } }
        .onDisappear { pause() }
    }

    private var transport: some View {
        Button {
            if started == nil { started = .now } else { pause() }
        } label: {
            Image(systemName: started == nil ? "play.fill" : "pause.fill")
                .frame(width: Theme.Size.touch, height: Theme.Size.touch)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(started == nil ? "Play shot" : "Pause shot")
        .accessibilityIdentifier("studio.avatar.rehearse")
    }

    private func position(at date: Date) -> Double {
        guard let started else { return cursor }
        return (cursor + max(0, date.timeIntervalSince(started)) * max(1, tempo) / 480).truncatingRemainder(dividingBy: 1)
    }

    private func pause() {
        cursor = min(0.999, position(at: .now))
        started = nil
    }
}

private struct AvatarStill: View {
    let stage: AvatarStage
    let shape: VideoExportPlan.Shape
    let index: Int
    let fraction: Double

    var body: some View {
        let localBeat = (fraction * 8).truncatingRemainder(dividingBy: 1)
        let progress = (Double(index) + fraction) / 4
        Canvas { canvas, size in
            canvas.withCGContext { context in
                AvatarDrawing.draw(stage, progress: progress, beat: localBeat,
                                   level: 0.3 + 0.5 * (1 - localBeat), in: context, size: size)
            }
        }
        .aspectRatio(CGFloat(shape.width) / CGFloat(shape.height), contentMode: .fit)
        .background(Theme.Color.background)
        .clipped()
    }
}
