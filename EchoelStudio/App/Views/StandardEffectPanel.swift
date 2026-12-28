import AudioToolbox
import EchoelCore
import EchoelEngine
import EchoelHost
import EchoelKernels
import SwiftUI
import UIKit

/// The controls of one of Echoel's standard effects on an insert: every parameter as a value
/// field. They move the effect through the same path as a plugin's own interface, so automation
/// writing and MIDI learn reach them.
struct StandardEffectPanel: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    @Environment(ParameterWriter.self) private var writer
    /// The track the insert sits on, or the master.
    let owner: ParameterAddress.Owner
    let insert: InsertID
    let effect: StandardEffect
    @State private var randomizeError: String?
    /// The narrowest column, as on the Sound page: it grows with the text, so the fields go to one
    /// column at large sizes instead of cutting their words (W18, M10).
    @ScaledMetric(relativeTo: .body) private var columnWidth: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            // The effect's factory presets (Squish's programs); nothing for an effect without any.
            HostedPresetRow(slot: .insert(insert))
            varyButton
            EffectXYPad(insert: insert, effect: effect)
            if effect.supportsEQPeaks {
                InsertPeakView(owner: owner, insert: insert)
            }
            if effect == .compressor || effect == .limiter || effect == .multibandCompressor || effect == .busCompressor
                || effect == .valveCompressor {
                ReductionMeter(slot: .insert(insert))
            }
            if effect == .compressor || effect == .squish, case .track(let track) = owner {
                KeyInputField(track: track, insert: insert)
            }
            if effect == .pitchCorrection || effect == .harmonizer { songKeyButton }
            if effect == .deepmaster || effect == .deepmasterLive {
                Text("Target Link uses a measured output LUFS-I and the gain used in that measurement. Remeasure the same full passage after changes. Live limits sample peaks; the digital version uses true peak.")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
            }
            if effect == .harmonizer, let style = shownParameters.first, style.identifier == "style" {
                HarmonyStyleNote(address: insertAddress(of: style), parameter: style, insert: insert)
            }
            Button {
                guard engine.plugins.store(into: store, only: .insert(insert), title: "Plugin Settings") else { return }
                do {
                    try StandardEffectSettings.randomize(insert, owner: owner, in: store, seed: UInt64.random(in: .min ... .max))
                    randomizeError = nil
                } catch {
                    randomizeError = error.localizedDescription
                }
            } label: { Label("Randomize", systemImage: "dice") }
            .disabled(!engine.plugins.isLoaded(.insert(insert)))
            if let randomizeError { Text(randomizeError).font(Theme.Font.caption) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: columnWidth), spacing: Theme.Space.s)],
                      alignment: .leading, spacing: Theme.Space.s) {
                ForEach(shownParameters, id: \.address) { parameter in
                    let target = insertAddress(of: parameter)
                    if parameter.unit == .choice {
                        EffectChoiceField(address: target, parameter: parameter)
                    } else {
                        EffectParameterField(address: target, parameter: parameter)
                    }
                }
            }
            DisclosureGroup("XY Pad") {
                EffectPadView(owner: owner, insert: insert, effect: effect)
            }
            if !engine.plugins.isLoaded(.insert(insert)) {
                Text("Loading…")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
            }
        }
    }
}

extension StandardEffectPanel {
    /// The effect's parameters in the order the page shows them: their stored order, except that the
    /// harmonizer's Style, stored last (VOX), comes first — it decides what the voices sing.
    var shownParameters: [EffectParameter] {
        let all = EffectKernel.parameters(for: effect)
        if effect == .deepmaster || effect == .deepmasterLive {
            return all.filter { $0.identifier.hasPrefix("linked") } + all.filter { !$0.identifier.hasPrefix("linked") }
        }
        guard effect == .harmonizer, let style = all.first(where: { $0.identifier == "style" }) else { return all }
        return [style] + all.filter { $0.identifier != "style" }
    }

    /// The preset generator: a new sound a random step from this one (`EffectVariation`), one undo
    /// step. Only numbers move; the effect's levels, its solo and listen switches, the song's key,
    /// its choices and its switches stay as they are.
    var varyButton: some View {
        Button("Vary") {
            engine.plugins.vary(effect, in: .insert(insert), into: store)
        }
        .buttonStyle(ToolButtonStyle())
        .disabled(!engine.plugins.isLoaded(.insert(insert)))
        .accessibilityHint("Moves the numbers of this effect's sound a random step. Levels, solos, the key, choices and switches stay.")
    }

