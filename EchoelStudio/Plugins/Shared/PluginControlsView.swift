import AudioToolbox
import EchoelCore
import EchoelDSP
import EchoelHost
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// A plugin's controls, mirrored from its parameter tree: the host's automation moves them,
/// and moving them writes the tree. Shared by every Echoel extension.
@MainActor
@Observable
final class PluginControlsModel {
    private(set) var values: [AUParameterAddress: AUValue] = [:]
    let parameters: [AUParameter]
    let title: String
    /// False while the purchase is unknown; `unlock()` when the license check finds it.
    private(set) var isUnlocked: Bool
    let help: String?
    /// For a sampler: what it plays, and the last problem loading one.
    private(set) var sampleName: String?
    private(set) var sampleMessage: String?
    private(set) var loadingRequest: UInt64?
    var acceptsSamples: Bool { sampleSlot != nil && installSample != nil }
    @ObservationIgnored private let sampleSlot: InstrumentAudioUnit.SampleSlot?
    @ObservationIgnored private let installSample: ((SampleBuffer?, String, UInt64) -> Bool)?
    @ObservationIgnored private var token: AUParameterObserverToken?
    @ObservationIgnored private let tree: AUParameterTree

    init(tree: AUParameterTree, title: String, isUnlocked: Bool, help: String? = nil, sampleName: String? = nil,
         sampleSlot: InstrumentAudioUnit.SampleSlot? = nil,
         installSample: ((SampleBuffer?, String, UInt64) -> Bool)? = nil) {
        self.sampleName = sampleName
        self.sampleSlot = sampleSlot
        self.installSample = installSample
        self.tree = tree
        self.title = title
        parameters = tree.allParameters
        self.isUnlocked = isUnlocked
        self.help = help
        for parameter in parameters { values[parameter.address] = parameter.value }
        token = tree.token(byAddingParameterObserver: { @Sendable [weak self] address, value in
            Task { @MainActor in self?.values[address] = value }
        })
    }

    /// Reads the file off the main thread, then hands it to the unit.
    func loadSample(from url: URL, maximumSeconds: Double, maximumFrames: Int) async {
        guard let installSample, let sampleSlot, !Task.isCancelled else { return }
        let request = sampleSlot.reserve()
        loadingRequest = request
        sampleMessage = nil
        defer { if loadingRequest == request { loadingRequest = nil } }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        // Decoded straight into the sample's own memory, as the app imports: an array on the way
        // held the file twice more beside the sample still playing, in an extension whose memory
        // limit is what the frame cap is for (fourth night review, critic).
        let result = await Task.detached { () throws -> SampleBuffer in
            let reader = try SampleFile.Reader(url, maximumSeconds: maximumSeconds, maximumFrames: maximumFrames)
            guard let buffer = try SampleBuffer(capacity: reader.frameCount, sampleRate: reader.sampleRate,
                                                fill: { try reader.read(into: $0) }) else { throw SampleFile.ReadError.empty }
            return buffer
        }.result
        guard !Task.isCancelled, sampleSlot.isCurrent(request) else { return }
        let name = String(url.deletingPathExtension().lastPathComponent.prefix(60))
        do {
            guard installSample(try result.get(), name, request) else { return }
            sampleName = name
            sampleMessage = nil
        } catch SampleFile.ReadError.tooLong(let seconds) {
            sampleMessage = "This file is longer than \(NumberText.string(seconds, decimals: 0, unit: "s")). Choose a shorter file or trim it first."
        } catch SampleFile.ReadError.empty {
            sampleMessage = "This file holds no audio. Choose a file with sound in it."
        } catch is SampleBuffer.OutOfMemory {
            sampleMessage = "There is not enough free memory to load this file. Close other apps or choose a shorter file."
        } catch {
            sampleMessage = "Echoelmusic cannot read this file. Choose a WAV, AIFF, CAF, MP3 or M4A file."
        }
    }

    /// The purchase was found after the controls appeared: the demo text goes.
    func unlock() {
        isUnlocked = true
    }

    func clearSample() {
        guard let sampleSlot, let installSample else { return }
        let request = sampleSlot.reserve()
        loadingRequest = nil
        guard installSample(nil, "", request) else { return }
        sampleName = nil
        sampleMessage = nil
    }

