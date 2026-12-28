import EchoelCore
import SwiftUI

/// The step sequencer for a drum track: one row per kit piece, one cell per step. Tap a cell
/// to set or clear a hit, hold it to accent. The cells are a view over the clip's notes, so
/// whatever the piano roll or a recording put there shows here too. With VoiceOver the rotor
/// "Lanes" jumps to the first step of each kit piece, and every step says its beat
/// (accessibility audit 2026-11-01, M1).
struct StepGridView: View {
    @Environment(ProjectStore.self) private var store
    let clip: Clip
    let color: Color
    /// Step length in ticks: the editor's grid.
    let step: Tick
    let drumKit: Bool
    let audition: (Int, Int) -> Void
    var canvas = EditorCanvasZoom(.steps)
    @State private var editing = false
    @State private var motion = false
    let motionDraft: StepMotionDraft
    @State private var variationSeed: UInt64 = 0
    @Binding var selected: StepEditing.Cell?

    /// One step, a full touch target (44 pt) at the standard text size and growing with it — up
    /// to `largestCell`, so a bar of steps still reads as a row at the largest sizes (M3).
    @ScaledMetric(relativeTo: .body) private var cell: CGFloat = 44
    @ScaledMetric(relativeTo: .body) private var nameWidth: CGFloat = 92
    @ScaledMetric(relativeTo: .caption) private var rulerHeight: CGFloat = 24
    /// The rotor's marks: the first step of each lane.
    @Namespace private var lanesRotor

    private static let largestCell: CGFloat = 72
    private static let widestName: CGFloat = 128

    private var lanes: [DrumLane] {
        let defaults = drumKit ? DrumLane.standardKit : [72, 71, 69, 67, 65, 64, 62, 60].map {
            DrumLane(pitch: $0, name: NoteEditing.name(of: $0))
        }
        let extras = Set(clip.notes.map(\.pitch)).subtracting(defaults.map(\.pitch)).sorted(by: >)
        return defaults + extras.map { DrumLane(pitch: $0, name: NoteEditing.name(of: $0)) }
    }

    private var cellSize: CGFloat { Swift.min(cell, Self.largestCell) }
    private var columnWidth: CGFloat { cellSize * canvas.scale.x }
    private var laneHeight: CGFloat { cellSize * canvas.scale.y }
    private var nameColumn: CGFloat { Swift.min(nameWidth, Self.widestName) }