    /// Where a parameter of this insert is automated and learned.
    func insertAddress(of parameter: EffectParameter) -> ParameterAddress {
        ParameterAddress(owner, .plugin(PluginParameter(.insert(insert), address: UInt64(parameter.address))))
    }

    /// Sets the correction's key, scale, tone system and concert A to the song's own frame, through
    /// the writer like a hand on each control. The effect keeps its values afterwards: a song whose
    /// key changes later asks for another tap, so a correction never moves under a take by itself.
    var songKeyButton: some View {
        let context = store.project.context
        return Button {
            useSongKey(context)
        } label: {
            Text("Use Song Key · \(context.title)")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.text)
                .frame(maxWidth: .infinity, minHeight: Theme.Size.touch)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.medium).fill(Theme.Color.surface))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.medium)
                    .strokeBorder(Theme.Color.borderStrong, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!engine.plugins.isLoaded(.insert(insert)))
        .accessibilityHint(effect == .harmonizer ? "Follows the song’s key." : "Copies the song’s tuning and key.")
    }

    private func useSongKey(_ context: MusicalContext) {
        let wanted: [String: Float] = [
            "keySource": 0, "key": Float(context.root),
            "scale": Float(Scale.allCases.firstIndex(of: context.scale) ?? 0),
            "tuning": Float(TuningSystem.library.firstIndex { $0.id == context.tuning } ?? 0),
            "reference": Float(context.concertPitch),
        ]
        let moves: [(ParameterAddress, Double)] = EffectKernel.parameters(for: effect).compactMap { parameter in
            guard let value = wanted[parameter.identifier] else { return nil }
            let low = parameter.range.lowerBound, high = parameter.range.upperBound
            let position = high > low ? Swift.min(Swift.max((value - low) / (high - low), 0), 1) : 0
            return (insertAddress(of: parameter), Double(position))
        }
        writer.setGroup(moves, in: .insert(insert), title: "Use Song Key")
    }
}

/// Which track the compressor's detector hears in place of its own sound (`Insert.keyInput`), the
/// Compressor's or Squish's (`EffectKernel.hearsKey`): none, or an instrument track of the song.
/// Shown on instrument and audio tracks, where the engine hands a key. A pick is one undo step;
/// the song is read in this leaf, not in the panel.
struct KeyInputField: View {
    @Environment(ProjectStore.self) private var store
    let track: TrackID
    let insert: InsertID
    var isCarrier = false

    var body: some View {
        let project = store.project
        if let owner = project.track(track), owner.kind == .instrument || owner.kind == .audio {
            let key = owner.inserts.first { $0.id == insert }?.keyInput?.track
            let name = key.flatMap { project.track($0)?.name } ?? "None"
            if isCarrier {
                LabeledContent("Voice", value: owner.name)
                if key == nil {
                    Text("Select an instrument as the carrier. With no carrier assigned, the voice passes through.")
                        .font(Theme.Font.caption)
                }
            }
            Menu {
                Button { pick(nil) } label: {
                    if key == nil { Label("None", systemImage: "checkmark") } else { Text("None") }
                }
                ForEach(project.tracks.filter { $0.kind == .instrument && $0.id != track }, id: \.id) { source in
                    Button { pick(source.id) } label: {
                        if source.id == key { Label(source.name, systemImage: "checkmark") } else { Text(source.name) }
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(isCarrier ? "Synth Carrier" : "Key Input")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .lineLimit(1)
                    Text(name)
                        .font(Theme.Font.value)
                        .foregroundStyle(key == nil ? Theme.Color.textSecondary : Theme.Color.text)
                        .lineLimit(1)
                }
                .padding(Theme.Space.s)
                .frame(maxWidth: .infinity, minHeight: Theme.Size.touch, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.medium).fill(Theme.Color.surface))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.medium)
                    .strokeBorder(Theme.Color.borderStrong, lineWidth: 1))
            }
            .accessibilityLabel(isCarrier ? "Synth Carrier" : "Key Input")
            .accessibilityValue(name)
            .accessibilityHint(isCarrier ? "Uses this instrument to carry the voice." : "The compressor follows this track's level in place of its own.")
        }
    }

    private func pick(_ key: TrackID?) {
        try? store.perform(.setInsertKeyInput(track: track, insert, key: key))
    }
}