    /// The unit's sample changed outside this window (a host restored its session or loaded a
    /// preset): name what plays now.
    func showSample(_ name: String?, notLoaded: Bool = false) {
        sampleName = name
        sampleMessage = notLoaded
            ? "Not loaded: there was not enough free memory. The host keeps it in its session; Clear removes it."
            : nil
    }

    func set(_ parameter: AUParameter, _ value: AUValue) {
        values[parameter.address] = value
        parameter.setValue(value, originator: token)
    }
}

struct PluginControlsView: View {
    let model: PluginControlsModel
    /// The longest sample the controls offer to load, in seconds and in frames (the frames bound
    /// the memory at a high sample rate).
    var maximumSampleSeconds: Double
    var maximumSampleFrames: Int
    @State private var importing = false
    /// The narrowest a number's field gets (the Studio's own measure, `SoundPanel`): a phone-wide
    /// host window then shows two fields side by side instead of one.
    @ScaledMetric(relativeTo: .body) private var columnWidth: CGFloat = 150

    /// Under this height the window is a host's strip on a phone — about 250 points in the host
    /// recording of build 10068 (2026-11-10). The host's own bar names the unit there, so the
    /// title goes and the margins tighten, and the room is the controls'.
    private static let compactHeight: CGFloat = 340

    /// A parameter's named values, when it has any.
    private static func choiceNames(of parameter: AUParameter) -> [String]? {
        guard let names = parameter.valueStrings, !names.isEmpty else { return nil }
        return names
    }

    /// A choice's place among `count` names, whatever its value is: inside the list, 0 for a value
    /// that is not a number.
    static func index(of value: AUValue, count: Int) -> Int {
        guard value.isFinite, count > 0 else { return 0 }
        return Int(Swift.min(Swift.max(value.rounded(), 0), AUValue(count - 1)))
    }

    /// The rows on screen, in the order a hand reaches for them: the engine first (it decides
    /// which rows there are), then the other named choices, the switches, the numbers — all in ONE
    /// grid. As full rows above the numbers, the synth's five choices (each a caption over a
    /// 44-point control) stood between the top of a phone-high window and its first number.
    /// A row only one engine plays (the texture's rule, density, rate and seed, the DDSP profile)
    /// shows while that engine is chosen, as on the Studio's Sound page; a host still reaches it
    /// by its address.
    private var chosenEngine: Int? {
        let engine = model.parameters.first { $0.identifier == Self.engineIdentifier }
        return engine.map { found in
            Self.index(of: model.values[found.address] ?? found.value, count: Self.choiceNames(of: found)?.count ?? 0)
        }
    }

    private var rows: [AUParameter] {
        let chosen = chosenEngine
        let shown = model.parameters.filter { parameter in
            guard let chosen else { return true }
            if parameter.identifier == Self.xIdentifier || parameter.identifier == Self.yIdentifier ||
                parameter.identifier == Self.detailIdentifier {
                return chosen == SynthParameter.acousticEngineIndex
            }
            if parameter.identifier == Self.waveIdentifier && chosen == SynthParameter.acousticEngineIndex { return false }
            if Self.textureIdentifiers.contains(parameter.identifier) { return chosen == SynthParameter.textureEngineIndex }
            if parameter.identifier == Self.profileIdentifier { return chosen == SynthParameter.ddspEngineIndex }
            return true
        }
        let engines = shown.filter { $0.identifier == Self.engineIdentifier }
        let choices = shown.filter { $0.identifier != Self.engineIdentifier && Self.choiceNames(of: $0) != nil }
        let switches = shown.filter { Self.choiceNames(of: $0) == nil && $0.unit == .boolean }
        let numbers = shown.filter { Self.choiceNames(of: $0) == nil && $0.unit != .boolean }
        return engines + choices + switches + numbers
    }

    /// Wide ranges (cutoff, times) move by ratio, so the low end is as reachable as the high.
    private static func isExponential(_ parameter: AUParameter) -> Bool {
        parameter.minValue > 0 && parameter.maxValue / parameter.minValue >= 100
    }

    static func position(of value: AUValue, in parameter: AUParameter) -> AUValue {
        let lo = parameter.minValue, hi = parameter.maxValue
        guard hi > lo else { return 0 }
        let v = Swift.min(Swift.max(value, lo), hi)
        return isExponential(parameter) ? logf(v / lo) / logf(hi / lo) : (v - lo) / (hi - lo)
    }