    var body: some View {
        let lanes = self.lanes
        let count = StepEditing.stepCount(of: clip, step: step)
        // The bars of the clip's own meter: the song's from where the clip is placed.
        let meter = store.project.clipMeter(clip.id)
        ScrollView(.vertical) {
            HStack(alignment: .top, spacing: Theme.Space.xs) {
                laneNames(lanes)
                // Column by column, and lazily: a sixteen-bar clip has 256 steps a lane, and only
                // the columns on screen are built (clip length menu, 2026-11-18).
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: Theme.Space.xxs) {
                        ForEach(0..<count, id: \.self) { index in
                            stepColumn(index, meter: meter, lanes: lanes)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        StepPlayhead(clip: clip.id, step: step, columnWidth: columnWidth + Theme.Space.xxs,
                                     height: CGFloat(lanes.count) * (laneHeight + Theme.Space.xxs))
                            .offset(y: rulerHeight + Theme.Space.xxs)
                    }
                }
                .canvasColumns(canvas)
            }
            .padding(Theme.Space.m)
        }
        .canvasRows(canvas)
        .background {
            canvas.observer(gutter: Theme.Space.m + nameColumn + Theme.Space.xs,
                            header: Theme.Space.m + rulerHeight + Theme.Space.xxs,
                            spacing: CGSize(width: Theme.Space.xxs, height: Theme.Space.xxs),
                            unit: CGSize(width: cellSize, height: cellSize))
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack(spacing: Theme.Space.m) {
                    Toggle("Edit step values", isOn: $editing)
                    Button {
                        motion.toggle()
                        if motion { editing = false }
                    } label: {
                        Label(motion ? "Close" : motionDraft.hasDraft ? "Motion •" : "Motion",
                              systemImage: "waveform.path")
                            .frame(minHeight: Theme.Size.touch)
                    }
                    .accessibilityLabel(motion ? "Close motion editor" : "Edit step motion")
                    .accessibilityIdentifier("steps.motion")
                }
                if motion {
                    StepMotionPanel(clip: clip, step: step, color: color, draft: motionDraft)
                } else if editing {
                    if let selected { inspector(selected) } else { Text("Tap a step to edit its hits.") }
                }
            }.padding(Theme.Space.s).background(Theme.Color.surface)
        }
        .onChange(of: editing) { _, active in
            if active { motion = false } else { selected = nil }
        }
        .onChange(of: step) { _, _ in selected = nil }
        .onChange(of: clip.id) { _, _ in selected = nil }
        .numberPadHost()
        .background(Theme.Color.background)
        .accessibilityRotor("Lanes") {
            ForEach(lanes) { lane in
                // A string label takes the id unlabeled when a namespace follows.
                AccessibilityRotorEntry(lane.name, lane.id, in: lanesRotor)
            }
        }
    }

    private func laneNames(_ lanes: [DrumLane]) -> some View {
        VStack(spacing: Theme.Space.xxs) {
            Text("Bar.beat")
                .font(Theme.Font.caption)
                .frame(width: nameColumn, height: rulerHeight, alignment: .leading)
                .accessibilityLabel("Step ruler")
                .canvasZoomActions(canvas)
            ForEach(lanes) { lane in
                Text(lane.name)
                    .font(Theme.Font.label)
                    .foregroundStyle(Theme.Color.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .frame(width: nameColumn, height: laneHeight, alignment: .leading)
                    .contextMenu { laneMenu(lane) }
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityAction(named: "Clear \(lane.name)") { clear(lane) }
                    .accessibilityAction(named: "Rotate \(lane.name) Later") { rotate(lane, by: 1) }
                    .accessibilityAction(named: "Rotate \(lane.name) Earlier") { rotate(lane, by: -1) }
            }
        }
    }

    /// Euclidean rhythms (ECHOELTOOLS A12): a few classic spreads, each filling the lane over the
    /// whole clip in the editor's steps; Rotate turns whatever the lane holds by one step. Only
    /// what the musician picks is written, one undo step each.
    @ViewBuilder
    private func laneMenu(_ lane: DrumLane) -> some View {
        Menu("Euclidean Rhythm", systemImage: "circle.dotted") {
            ForEach(Self.euclideanSpreads, id: \.self) { spread in
                Button("\(spread[0]) over \(spread[1])") { euclid(lane, hits: spread[0], steps: spread[1]) }
            }
        }
        Menu("Repeat Lane Cycle", systemImage: "repeat") {
            ForEach([3, 5, 7, 8, 12, 15, 16], id: \.self) { cycle in
                Button("\(cycle) steps") { repeatLane(lane, cycleSteps: cycle) }
                    .disabled(step <= 0 || Tick(cycle) * step >= clip.length)
                    .accessibilityHint("Repeat this pad's first \(cycle) steps; keep the other pads unchanged.")
            }
        }
        Button("Vary Pad Accents", systemImage: "shuffle") { varyAccents(lane) }
            .accessibilityHint("Make a reversible, bounded change to this pad's hit velocities.")
        Menu("Transfer Groove to Other Lanes", systemImage: "waveform") {
            ForEach([25, 50, 100], id: \.self) { percent in
                Button("\(percent)%") { transferGroove(lane, amount: Double(percent) / 100) }
            }
        }
        .accessibilityHint("Blend this pad's timing and relative accents into other pads.")
        Button("Rotate Later", systemImage: "arrow.right") { rotate(lane, by: 1) }
        Button("Rotate Earlier", systemImage: "arrow.left") { rotate(lane, by: -1) }
        Button("Clear \(lane.name)", systemImage: "xmark", role: .destructive) { clear(lane) }
    }

    /// Hits over steps: the tresillo and cinquillo, then spreads over three and four beats.
    private static let euclideanSpreads: [[Int]] = [[3, 8], [5, 8], [7, 8], [5, 12], [7, 12],
                                                    [3, 16], [5, 16], [7, 16], [9, 16], [11, 16]]

    private func euclid(_ lane: DrumLane, hits: Int, steps: Int) {
        guard let commands = StepEditing.euclid(in: clip, pitch: lane.pitch, hits: hits, steps: steps, step: step) else {
            return Theme.Accessibility.announce(Announcement("\(lane.name) already plays \(hits) over \(steps).", priority: .normal))
        }
        do {
            try store.perform(commands, title: "Euclidean Rhythm")
            Theme.Accessibility.announce(Announcement("\(lane.name): \(hits) over \(steps).", priority: .normal))
        } catch {
            Theme.Accessibility.announce(Announcement("The rhythm could not be written.", priority: .urgent))
        }
    }

    private func rotate(_ lane: DrumLane, by steps: Int) {
        guard let command = StepEditing.rotateLane(in: clip, pitch: lane.pitch, by: steps, step: step) else { return }
        try? store.perform(command)
    }

    private func repeatLane(_ lane: DrumLane, cycleSteps: Int) {
        guard let commands = StepEditing.repeatLaneCycle(in: clip, pitch: lane.pitch,
                                                         cycleSteps: cycleSteps, step: step) else {
            Theme.Accessibility.announce(Announcement("No different lane cycle to write.", priority: .normal))
            return
        }
        if apply(commands, title: "Repeat Lane Cycle") {
            Theme.Accessibility.announce(Announcement("\(lane.name): \(cycleSteps)-step cycle.", priority: .normal))
        }
    }

    private func varyAccents(_ lane: DrumLane) {
        variationSeed &+= 1
        guard let command = StepEditing.varyLaneAccents(in: clip, pitch: lane.pitch,
                                                        seed: variationSeed) else {
            Theme.Accessibility.announce(Announcement("No accent variation to write.", priority: .normal))
            return
        }
        if apply([command], title: "Vary Pad Accents") {
            Theme.Accessibility.announce(Announcement("\(lane.name) accents varied.", priority: .normal))
        }
    }

    private func transferGroove(_ lane: DrumLane, amount: Double) {
        let steps = step > 0 ? min(16, Int(clip.length / step)) : 0
        guard let groove = StepEditing.extractGroove(in: clip, from: lane.pitch, step: step, cycleSteps: steps) else {
            Theme.Accessibility.announce(Announcement("This lane has no groove to transfer.", priority: .normal))
            return
        }
        guard let command = StepEditing.applyGroove(groove, in: clip, excluding: lane.pitch,
                                                    amount: amount) else {
            Theme.Accessibility.announce(Announcement("Other lanes already match or have no matching steps.", priority: .normal))
            return
        }
        if apply([command], title: "Transfer Groove") {
            Theme.Accessibility.announce(Announcement("Groove transferred from \(lane.name) to other lanes.", priority: .normal))
        }
    }

    /// One step of every lane, top to bottom in the lanes' order.
    private func stepColumn(_ index: Int, meter: MeterMap, lanes: [DrumLane]) -> some View {
        let beat = StepEditing.beatLabel(at: Tick(index) * step, meter: meter)
        return VStack(spacing: Theme.Space.xxs) {
            Text(verbatim: beat ?? "")
                .font(Theme.Font.caption)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: columnWidth, height: rulerHeight)
                .accessibilityHidden(true)
            ForEach(lanes) { lane in
                rotorMark(stepCell(lane, index, meter: meter, onBeat: beat != nil), lane: lane, index: index)
            }
        }
    }

    private func stepCell(_ lane: DrumLane, _ index: Int, meter: MeterMap, onBeat: Bool) -> some View {
        let cell = StepEditing.Cell(pitch: lane.pitch, index: index)
        let mark = state(lane, index)
        let place = NoteEditing.spokenStep(index, step: step, meter: meter, clipLength: clip.length)
        let accentAction = mark == .accent ? "Remove Accent" : "Accent"
        return StepCell(state: mark, color: color, downbeat: onBeat, size: CGSize(width: columnWidth, height: laneHeight))
            .overlay {
                if editing && selected == cell {
                    RoundedRectangle(cornerRadius: Theme.Radius.small).strokeBorder(Theme.Color.text, lineWidth: 3)
                }
            }
            .onTapGesture { if !canvas.contacts.blocksEdits { activate(lane, index) } }
            .onLongPressGesture { if !editing && !canvas.contacts.blocksEdits { accent(lane, index) } }
            .accessibilityElement()
            .accessibilityLabel("\(lane.name), \(place)")
            .accessibilityValue(mark.spoken)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { activate(lane, index) }
            .accessibilityAction(named: accentAction) { accent(lane, index, announced: true) }
    }

    /// The first step of a lane is where the rotor's "Lanes" lands.
    @ViewBuilder
    private func rotorMark(_ content: some View, lane: DrumLane, index: Int) -> some View {
        if index == 0 {
            content.accessibilityRotorEntry(id: lane.id, in: lanesRotor)
        } else {
            content
        }
    }

    private func state(_ lane: DrumLane, _ index: Int) -> StepCell.Mark {
        guard let hit = StepEditing.hit(in: clip, pitch: lane.pitch, step: index, step: step) else { return .off }
        return hit.velocity >= StepEditing.accentVelocity ? .accent : .on
    }

    private func activate(_ lane: DrumLane, _ index: Int) {
        if editing {
            selected = StepEditing.Cell(pitch: lane.pitch, index: index)
            if let hit = StepEditing.hit(in: clip, pitch: lane.pitch, step: index, step: step) {
                audition(hit.pitch, hit.velocity)
            }
        } else { toggle(lane, index) }
    }

    @ViewBuilder private func inspector(_ cell: StepEditing.Cell) -> some View {
        let hits = cell.hits(in: clip, step: step)
        Text("\(NoteEditing.name(of: cell.pitch)) · Step \(cell.index + 1)")
        if let hit = hits.first {
            let end = hits.dropFirst().first?.start ?? cell.range(in: clip, step: step)?.upperBound ?? hit.start + 1
            let gate = Int(min(100, max(1, (100 * Double(hit.length) / Double(max(1, end - hit.start))).rounded())))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92))]) {
                SettingField(title: "Gate", value: gate, range: 1...100, unit: "%", standard: 100,
                             commit: { value in
                                 if let command = StepEditing.gate(value, of: cell, in: clip, step: step) {
                                     apply([command], title: "Step Gate", key: "step.gate.\(clip.id).\(hit.id)")
                                 }
                             }, ended: { store.endGesture() })
                SettingField(title: "Velocity", value: hit.velocity, range: Note.velocityRange, standard: 100,
                             commit: { value in
                                 if let command = StepEditing.velocity(value, of: cell, in: clip, step: step) {
                                     apply([command], title: "Step Velocity", key: "step.velocity.\(clip.id).\(hit.id)")
                                 }
                             }, ended: { store.endGesture() })
                SettingField(title: "Pitch", value: cell.pitch, range: Note.pitchRange, standard: cell.pitch,
                             drags: false, commit: { pitch in
                                 guard pitch != cell.pitch else { return }
                                 guard let command = StepEditing.pitch(pitch, of: cell, in: clip, step: step) else {
                                     Theme.Accessibility.announce(Announcement("That step already has a hit at this pitch.", priority: .normal))
                                     return
                                 }
                                 if apply([command], title: "Step Pitch") {
                                     selected = StepEditing.Cell(pitch: pitch, index: cell.index)
                                     audition(pitch, hit.velocity)
                                 }
                             })
                Menu("Hits ×\(hits.count)") {
                    ForEach(1...16, id: \.self) { count in
                        Button("\(count) hits") {
                            if let commands = StepEditing.repeated(cell, count: count, in: clip, step: step) {
                                apply(commands, title: "Repeat Step")
                            }
                        }.disabled(Tick(count) > min(step, clip.length - hit.start + (hit.start % step)))
                    }
                }.accessibilityLabel("Repeat step").accessibilityValue("\(hits.count) hits")
            }
            if !drumKit {
                StepChordControls(clip: clip, cell: cell, step: step, audition: audition)
            }
        } else if cell.range(in: clip, step: step) != nil {
            Button("Add Hit") { toggle(DrumLane(pitch: cell.pitch, name: ""), cell.index) }
        }
    }

    @discardableResult private func apply(_ commands: [Command], title: String, key: String? = nil) -> Bool {
        do { try store.perform(commands, title: title, coalescingKey: key); return true }
        catch {
            Theme.Accessibility.announce(Announcement("The step could not be edited.", priority: .urgent))
            return false
        }
    }

    private func toggle(_ lane: DrumLane, _ index: Int) {
        if let command = StepEditing.toggle(in: clip, pitch: lane.pitch, step: index, step: step) {
            if apply([command], title: "Toggle Step"), case .addNotes(_, let notes) = command, let note = notes.first {
                audition(note.pitch, note.velocity)
            }
        }
    }

    /// Holding an empty step sets an accented hit; holding a hit flips its accent. The VoiceOver
    /// action says the step's new state: an action, unlike the step's own double tap, changes
    /// nothing VoiceOver reads back by itself.
    private func accent(_ lane: DrumLane, _ index: Int, announced: Bool = false) {
        let wasAccented = state(lane, index) == .accent
        let command = StepEditing.toggleAccent(in: clip, pitch: lane.pitch, step: index, step: step)
            ?? StepEditing.toggle(in: clip, pitch: lane.pitch, step: index, step: step,
                                  velocity: StepEditing.accentVelocity)
        guard let command else { return }
        do {
            try store.perform(command)
        } catch {
            return
        }
        guard announced else { return }
        let said = wasAccented ? "Accent removed." : "Accented."
        Theme.Accessibility.announce(Announcement(said, priority: .normal))
    }

    private func clear(_ lane: DrumLane) {
        if let command = StepEditing.clearLane(in: clip, pitch: lane.pitch) { try? store.perform(command) }
    }
}