/// A named AU choice. The writer captures the pre-edit state, moves the live AU and creates
/// one undo step, or writes the normalized choice to its automation lane during a write pass.
struct VocoderReleaseField: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ParameterWriter.self) private var writer
    let insert: InsertID

    var body: some View {
        let slot = PluginHost.Slot.insert(insert)
        if let address = engine.plugins.parameterAddress(StudioVocoder.releaseAddress, in: slot) {
            Menu {
                ForEach(StudioVocoder.Release.allCases, id: \.rawValue) { value in
                    Button(value.title) {
                        writer.setGroup([(address, Double(value.rawValue) / 2)], in: slot, title: "Vocoder Release")
                    }
                }
            } label: {
                ForegroundTimeline(.periodic(from: .now, by: 1.0 / 15)) { _ in
                    let position = engine.plugins.position(of: address) ?? 0
                    LabeledContent("Articulation Release", value: StudioVocoder.Release(value: Float(position * 2)).title)
                }
            }
            .disabled(!engine.plugins.isLoaded(slot))
            .midiLearnable(address, title: "Vocoder Release")
        }
    }
}

/// The effect's XY pad (`EffectMorph`): four sounds at its corners, the effect's own sound at the
/// bottom left and three variations of it, and a drag blends them. Only numbers move; choices,
/// switches, levels and solos are the ones the effect plays. Letting go, or a drag the system
/// cancels, stores the sound in the song as one undo step. The corners are set up at the first
/// touch from the sound the effect plays then, again by New Corners, and again at a touch after
/// anything else moved the sound (a field, Vary, a preset, Undo, automation), so a touch never
/// takes back an edit. They live on this page, not in the song.
private struct EffectXYPad: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    let insert: InsertID
    let effect: StandardEffect
    @State private var corners: [[Float]]?
    /// The sound the pad set last, or set its corners up from.
    @State private var lastSet: [Float]?
    /// Across and up, each 0 … 1; the bottom left is the effect's own sound.
    @State private var point = CGPoint.zero
    /// Whether this touch moved the sound, so letting go has a step to store.
    @State private var moved = false
    /// A drag under way; the system resets it when the drag ends and when it is cancelled.
    @GestureState private var dragging = false
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 200

    private var slot: PluginHost.Slot { .insert(insert) }
    private var rows: [EffectParameter] { EffectKernel.parameters(for: effect) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            pad
            Button("New Corners") {
                if let playing = engine.plugins.effectValues(effect, in: slot) { setUp(from: playing) }
            }
                .buttonStyle(ToolButtonStyle())
                .accessibilityHint("Sets the XY pad up again from the sound the effect plays now.")
        }
        .disabled(!engine.plugins.isLoaded(slot))
    }

    /// The pad in pieces: one long chain of drawing, gesture and accessibility modifiers in one
    /// expression is more than the compiler type-checks in reasonable time.
    private var pad: some View {
        padLabelled
            .accessibilityAction(named: "Right") { step(x: 0.1, y: 0) }
            .accessibilityAction(named: "Left") { step(x: -0.1, y: 0) }
            .accessibilityAction(named: "Up") { step(x: 0, y: 0.1) }
            .accessibilityAction(named: "Down") { step(x: 0, y: -0.1) }
    }

    private var padLabelled: some View {
        padReader
            .onChange(of: dragging) { _, active in if !active { letGo() } }
            .frame(width: Swift.min(side, 320), height: Swift.min(side, 320))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("XY Pad")
            .accessibilityValue(padValue)
            .accessibilityHint("Blends four sounds: the effect's own at the bottom left and three variations of it.")
    }

    private var padValue: String {
        let across = Int((point.x * 100).rounded())
        let up = Int((point.y * 100).rounded())
        return "\(across) percent across, \(up) percent up"
    }

    private var padReader: some View {
        GeometryReader { geometry in
            padSurface(geometry.size)
        }
    }

    private func padSurface(_ size: CGSize) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: Theme.Radius.medium).fill(Theme.Color.surface)
            RoundedRectangle(cornerRadius: Theme.Radius.medium).strokeBorder(Theme.Color.borderStrong, lineWidth: 1)
            padHandle(size)
        }
        .contentShape(Rectangle())
        .gesture(padDrag(size))
    }

    private func padHandle(_ size: CGSize) -> some View {
        let across: CGFloat = point.x * size.width
        let up: CGFloat = (1 - point.y) * size.height
        return Circle()
            .fill(Theme.Color.text)
            .frame(width: 14, height: 14)
            .position(x: across, y: up)
    }

    private func padDrag(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { drag in
                guard size.width > 0, size.height > 0 else { return }
                let across: CGFloat = drag.location.x / size.width
                let up: CGFloat = 1 - drag.location.y / size.height
                move(to: CGPoint(x: across, y: up))
            }
    }

    /// Moves the point to `target` (across and up, 0 … 1 each, clamped) and plays the sound there.
    /// The first move of a touch sets the corners up again when the effect plays another sound
    /// than the pad set last.
    private func move(to target: CGPoint) {
        guard let playing = engine.plugins.effectValues(effect, in: slot) else { return }
        if corners == nil || (!moved && playing != lastSet) { setUp(from: playing) }
        guard let corners else { return }
        point = CGPoint(x: Swift.min(Swift.max(target.x, 0), 1), y: Swift.min(Swift.max(target.y, 0), 1))
        let sound = EffectMorph.blend(rows, corners: corners, playing: playing, x: Float(point.x), y: Float(point.y))
        engine.plugins.setEffectValues(sound, in: slot)
        lastSet = sound
        moved = true
    }

    /// One VoiceOver step, a tenth of the pad, kept in the song like a drag let go. A step from a
    /// sound the pad did not set starts from the bottom left of new corners around it.
    private func step(x: CGFloat, y: CGFloat) {
        if let playing = engine.plugins.effectValues(effect, in: slot), corners == nil || playing != lastSet {
            setUp(from: playing)
        }
        move(to: CGPoint(x: point.x + x, y: point.y + y))
        letGo()
    }

    /// Stores the sound in the song as one undo step, once per touch that moved it.
    private func letGo() {
        guard moved else { return }
        moved = false
        engine.plugins.store(into: store, only: slot, title: "XY Pad")
    }

    /// New corners from `sound`, the one the effect plays now, with the point back at the bottom
    /// left.
    private func setUp(from sound: [Float]) {
        corners = EffectMorph.corners(rows, sound: sound, seed: UInt64.random(in: .min ... .max))
        lastSet = sound
        point = .zero
    }
}

