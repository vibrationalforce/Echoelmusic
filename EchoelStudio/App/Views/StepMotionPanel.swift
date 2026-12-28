import EchoelCore
import EchoelKernels
import Observation
import SwiftUI

/// A scratch pad belonging to the open Steps editor. Only Review → Apply writes to the song.
@MainActor
@Observable
final class StepMotionDraft {
    // The parent observes only the transition between clean and dirty, never every drag.
    private(set) var hasDraft = false
    var lanes: [ParameterAddress: StepMotion.Lane] = [:] {
        didSet { if hasDraft == lanes.isEmpty { hasDraft = !lanes.isEmpty } }
    }
    var selected: ParameterAddress?
    var range: Range<Tick>?
}

struct StepMotionPanel: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(\.verticalSizeClass) private var height
    let clip: Clip
    let step: Tick
    let color: Color
    let draft: StepMotionDraft
    @State private var capture = false
    @State private var message: String?
    @State private var proposal: Proposal?

    private struct Control: Identifiable {
        let row: ParameterDescriptor
        let label: String
        var id: ParameterAddress { row.address }
    }

    private struct Proposal {
        let edit: CreativeSongTool.Preview
        let range: Range<Tick>
        let step: Tick
        let positions: [ParameterAddress: Double]
        let summary: String
        let lanes: [ParameterAddress: StepMotion.Lane]
    }

    var body: some View {
        if let location = store.project.clipLocation(clip.id) {
            let track = store.project.tracks[location.track]
            let options = controls(track)
            let spans = ranges(track)
            let active = draft.range ?? spans.first
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    if let control = options.first(where: { $0.id == draft.selected })
                        ?? options.first(where: { $0.id.key == SynthParameter.cutoff.key })
                        ?? options.first(where: { $0.id == .pan(track.id) }) ?? options.first {
                        let lane = draft.lanes[control.id] ?? initial(control, start: active?.lowerBound)
                        topRow(track, options, control, lane, spans, active)
                        editor(control, lane, active: active)
                        tools(control, lane, options: options, spans: spans, active: active)
                        if let message {
                            Text(message).font(Theme.Font.caption).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .frame(height: height == .compact ? 132 : 226)
            .onChange(of: engine.isPlaying) { _, running in if !running { capture = false } }
            .onChange(of: step) { _, _ in capture = false }
            .onChange(of: active) { _, _ in capture = false }
            .alert("Apply song automation?", isPresented: Binding(
                get: { proposal != nil }, set: { if !$0 { proposal = nil } }
            ), presenting: proposal) { item in
                Button("Apply") { apply(item, track: track.id) }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text(item.summary)
            }
        }
    }

    private func controls(_ track: Track) -> [Control] {
        var result = StepMotion.controls(in: store.project, track: track.id).map { row in
            let prefix = track.name + " "
            let name = row.title.hasPrefix(prefix) ? String(row.title.dropFirst(prefix.count)) : row.title
            return Control(row: row, label: name)
        }
        // Use the effect's own address table. The user can distinguish two instances by slot.
        for (index, insert) in track.inserts.enumerated() where !insert.isBypassed {
            guard let effect = StandardEffect(component: insert.plugin) else { continue }
            for parameter in EffectKernel.parameters(for: effect)
                where parameter.identifier == "mix" || parameter.identifier == "feedback" {
                let key = PluginParameter(.insert(insert.id), address: UInt64(parameter.address))
                let address = ParameterAddress.plugin(track.id, key)
                guard let row = store.project.descriptor(for: address),
                      engine.plugins.position(of: address) != nil else { continue }
                result.append(Control(row: row, label: "\(index + 1) · \(effect.title) \(parameter.title)"))
            }
        }
        return result
    }

    private func ranges(_ track: Track) -> [Range<Tick>] {
        var spans = Set<Range<Tick>>()
        for placement in track.placements where placement.clip == clip.id {
            guard placement.start >= 0, placement.start <= MusicalTime.maximumTick,
                  clip.length > 0, clip.length <= MusicalTime.maximumTick - placement.start else { continue }
            spans.insert(placement.start..<(placement.start + clip.length))
        }
        var result = spans.sorted { $0.lowerBound < $1.lowerBound }
        if let loop = engine.activeLoop, !spans.contains(loop) { result.append(loop) }
        return result
    }

    private func label(_ span: Range<Tick>) -> String {
        let meter = store.project.meterMap
        let first = meter.bar(at: span.lowerBound) + 1
        let last = meter.bar(at: span.upperBound - 1) + 1
        let name = span == engine.activeLoop ? "Song loop" : "Arrange"
        let offset = span.lowerBound - meter.barStart(at: span.lowerBound)
        let bars = first == last ? "\(first)" : "\(first)–\(last)"
        return name + " " + bars + (offset == 0 ? "" : " (+\(offset) ticks)")
    }

    private func initial(_ control: Control, start: Tick?) -> StepMotion.Lane {
        let row = control.row
        let count = min(16, max(1, StepEditing.stepCount(of: clip, step: step)))
        let old = store.project.automation(for: row.address)
        let base = store.project.value(of: row.address) ?? engine.plugins.position(of: row.address) ?? row.defaultValue
        return StepMotion.read(row, from: old, base: base, start: start ?? 0, step: step, count: count)
    }

    private func update(_ lane: StepMotion.Lane, in range: Range<Tick>?) {
        if draft.range == nil { draft.range = range }
        draft.lanes[lane.target] = lane
        message = nil
    }

    private func topRow(_ track: Track, _ options: [Control], _ control: Control, _ lane: StepMotion.Lane,
                        _ spans: [Range<Tick>], _ active: Range<Tick>?) -> some View {
        HStack(spacing: Theme.Space.m) {
            Menu {
                ForEach(options) { item in
                    let count = draft.lanes[item.id]?.values.count
                    Button(item.label + (count.map { " · \($0) steps" } ?? "")) {
                        draft.selected = item.id
                        capture = false
                        message = nil
                    }
                }
            } label: {
                Label(control.label, systemImage: "slider.horizontal.3")
                    .lineLimit(1).frame(minHeight: Theme.Size.touch)
            }.accessibilityLabel("Motion target, \(control.label)").accessibilityIdentifier("motion.target")
            Spacer(minLength: 0)
            Menu {
                ForEach([3, 5, 7, 8, 12, 15, 16, 24, 32, 64], id: \.self) { count in
                    Button("\(count) steps") { resize(lane, count, active) }
                }
                Menu("All lengths") {
                    ForEach(1...64, id: \.self) { count in
                        Button("\(count) steps") { resize(lane, count, active) }
                    }
                }
            } label: {
                Text("\(lane.values.count) steps").frame(minHeight: Theme.Size.touch)
            }.accessibilityLabel("Cycle, \(lane.values.count) steps").accessibilityIdentifier("motion.length")
            Button("Review \(draft.lanes.count)") {
                if let active { review(track, options: options, range: active) }
            }
            .frame(minHeight: Theme.Size.touch)
            .disabled(draft.lanes.isEmpty || !spans.contains(where: { $0 == active }))
            .accessibilityIdentifier("motion.review")
        }
        .font(Theme.Font.label)
    }

    private func resize(_ lane: StepMotion.Lane, _ count: Int, _ active: Range<Tick>?) {
        guard count != lane.values.count else { return }
        var next = lane
        next.resize(to: count)
        update(next, in: active)
        capture = false
    }

    private func editor(_ control: Control, _ lane: StepMotion.Lane, active: Range<Tick>?) -> some View {
        StepMotionCanvas(lane: lane, row: control.row, color: color, live: capture,
                         currentLane: { draft.lanes[control.id] ?? lane },
                         change: { update($0, in: active) }) {
            guard engine.isPlaying, let active, step > 0 else { return nil }
            let now = engine.playheadTick(in: store.project)
            guard active.contains(now) else { return nil }
            return Int((now - active.lowerBound) / step)
        }
        .id(control.id)
    }

    @ViewBuilder private func tools(_ control: Control, _ lane: StepMotion.Lane, options: [Control],
                                    spans: [Range<Tick>], active: Range<Tick>?) -> some View {
        let original = draft.lanes[control.id]
        let available = Set(options.map(\.id))
        ScrollView(.horizontal) {
            HStack(spacing: Theme.Space.m) {
                Menu {
                    ForEach(spans, id: \.self) { span in
                        Button(label(span)) { draft.range = span; message = nil }
                    }
                } label: {
                    Text(active.flatMap { spans.contains($0) ? label($0) : nil } ?? "Choose range")
                        .frame(minHeight: Theme.Size.touch)
                }.disabled(spans.isEmpty)
                Button(capture ? "End touch REC" : "Touch REC") { capture.toggle() }
                    .disabled(!engine.isPlaying || !spans.contains(where: { $0 == active }))
                    .accessibilityHint("During playback, move vertically to capture into this draft at the song playhead.")
                Button(lane.hold ? "Hold" : "Glide") {
                    var next = lane
                    next.hold.toggle()
                    update(next, in: active)
                }.accessibilityLabel(lane.hold ? "Hold each step. Switch to glide" : "Glide. Switch to hold")
                StepMotionExpressionMenu(clip: clip.id, count: lane.values.count) { values in
                    guard draft.lanes[control.id] == original, proposal == nil, !capture else {
                        report("The draft changed. Choose the gesture again.")
                        return false
                    }
                    var next = lane
                    next.values = values
                    update(next, in: active)
                    return true
                }.id(control.id).disabled(capture)
                if control.id.key.pluginParameter == nil {
                    BodyMappingMenu(target: control.id).id(control.id)
                }
                Menu("Discard") {
                    Button("Discard this cycle", role: .destructive) {
                        draft.lanes[control.id] = nil
                        if draft.lanes.isEmpty { draft.range = nil }
                        capture = false
                        message = nil
                    }.disabled(original == nil)
                    if !Set(draft.lanes.keys).isSubset(of: available) {
                        Button("Discard unavailable controls", role: .destructive) {
                            draft.lanes = draft.lanes.filter { available.contains($0.key) }
                            if draft.lanes.isEmpty { draft.range = nil }
                            capture = false
                            message = nil
                        }
                    }
                    Button("Discard all drafts", role: .destructive) {
                        draft.lanes.removeAll()
                        draft.selected = nil
                        draft.range = nil
                        message = nil
                        capture = false
                    }
                }.disabled(draft.lanes.isEmpty)
            }.font(Theme.Font.label).buttonStyle(.bordered)
        }
        Text(hint(spans: spans, active: active))
            .font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func hint(spans: [Range<Tick>], active: Range<Tick>?) -> String {
        guard !spans.isEmpty else { return "Place this clip in Arrange or turn on a song loop to write motion." }
        guard spans.contains(where: { $0 == active }) else { return "The range changed. Choose a new song range." }
        if capture { return "Slide vertically during the selected range. Only the draft changes." }
        return "Draw a cycle. Review to write it into Arrange. The song loop restarts all cycles."
    }

    private func review(_ track: Track, options: [Control], range: Range<Tick>) {
        capture = false
        do {
            let rows = options.filter { draft.lanes[$0.id] != nil }
            let lanes = rows.compactMap { draft.lanes[$0.id] }
            guard rows.count == draft.lanes.count else { throw StepMotion.Failure.target }
            var positions = [ParameterAddress: Double]()
            for lane in lanes where lane.target.key.pluginParameter != nil {
                guard let value = engine.plugins.position(of: lane.target) else { throw StepMotion.Failure.target }
                positions[lane.target] = value
            }
            let edit = try StepMotion.preview(in: store, track: track.id, range: range, step: step,
                                              lanes: lanes, insertPositions: positions)
            guard edit.changesSong else { return report("These cycles are already in the song.") }
            let capacity = Int((range.upperBound - range.lowerBound - 1) / step + 1)
            let names = rows.map { row -> String in
                let existing = store.project.automation(for: row.id) != nil
                let count = draft.lanes[row.id]?.values.count ?? 0
                let warning = count > capacity ? " (only first \(capacity) fit, remaining steps will be discarded)" : ""
                return "\(existing ? "Replace" : "Add") · \(row.label) · \(count) steps" + warning
            }
            let detail = "\(track.name) · \(label(range))\nTicks \(range.lowerBound) to \(range.upperBound), \(step) per step.\n"
                + names.joined(separator: "\n") + "\nOnly this song range changes. One Undo restores all lanes."
            proposal = Proposal(edit: edit, range: range, step: step, positions: positions, summary: detail, lanes: draft.lanes)
        } catch { report(error.localizedDescription) }
    }

    private func apply(_ plan: Proposal, track id: TrackID) {
        do {
            guard let track = store.project.track(id), ranges(track).contains(plan.range),
                  plan.step == step, plan.lanes == draft.lanes, (draft.range ?? ranges(track).first) == plan.range,
                  plan.positions.allSatisfy({ address, value in
                      guard let current = engine.plugins.position(of: address) else { return false }
                      return store.project.automation(for: address) != nil || current == value
                  }) else { return report("Motion changed. Review the range and controls again.") }
            try plan.edit.apply(to: store)
            draft.lanes.removeAll()
            draft.range = nil
            report("Motion applied. Edit the points in Arrange or use Undo.")
        } catch { report(error.localizedDescription) }
    }

    private func report(_ text: String) {
        message = text
        Theme.Accessibility.announce(Announcement(text, priority: .normal))
    }
}