private struct StepCell: View {
    enum Mark {
        case off, on, accent

        var spoken: String {
            switch self {
            case .off: "Off"
            case .on: "On"
            case .accent: "Accent"
            }
        }
    }

    let state: Mark
    let color: Color
    /// The first step of each beat is drawn a little brighter, for orientation.
    let downbeat: Bool
    let size: CGSize

    var body: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.small)
            .fill(fill)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.small)
                    .strokeBorder(border, lineWidth: state == .accent ? 3 : 1)
            )
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
    }

    private var fill: Color {
        switch state {
        case .off: downbeat ? Theme.Color.surfaceRaised : Theme.Color.surface
        case .on: color.opacity(0.6)
        case .accent: color
        }
    }

    /// An empty step is outlined as a control's boundary (3.6:1, where the hairline was 1.16:1 —
    /// WCAG 1.4.11 asks 3:1, M2); a hit in its track colour; an accent in a thick light edge, so
    /// it differs from a hit by more than brightness (m2).
    private var border: Color {
        switch state {
        case .off: Theme.Color.borderStrong
        case .on: color
        case .accent: Theme.Color.text
        }
    }
}

/// The step the song plays in the grid, as a thin line at its left edge: while the song plays the
/// clip from a placement (`Arranging.position`); nothing otherwise. It moves from step to step and
/// never lights a cell, so it adds no flash. A leaf of its own, so the clock redraws only the line
/// (Law 6).
private struct StepPlayhead: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    let clip: ClipID
    let step: Tick
    let columnWidth: CGFloat
    let height: CGFloat

    var body: some View {
        let playing = engine.isPlaying
        let project = store.project
        ForegroundTimeline(.animation(minimumInterval: 1.0 / 30.0, paused: !playing)) { _ in
            if playing, step > 0, let at = Arranging.position(inClip: clip, of: project, atSongTick: engine.heardTick(in: project)) {
                Rectangle()
                    .fill(Theme.Color.accent)
                    .frame(width: 2, height: height)
                    .offset(x: CGFloat(Int(at) / Int(step)) * columnWidth)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