/// The compressor's gain reduction, read in its own leaf so the panel above it stays still.
private struct ReductionMeter: View {
    @Environment(AudioEngine.self) private var engine
    let slot: PluginHost.Slot
    @ScaledMetric(relativeTo: .caption) private var readoutWidth: CGFloat = 64

    var body: some View {
        ForegroundTimeline(.periodic(from: .now, by: 1.0 / 15)) { _ in
            let reduction = engine.plugins.standardEffect(slot)?.gainReduction ?? 0
            HStack(spacing: Theme.Space.s) {
                Text("Reduction")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                GeometryReader { geometry in
                    ZStack(alignment: .trailing) {
                        Rectangle().fill(Theme.Color.surfaceRaised)
                        Rectangle().fill(Theme.Color.accent)
                            .frame(width: geometry.size.width * CGFloat(min(-reduction, 24) / 24))
                    }
                }
                .frame(height: 6)
                Text(NumberText.string(Double(reduction), decimals: 1, unit: "dB"))
                    .font(Theme.Font.caption.monospacedDigit())
                    .foregroundStyle(Theme.Color.text)
                    // Wide enough for "-24,0 dB" at any text size: a scaled minimum, not a fixed width.
                    .frame(minWidth: readoutWidth, alignment: .trailing)
                    .fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Gain Reduction")
            .accessibilityValue(NumberText.string(Double(reduction), decimals: 1, unit: "decibels"))
        }
    }
}

/// The harmonizer's chosen style in a sentence, the key it sings in, and that the three voices
/// belong to Free. The style lives in the unit, not the song: read in this leaf, so the panel above
/// it stays still (Law 6). The key is the song's own (Song Settings).
private struct HarmonyStyleNote: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    let address: ParameterAddress
    let parameter: EffectParameter
    let insert: InsertID

    var body: some View {
        ForegroundTimeline(.periodic(from: .now, by: 1.0 / 15)) { _ in
            let low = parameter.range.lowerBound, high = parameter.range.upperBound
            let value = engine.plugins.position(of: address).map { low + Float($0) * (high - low) } ?? parameter.defaultValue
            Text(sentences(for: HarmonyStyle(index: value), in: store.project.context))
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func sentences(for style: HarmonyStyle, in context: MusicalContext) -> String {
        var text = style.summary
        let source = ParameterAddress(address.owner, .plugin(PluginParameter(.insert(insert), address: 6)))
        if style.followsKey, (engine.plugins.position(of: source) ?? 0) < 0.5 {
            if context.scale == .chromatic, MusicalContext.rootNames.indices.contains(context.root) {
                text += " The song sets no scale, so the voices sing in \(MusicalContext.rootNames[context.root]) Major."
            } else {
                text += " The voices sing in the song's key, \(context.title)."
            }
        }
        if style != .free { text += " Voice 1 to 3 play in Free." }
        return text
    }
}

/// A parameter whose values have names (a harmony interval, a scale): a menu of the names, never
/// a number. The menu stays still; only its label reads the unit, in its own leaf, so automation
/// moving the value cannot close the menu while it is open (Law 6).
private struct EffectChoiceField: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ParameterWriter.self) private var writer
    let address: ParameterAddress
    let parameter: EffectParameter
    /// Counts this field's picks, so the menu is built again with the choice just made checked.
    @State private var picks = 0