    /// A value as the Studio writes it (`NumberText`, the same file): "1.20 kHz", "250 ms",
    /// "-6.0 dB", "C4" for the sampler's root key, a whole number where the range is whole.
    static func text(_ value: AUValue, of parameter: AUParameter) -> String {
        let v = Double(value)
        switch parameter.unit {
        case .hertz:
            return v >= 1_000 ? NumberText.string(v / 1_000, decimals: 2, unit: "kHz") : NumberText.string(v, decimals: 0, unit: "Hz")
        case .seconds:
            return v >= 1 ? NumberText.string(v, decimals: 2, unit: "s") : NumberText.string(v * 1_000, decimals: 0, unit: "ms")
        case .milliseconds:
            return NumberText.string(v, decimals: 0, unit: "ms")
        case .decibels:
            return NumberText.string(v, decimals: 1, unit: "dB")
        case .BPM:
            return NumberText.string(v, decimals: 1, unit: "BPM")
        case .octaves:
            return NumberText.string(v, decimals: 1, unit: "oct")
        case .ratio:
            return NumberText.string(v, decimals: 1) + ":1"
        case .percent:
            // Percent takes no space (the Studio's rule, conductor 2026-10-31).
            return NumberText.string(v, decimals: 0) + "%"
        default:
            if parameter.identifier == Self.rootKeyIdentifier { return NoteEditing.name(of: Int(v.rounded())) }
            let whole = parameter.minValue.rounded() == parameter.minValue && parameter.maxValue.rounded() == parameter.maxValue
                && parameter.maxValue - parameter.minValue >= 2
            return whole ? NumberText.string(v.rounded(), decimals: 0) : NumberText.string(v, decimals: 2)
        }
    }

    /// A Core row's identifier in the tree (`InstrumentKernelParameter`: the key with "_" for ".").
    /// On no actor: the constants below are made from it.
    nonisolated private static func identifier(_ row: SynthParameter) -> String {
        row.key.rawValue.replacingOccurrences(of: ".", with: "_")
    }

    /// The sampler's root key, and the synth's rows that decide what shows (`rows`).
    private static let rootKeyIdentifier = PluginControlsView.identifier(SynthParameter.samplerRoot)
    private static let engineIdentifier = PluginControlsView.identifier(SynthParameter.engine)
    private static let xIdentifier = PluginControlsView.identifier(SynthParameter.morphX)
    private static let yIdentifier = PluginControlsView.identifier(SynthParameter.morphY)
    private static let detailIdentifier = PluginControlsView.identifier(SynthParameter.acousticDetail)
    private static let waveIdentifier = PluginControlsView.identifier(SynthParameter.waveform)
    private static let profileIdentifier = PluginControlsView.identifier(SynthParameter.ddspProfile)
    private static let textureIdentifiers = Set(SynthParameter.textureRows.map { PluginControlsView.identifier($0) })

    static func value(at position: AUValue, in parameter: AUParameter) -> AUValue {
        let lo = parameter.minValue, hi = parameter.maxValue
        let p = Swift.min(Swift.max(position, 0), 1)
        return isExponential(parameter) ? lo * powf(hi / lo, p) : lo + p * (hi - lo)
    }