    var body: some View {
        // The choice is read from the unit when the menu is built, never watched (Law 6): it carries
        // the check mark every other menu of the studio shows (W18, m12).
        let chosen = currentChoice(after: picks)
        Menu {
            if parameter.choices == Scale.allCases.map(\.title) {
                // The pitch corrector's scales, on the shelves the Song menu shows them on.
                ForEach(Scale.Shelf.allCases, id: \.self) { shelf in
                    Section(shelf.title) {
                        ForEach(shelf.scales, id: \.self) { scale in
                            choiceButton(Scale.allCases.firstIndex(of: scale) ?? 0, chosen: chosen)
                        }
                    }
                }
            } else {
                ForEach(parameter.choices.indices, id: \.self) { index in
                    choiceButton(index, chosen: chosen)
                }
            }
        } label: {
            EffectChoiceLabel(address: address, parameter: parameter)
        }
        .accessibilityLabel(parameter.title)
        .midiLearnable(address, title: parameter.title)
    }

    /// One name of the menu, checked when it is the unit's choice.
    private func choiceButton(_ index: Int, chosen: String?) -> some View {
        Button { pick(index) } label: {
            if parameter.choices[index] == chosen {
                Label(parameter.choices[index], systemImage: "checkmark")
            } else {
                Text(parameter.choices[index])
            }
        }
    }

    /// The unit's choice now, or nil before it loads. `picks` only ties the read to the last pick.
    private func currentChoice(after picks: Int) -> String? {
        guard picks >= 0, let position = engine.plugins.position(of: address) else { return nil }
        let low = parameter.range.lowerBound, high = parameter.range.upperBound
        return parameter.choice(at: low + Float(position) * (high - low))
    }

    private func pick(_ index: Int) {
        let last = Swift.max(parameter.choices.count - 1, 1)
        writer.setUnit(address, normalized: Double(index) / Double(last), title: parameter.title)
        picks &+= 1
    }
}

/// The current choice, read from the unit in this leaf.
private struct EffectChoiceLabel: View {
    @Environment(AudioEngine.self) private var engine
    let address: ParameterAddress
    let parameter: EffectParameter

    var body: some View {
        ForegroundTimeline(.periodic(from: .now, by: 1.0 / 15)) { _ in
            let low = parameter.range.lowerBound, high = parameter.range.upperBound
            let position = engine.plugins.position(of: address)
            let value = position.map { low + Float($0) * (high - low) } ?? parameter.defaultValue
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(parameter.title)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .lineLimit(1)
                Text(parameter.choice(at: value) ?? "")
                    .font(Theme.Font.value)
                    .foregroundStyle(position == nil ? Theme.Color.textSecondary : Theme.Color.text)
                    .lineLimit(1)
            }
            .padding(Theme.Space.s)
            .frame(maxWidth: .infinity, minHeight: Theme.Size.touch, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.medium).fill(Theme.Color.surface))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.medium)
                .strokeBorder(Theme.Color.borderStrong, lineWidth: 1))
            .accessibilityValue(parameter.choice(at: value) ?? "")
        }
    }
}

/// One effect parameter, as the value field (`ParameterField`): label, value, a bar. Drag sideways
/// for fine steps, double-tap for the default, tap to type on the number pad,
/// tap a switch to flip it. Frequencies move on a logarithmic scale, as an ear hears them; the
/// song still stores the position along the parameter's own travel.
private struct EffectParameterField: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    @Environment(ParameterWriter.self) private var writer
    @Environment(NumberPadController.self) private var pad: NumberPadController?
    /// How times and slow rates read on this device (`TimeReading`), note values by default.
    @AppStorage(TimeReadingSetting.key) private var timeReading = TimeReading.standard.rawValue
    let address: ParameterAddress
    let parameter: EffectParameter
    /// The drag in progress: the place on the control it has reached and the translation last read.
    @State private var drag: (place: Double, translation: CGFloat)?

    private static let travel: CGFloat = 240

    var body: some View {
        // The value lives in the unit, not the song: read it in this leaf, often enough to follow
        // automation, MIDI and the plugin itself.
        ForegroundTimeline(.periodic(from: .now, by: 1.0 / 15)) { _ in
            field(position: engine.plugins.position(of: address))
        }
    }

    /// The unit's own value: a Float, read within its precision (`FloatReading`), so 0,6 Hz reads
    /// 0,6 and −6 dB reads −6 — not the binary residue a Float leaves in a Double, nor the last-place
    /// steps the position path adds (2026-11-27, exact values). nil while the unit is not loaded.
    private func unitValue() -> Double? {
        guard let plugin = address.key.pluginParameter, case .insert(let insert) = plugin.unit,
              let unit = engine.plugins.standardEffect(.insert(insert)),
              let found = unit.parameterTree?.parameter(withAddress: plugin.address) else { return nil }
        return FloatReading.value(found.value)
    }

    /// Where a moved value lands: on the grid the field reads, in the effect's own unit — four
    /// significant digits for a time or a frequency, a tenth of a decibel, a hundredth of a ratio or
    /// an amount — before it becomes a position. The range's ends stay where they are.
    private func snapped(_ value: Double) -> Double {
        guard value.isFinite, value > low, value < high else { return value }
        // A delay's time and a modulation rate keep time with the song: on note values while times
        // read as note values.
        if parameter.isRhythmic, TimeReadingSetting.reading(timeReading) == .noteValue, let unit = rhythmUnit,
           let note = ParameterText.nearestNote(to: value, unit: unit, range: low...high, bpm: store.project.tempo) {
            return note
        }
        let grid: Double
        switch parameter.unit {
        case .hertz, .seconds: grid = ParameterDescriptor.significant(value, digits: ParameterDescriptor.movedDigits)
        case .decibels: grid = (value * 10).rounded() / 10
        case .ratio, .amount: grid = (value * 100).rounded() / 100
        case .boolean, .choice: grid = value
        }
        return Swift.min(Swift.max(grid, low), high)
    }

    @ViewBuilder private func field(position: Double?) -> some View {
        let shown = unitValue() ?? value(at: position ?? self.position(of: parameter.defaultValue))
        let place = curve(of: shown)
        let engaged = drag != nil || pad?.request?.owner == owner
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(parameter.title)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                Text(text(shown))
                    .font(Theme.Font.value)
                    .foregroundStyle(position == nil ? Theme.Color.textSecondary : (engaged ? Theme.Color.accent : Theme.Color.text))
                    .lineLimit(1)
                if let others = rhythm(of: shown)?.others, !others.isEmpty {
                    Text(others.joined(separator: " · "))
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Theme.Color.surfaceRaised)
                    Rectangle().fill(Theme.Color.accent).frame(width: geometry.size.width * CGFloat(place))
                }
            }
            .frame(height: 3)
            .accessibilityHidden(true)
        }
        .padding(Theme.Space.s)
        .frame(maxWidth: .infinity, minHeight: Theme.Size.touch, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.medium).fill(Theme.Color.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.medium)
            .strokeBorder(engaged ? Theme.Color.accent : Theme.Color.borderStrong, lineWidth: 1))
        .animation(Theme.Motion.quick, value: engaged)
        .contentShape(Rectangle())
        .parameterScrub(enabled: parameter.unit != .boolean, changed: { translation, speed in
            if drag == nil { writer.holdUnit(of: address) }
            let reached = drag ?? (place: place, translation: 0)
            let moved = translation - reached.translation
            let scale = DragPrecision.scale(speed: Double(speed))
            let next = Swift.min(Swift.max(reached.place + Double(moved / Self.travel) * scale, 0), 1)
            drag = (place: next, translation: translation)
            writer.set(address, normalized: self.position(of: self.snapped(self.value(atCurve: next))), gesture: true)
        }, ended: { _ in
            let moved = drag != nil
            drag = nil
            writer.endGesture()
            if moved { writer.keepUnit(of: address, title: parameter.title) }
        })
        .onTapGesture(count: 2) { reset() }
        .onTapGesture { tapped(shown) }
        .sensoryFeedback(.selection, trigger: shown) { old, new in
            drag != nil && DragPrecision.reachesDetent(from: old, to: new, standard: Double(parameter.defaultValue),
                                                       range: low...high)
        }
        .accessibilityElement()
        .accessibilityLabel(parameter.title)
        .accessibilityValue(spoken(shown))
        .accessibilityAddTraits(isSwitch ? .isToggle : [])
        .accessibilityAdjustableAction { direction in
            adjust(shown, increment: direction == .increment)
        }
        // VoiceOver's double-tap is the tap's own action — type the value, flip a switch — never the
        // touch double-tap that resets it (W18, the double-tap trap). A switch has nothing to type:
        // it is a toggle, without the "Type a Value" that did nothing (m11).
        .accessibilityAction { tapped(shown) }
        .accessibilityActions {
            if !isSwitch {
                Button("Type a Value") { openPad(shown) }
                Button("Reset") { reset() }
            }
        }
        .midiLearnable(address, title: parameter.title) { timeMenu(shown) }
    }

    /// Advance exactly one note even where a small movement would snap back to the same one.
    private func adjust(_ shown: Double, increment: Bool) {
        if parameter.isRhythmic, TimeReadingSetting.reading(timeReading) == .noteValue, let unit = rhythmUnit,
           let next = ParameterText.noteStep(from: shown, increment: increment, unit: unit, range: low...high,
                                             bpm: store.project.tempo, floatBacked: true) {
            if next != shown { put(at: position(of: next)) }
            return
        }
        let step = isSwitch ? 1.0 : 0.02
        let moved = Swift.min(Swift.max(curve(of: shown) + (increment ? step : -step), 0), 1)
        put(at: position(of: snapped(value(atCurve: moved))))
    }

    /// One value set at once: one undo step.
    private func put(at position: Double) {
        writer.setUnit(address, normalized: position, title: parameter.title)
    }

    /// The long-press choices of a time or a slow rate: how such values read, a note value to set,
    /// and the exact value to copy. Nothing for any other parameter.
    @ViewBuilder private func timeMenu(_ shown: Double) -> some View {
        if let unit = rhythmUnit, let reading = rhythm(of: shown) {
            Section(([reading.mainFull] + reading.othersFull).joined(separator: " = ")) {
                Button("Copy \(reading.mainFull)", systemImage: "doc.on.doc") { UIPasteboard.general.string = reading.mainFull }
                ForEach(reading.othersFull, id: \.self) { (form: String) in
                    Button("Copy \(form)", systemImage: "doc.on.doc") { UIPasteboard.general.string = form }
                }
            }
            Section {
                TimeReadingMenu(unit: unit, range: low...high, bpm: store.project.tempo) { chosen in
                    put(at: position(of: chosen))
                }
            }
        }
    }

    /// The parameter's unit as a rhythm reads it; nil for anything that is no time or rate.
    private var rhythmUnit: ParameterUnit? {
        switch parameter.unit {
        case .seconds: .seconds
        case .hertz: .hertz
        default: nil
        }
    }

    /// The value as a rhythm in the chosen reading; nil for a pitch, a level or a switch.
    private func rhythm(of value: Double) -> ParameterText.RhythmText? {
        guard let unit = rhythmUnit else { return nil }
        return ParameterText.rhythm(value, unit: unit, bpm: store.project.tempo,
                                    reading: TimeReadingSetting.reading(timeReading), marks: ParameterFormat.marks)
    }

    /// What VoiceOver reads: a rhythm in all its forms, anything else as the field shows it.
    private func spoken(_ value: Double) -> String {
        guard let reading = rhythm(of: value) else { return text(value) }
        return ([reading.mainSpoken] + reading.othersSpoken).joined(separator: ", ")
    }

    private var owner: String { "\(address)" }

    private var isSwitch: Bool { parameter.unit == .boolean }

    /// A tap: a switch flips, any other value opens the number pad.
    private func tapped(_ shown: Double) {
        guard isSwitch else { openPad(shown); return }
        put(at: shown >= 0.5 ? 0 : 1)
    }

    /// Back to the effect's default, one undo step.
    private func reset() {
        put(at: position(of: parameter.defaultValue))
    }

    /// How the number pad reads this parameter: a time in ms, a frequency in Hz; a switch is not
    /// typed.
    private var entryFormat: NumberEntryFormat? {
        switch parameter.unit {
        case .hertz: NumberEntryFormat(scale: 1, decimals: high <= 1_000 ? 1 : 0, unit: "Hz")
        case .seconds: NumberEntryFormat(scale: 1_000, decimals: (high - low) * 1_000 < 100 ? 1 : 0, unit: "ms")
        case .decibels: NumberEntryFormat(scale: 1, decimals: 1, unit: "dB")
        case .ratio: NumberEntryFormat(scale: 1, decimals: parameter.identifier == "ratio" ? 1 : 2,
                                       unit: parameter.identifier == "ratio" ? ": 1" : "")
        case .amount: NumberEntryFormat(scale: 1, decimals: 2, unit: parameter.isLoudnessValue ? "LUFS" : "")
        case .boolean, .choice: nil
        }
    }

    private func openPad(_ shown: Double) {
        guard let pad, let format = entryFormat else { return }
        let lower = low, upper = high
        pad.open(NumberPadRequest(owner: owner, title: parameter.title, format: format, range: lower...upper,
                                  value: shown, standard: Double(parameter.defaultValue)) { typed in
            let position = upper > lower ? Swift.min(Swift.max((typed - lower) / (upper - lower), 0), 1) : 0
            put(at: position)
        })
    }

    private var low: Double { Double(parameter.range.lowerBound) }
    private var high: Double { Double(parameter.range.upperBound) }
    private var logarithmic: Bool { parameter.unit == .hertz && low > 0 }

    /// The value at a position (0…1) along the parameter's linear travel.
    private func value(at position: Double) -> Double { low + position * (high - low) }

    private func position(of value: Float) -> Double { position(of: Double(value)) }

    private func position(of value: Double) -> Double {
        high > low ? Swift.min(Swift.max((value - low) / (high - low), 0), 1) : 0
    }

    /// Where the value sits on the control: logarithmic for frequencies, linear otherwise.
    private func curve(of value: Double) -> Double {
        guard logarithmic else { return position(of: value) }
        return Swift.min(Swift.max(Foundation.log(Swift.max(value, low) / low) / Foundation.log(high / low), 0), 1)
    }

    private func value(atCurve curve: Double) -> Double {
        logarithmic ? low * Foundation.pow(high / low, curve) : value(at: curve)
    }

    private func text(_ value: Double) -> String {
        switch parameter.unit {
        case .hertz: rhythm(of: value)?.main ?? ParameterFormat.text(value, unit: .hertz)
        case .seconds: rhythm(of: value)?.main ?? ParameterFormat.text(value, unit: .seconds)
        // Exact (2026-11-27), like every value field: what the song holds, every digit of it.
        case .decibels: (value > 0 ? "+" : "") + ParameterFormat.text(value, unit: .decibel)
        case .ratio: ParameterFormat.text(value, unit: .amount) + (parameter.identifier == "ratio" ? " : 1" : "")
        case .amount: ParameterFormat.text(value, unit: .amount) + (parameter.isLoudnessValue ? " LUFS" : "")
        case .boolean: value >= 0.5 ? "On" : "Off"
        case .choice: parameter.choice(at: Float(value)) ?? ""
        }
    }
}