    var body: some View {
        GeometryReader { window in
            let compact = window.size.height < Self.compactHeight
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? EchoelBrand.Space.s : EchoelBrand.Space.m) {
                    if !compact { title }
                    if !model.isUnlocked {
                        note("Demo: two seconds of silence every 30 seconds. \(PluginUnlock.name) in the Echoelmusic app unlocks \(model.title); reload it here after buying.")
                    }
                    if let x = model.parameters.first(where: { $0.identifier == "loop_x" }),
                       let y = model.parameters.first(where: { $0.identifier == "loop_y" }) {
                        LoopmakerWorldPad(model: model, x: x, y: y)
                    }
                    if chosenEngine == SynthParameter.acousticEngineIndex,
                       let x = model.parameters.first(where: { $0.identifier == Self.xIdentifier }),
                       let y = model.parameters.first(where: { $0.identifier == Self.yIdentifier }) {
                        LoopmakerWorldPad(model: model, x: x, y: y, acoustic: true)
                    }
                    if model.acceptsSamples { sampleRow }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: columnWidth), spacing: EchoelBrand.Space.s)],
                              alignment: .leading, spacing: EchoelBrand.Space.s) {
                        ForEach(rows, id: \.address) { parameter in
                            row(parameter)
                        }
                    }
                    if let help = model.help { note(help) }
                }
                .padding(compact ? EchoelBrand.Space.s : EchoelBrand.Space.l)
            }
        }
        .background(EchoelBrand.Color.background)
        .tint(EchoelBrand.Color.accent)
        .preferredColorScheme(.dark)
    }

    private var title: some View {
        Text(model.title)
            .font(EchoelBrand.Font.title)
            .foregroundStyle(EchoelBrand.Color.text)
            .accessibilityAddTraits(.isHeader)
    }

    /// A sentence beside the controls: the demo's, or the unit's one line of help.
    private func note(_ sentence: String) -> some View {
        Text(sentence)
            .font(EchoelBrand.Font.caption)
            .foregroundStyle(EchoelBrand.Color.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var sampleRow: some View {
        VStack(alignment: .leading, spacing: EchoelBrand.Space.xs) {
            HStack(spacing: EchoelBrand.Space.s) {
                Text(model.loadingRequest != nil ? "Loading…" : (model.sampleName ?? "No Sample"))
                    .font(EchoelBrand.Font.label)
                    .foregroundStyle(model.sampleName == nil ? EchoelBrand.Color.textSecondary : EchoelBrand.Color.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if model.sampleName != nil || model.loadingRequest != nil {
                    Button("Clear") { model.clearSample() }
                        .buttonStyle(PluginButtonStyle())
                        .accessibilityLabel("Clear Sample")
                }
                Button("Load Sample…") { importing = true }
                    .buttonStyle(PluginButtonStyle())
            }
            if let message = model.sampleMessage {
                Text(message)
                    .font(EchoelBrand.Font.caption)
                    .foregroundStyle(EchoelBrand.Color.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
            guard case .success(let url) = result else { return }
            Task { await model.loadSample(from: url, maximumSeconds: maximumSampleSeconds, maximumFrames: maximumSampleFrames) }
        }
    }

    @ViewBuilder private func row(_ parameter: AUParameter) -> some View {
        let value = model.values[parameter.address] ?? parameter.value
        if let names = Self.choiceNames(of: parameter) {
            PluginChoiceField(parameter: parameter, names: names, value: value) { model.set(parameter, $0) }
        } else if parameter.unit == .boolean {
            // The Studio's switch (`EchoelToggle.swift`, shared), not the system's green pill.
            Toggle(parameter.displayName, isOn: Binding(get: { value >= 0.5 }, set: { model.set(parameter, $0 ? 1 : 0) }))
                .toggleStyle(EchoelToggleStyle())
        } else {
            PluginValueField(parameter: parameter, value: value) { model.set(parameter, $0) }
        }
    }
}

/// Echoel's value field in the plugin window, drawn as the Studio's `ParameterField`: the name
/// above, the number below, a thin bar for where it sits in its range, a strong boundary that turns
/// green while a finger holds it. Drag sideways — slowly for fine steps, quickly to cover the
/// range (`DragPrecision`, the Studio's own rule). It writes the parameter tree, never a song.
/// Typing a value stays in the Studio: its number pad writes through the song's store, which a
/// plugin in a foreign host does not have.
private struct PluginValueField: View {
    let parameter: AUParameter
    let value: AUValue
    let set: (AUValue) -> Void
    /// The drag in progress: the control position it has reached and the translation last read.
    @State private var drag: (position: AUValue, translation: CGFloat)?

    /// Points of travel for the full range at full speed (as in the Studio).
    private static let travel: CGFloat = 240

    var body: some View {
        let position = PluginControlsView.position(of: value, in: parameter)
        let text = PluginControlsView.text(value, of: parameter)
        let engaged = drag != nil
        VStack(alignment: .leading, spacing: EchoelBrand.Space.xs) {
            Text(parameter.displayName)
                .font(EchoelBrand.Font.caption)
                .foregroundStyle(EchoelBrand.Color.textSecondary)
                .lineLimit(1)
            Text(text)
                .font(EchoelBrand.Font.value)
                .foregroundStyle(engaged ? EchoelBrand.Color.accent : EchoelBrand.Color.text)
                .lineLimit(1)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle().fill(EchoelBrand.Color.surfaceRaised)
                    Rectangle().fill(EchoelBrand.Color.accent)
                        .frame(width: geometry.size.width * CGFloat(position))
                }
            }
            .frame(height: 3)
            .accessibilityHidden(true)
        }
        .padding(EchoelBrand.Space.s)
        .frame(maxWidth: .infinity, minHeight: EchoelBrand.touch, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: EchoelBrand.Radius.medium).fill(EchoelBrand.Color.surface))
        .overlay(RoundedRectangle(cornerRadius: EchoelBrand.Radius.medium)
            .strokeBorder(engaged ? EchoelBrand.Color.accent : EchoelBrand.Color.borderStrong, lineWidth: 1))
        .animation(EchoelBrand.Motion.quick, value: engaged)
        .contentShape(Rectangle())
        .parameterScrub(changed: { translation, speed in
            let reached = drag ?? (position: position, translation: 0)
            let moved = translation - reached.translation
            let scale = AUValue(DragPrecision.scale(speed: Double(speed)))
            let next = Swift.min(Swift.max(reached.position + AUValue(moved / Self.travel) * scale, 0), 1)
            drag = (position: next, translation: translation)
            set(PluginControlsView.value(at: next, in: parameter))
        }, ended: { _ in
            drag = nil
        })
        .accessibilityElement()
        .accessibilityLabel(parameter.displayName)
        .accessibilityValue(text)
        .accessibilityAdjustableAction { direction in
            let step: AUValue = direction == .increment ? 0.02 : -0.02
            set(PluginControlsView.value(at: position + step, in: parameter))
        }
    }
}

/// A named choice in the plugin window, drawn as the value field beside it: the name above, the
/// chosen value below, a chevron for "there is more". A tap opens the names as a menu — eleven
/// engines do not fit a segmented row in a phone-wide window (the Studio's own rule, `SoundPanel`),
/// and the system's segmented control was the one part of the window that was not Echoel's.
/// It writes the parameter tree, never a song.
private struct PluginChoiceField: View {
    let parameter: AUParameter
    let names: [String]
    let value: AUValue
    let set: (AUValue) -> Void

    var body: some View {
        let index = PluginControlsView.index(of: value, count: names.count)
        Menu {
            Picker(parameter.displayName, selection: Binding(get: { index }, set: { set(AUValue($0)) })) {
                ForEach(names.indices, id: \.self) { Text(names[$0]).tag($0) }
            }
        } label: {
            VStack(alignment: .leading, spacing: EchoelBrand.Space.xs) {
                Text(parameter.displayName)
                    .font(EchoelBrand.Font.caption)
                    .foregroundStyle(EchoelBrand.Color.textSecondary)
                    .lineLimit(1)
                HStack(spacing: EchoelBrand.Space.xs) {
                    Text(names[index])
                        .font(EchoelBrand.Font.value)
                        .foregroundStyle(EchoelBrand.Color.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(EchoelBrand.Font.caption)
                        .foregroundStyle(EchoelBrand.Color.textSecondary)
                        .accessibilityHidden(true)
                }
                // As high as the value field's bar, so the two kinds of cell line up in a row.
                Color.clear.frame(height: 3)
            }
            .padding(EchoelBrand.Space.s)
            .frame(maxWidth: .infinity, minHeight: EchoelBrand.touch, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: EchoelBrand.Radius.medium).fill(EchoelBrand.Color.surface))
            .overlay(RoundedRectangle(cornerRadius: EchoelBrand.Radius.medium)
                .strokeBorder(EchoelBrand.Color.borderStrong, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(parameter.displayName)
        .accessibilityValue(names[index])
    }
}

/// The Studio's tool button, for the plugin window: a solid fill, an 8 pt radius, a control's
/// boundary, the brand face, and opacity on press — never scale.
private struct PluginButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(EchoelBrand.Font.label)
            .foregroundStyle(EchoelBrand.Color.text)
            .padding(.horizontal, EchoelBrand.Space.m)
            .frame(minHeight: EchoelBrand.touch)
            .background(RoundedRectangle(cornerRadius: EchoelBrand.Radius.medium).fill(EchoelBrand.Color.surfaceRaised))
            .overlay(RoundedRectangle(cornerRadius: EchoelBrand.Radius.medium)
                .strokeBorder(EchoelBrand.Color.borderStrong, lineWidth: 1))
            .opacity(configuration.isPressed ? EchoelBrand.Motion.pressedOpacity : 1)
            .animation(EchoelBrand.Motion.quick, value: configuration.isPressed)
    }
}