/// The task lives only while the panel is visible and the musician opts in.
/// The render owner expires the request by itself if the display goes away.
private struct InsertPeakView: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    let owner: ParameterAddress.Owner
    let insert: InsertID
    @State private var enabled = false
    @State private var reading: EQPeakReading?

    private var active: Bool {
        guard enabled, scenePhase == .active else { return false }
        let chain: [Insert]?
        switch owner {
        case .master: chain = store.project.masterInserts
        case .track(let id): chain = store.project.track(id)?.inserts
        case .project: chain = nil
        }
        return chain?.first { $0.id == insert }?.isBypassed == false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Toggle("Measure insert peaks", isOn: $enabled)
                .accessibilityHint("Compares stereo sample peaks before and after the entire insert.")
            if enabled {
                if active, let reading {
                    ValueRow("Input", value: number(reading.inputDBFS, "dBFS"))
                    ValueRow("Output", value: number(reading.outputDBFS, "dBFS"))
                    ValueRow("Peak change", value: number(reading.deltaDB, "dB"))
                    ValueRow("Output headroom", value: number(reading.headroomDB, "dB"))
                    NoteText("Sample peaks across the entire insert. Check true peak in Mix Analysis or on export.")
                } else {
                    NoteText("Waiting for audio through this insert.")
                }
            }
        }
        .task(id: active ? insert : nil) {
            reading = nil
            guard active else { return }
            var last: ObjectIdentifier?
            while !Task.isCancelled {
                if let unit = engine.plugins.standardEffect(.insert(insert)), !unit.shouldBypassEffect {
                    let id = ObjectIdentifier(unit)
                    reading = unit.readEQPeaks(restarting: id != last)
                    last = id
                } else {
                    reading = nil
                    last = nil
                }
                do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
            }
        }
    }

    private func number(_ level: Double?, _ unit: String) -> String {
        level.map { String(format: "%.2f %@", $0, unit) } ?? "—"
    }
}
