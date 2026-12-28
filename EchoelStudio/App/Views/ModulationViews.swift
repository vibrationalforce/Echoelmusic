import EchoelCore
import Foundation
import SwiftUI

/// The track or master entry point. The sheet edits a draft; it does not turn on a sensor.
struct ModulateMenu: View {
    @Environment(ProjectStore.self) private var store
    @Environment(HeartRateStrap.self) private var strap
    @Environment(CameraPulseSource.self) private var camera
    @Environment(HealthHeartRate.self) private var health
    @Environment(PhoneMotionSource.self) private var phoneMotion
    let owner: ParameterAddress.Owner
    @State private var sheet: Sheet?

    private enum Sheet: Identifiable {
        case presets(TrackID)
        case route(song: Int, original: ModulationRoute?)

        var id: String {
            switch self {
            case .presets(let track): "presets.\(track)"
            case let .route(song, original): "route.\(song).\(original?.id.uuidString ?? "new")"
            }
        }
    }

    /// Keep to sources the live engine actually produces.
    static let sources: [(ModulationSource, String)] = [(.heartRate, "Heart Rate"), (.hrv, "HRV"),
                                                        (.coherence, "Coherence"), (.breath, "Breath"),
                                                        (.motionTiltX, "Tilt Left/Right"), (.motionTiltY, "Tilt Forward/Back"),
                                                        (.motionRotation, "Turning"), (.motionEnergy, "Movement"),
                                                        (.lfo1, "Bar LFO"), (.weave1, "Bar Weave"),
                                                        (.envelope1, "Envelope Follower")]

    private var measuring: Set<ModulationSource> {
        strap.measuring.union(camera.measuring).union(health.measuring).union(phoneMotion.measuring)
    }

    var body: some View {
        let project = store.project
        let targets = ModulationRouteEdit.targets(for: owner, in: project)
        // Keep dormant routes visible: the instrument may have been switched since they were made.
        let routes = project.modRoutes.filter { $0.target.owner == owner }
        Menu("Modulate", systemImage: "waveform.path.ecg") {
            Text(Self.measuringLine(measuring, sourceOn: strap.isOn || camera.isOn || health.isOn || phoneMotion.isOn))
            Button("Add Modulation Route…") {
                sheet = .route(song: store.documentGeneration, original: nil)
            }
            .disabled(targets.isEmpty)
            .accessibilityIdentifier("modulation.addRoute")
            if case .track(let id) = owner, let track = project.track(id), track.kind != .video {
                Button("Mapping Presets…") { sheet = .presets(id) }
            }
            if !routes.isEmpty { Divider() }
            ForEach(routes) { route in
                Button(Self.title(of: route, in: project)) {
                    sheet = .route(song: store.documentGeneration, original: route)
                }
                .accessibilityHint("Opens this modulation route for editing.")
            }
        }
        .disabled(targets.isEmpty && routes.isEmpty)
        .sheet(item: $sheet) { destination in
            switch destination {
            case .presets(let track): MappingPresetView(track: track)
            case let .route(song, original):
                ModulationRouteView(owner: owner, song: song, original: original)
            }
        }
    }

    static func measuringLine(_ measuring: Set<ModulationSource>, sourceOn: Bool) -> String {
        let names = sources.filter { measuring.contains($0.0) }.map(\.1)
        if !names.isEmpty { return "Measuring: " + names.joined(separator: ", ") }
        return sourceOn ? "Nothing measured yet" : "Body source off — body routes add nothing"
    }

    static func sourceTitle(_ source: ModulationSource) -> String {
        sources.first { $0.0 == source }?.1 ?? source.rawValue
    }

    static func title(of route: ModulationRoute, in project: Project) -> String {
        let target = project.descriptor(for: route.target)?.title ?? route.target.description
        let depth = NumberText.percent((route.depth * 100).rounded(), signed: true)
        return "\(sourceTitle(route.source)) → \(target) \(depth)\(route.enabled ? "" : " (off)")"
    }
}

/// A plain-language route editor, usable without a drag or a patch cable. No live song changes
/// happen while choosing controls or dismissing the sheet; Done applies at most one command.
private struct ModulationRouteView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(HeartRateStrap.self) private var strap
    @Environment(CameraPulseSource.self) private var camera
    @Environment(HealthHeartRate.self) private var health
    @Environment(PhoneMotionSource.self) private var phoneMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let owner: ParameterAddress.Owner
    let song: Int
    let original: ModulationRoute?
    @State private var source: ModulationSource?
    @State private var target: ParameterAddress?
    @State private var depth: Double
    @State private var polarity: ModulationRoute.Polarity
    @State private var curve: ModulationRoute.Curve
    @State private var enabled: Bool
    @State private var refusal: String?

    init(owner: ParameterAddress.Owner, song: Int, original: ModulationRoute?) {
        self.owner = owner
        self.song = song
        self.original = original
        _source = State(initialValue: original?.source)
        _target = State(initialValue: original?.target)
        _depth = State(initialValue: original?.depth ?? 0.25)
        _polarity = State(initialValue: original?.polarity ?? .unipolar)
        _curve = State(initialValue: original?.curve ?? .linear)
        _enabled = State(initialValue: original?.enabled ?? true)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("1. Source") {
                    if let original {
                        Text(ModulateMenu.sourceTitle(original.source))
                    } else {
                        Picker("Source", selection: $source) {
                            Text("Choose").tag(nil as ModulationSource?)
                            ForEach(ModulateMenu.sources, id: \.0) { choice, title in
                                Text(title).tag(Optional(choice))
                            }
                        }
                        .frame(minHeight: Theme.Size.touch)
                        .accessibilityIdentifier("modulation.source")
                    }
                    if let source { Text(sourceStatus(source)).foregroundStyle(.secondary) }
                }
                Section("2. Target") {
                    if let original {
                        Text(targetTitle(original.target))
                    } else {
                        Picker("Target", selection: $target) {
                            Text("Choose").tag(nil as ParameterAddress?)
                            ForEach(ModulationRouteEdit.targets(for: owner, in: store.project), id: \.self) { choice in
                                Text(targetTitle(choice)).tag(Optional(choice))
                            }
                        }
                        .frame(minHeight: Theme.Size.touch)
                        .accessibilityIdentifier("modulation.target")
                    }
                }
                Section("3. Strength") {
                    SettingField(title: "Strength", value: Int((depth * 1_000).rounded()),
                                 range: -1_000...1_000, unit: "%", decimals: 1, adjustStep: 10,
                                 standard: 250, spokenUnit: "percent", commit: { depth = Double($0) / 1_000 })
                        .accessibilityHint("Negative strength reverses the movement. Zero adds nothing.")
                        .accessibilityIdentifier("modulation.strength")
                    Toggle("Route On", isOn: $enabled)
                        .frame(minHeight: Theme.Size.touch)
                }
                Section("Response") {
                    Picker("Range", selection: $polarity) {
                        Text("From Zero").tag(ModulationRoute.Polarity.unipolar)
                        Text("Centered").tag(ModulationRoute.Polarity.bipolar)
                    }
                    .frame(minHeight: Theme.Size.touch)
                    Picker("Curve", selection: $curve) {
                        Text("Linear").tag(ModulationRoute.Curve.linear)
                        Text("Squared").tag(ModulationRoute.Curve.square)
                    }
                    .frame(minHeight: Theme.Size.touch)
                }
                if let original {
                    Section {
                        Button(role: .destructive) { remove(original) } label: {
                            Text("Remove Route").frame(minHeight: Theme.Size.touch)
                        }
                    }
                }
                if let refusal {
                    Section {
                        Text(refusal)
                    }
                }
            }
            .numberPadHost()
            .navigationTitle(original == nil ? "New Modulation Route" : "Edit Modulation Route")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { apply() }
                        .disabled(source == nil || target == nil)
                        .accessibilityIdentifier("modulation.commit")
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: store.documentGeneration) { _, opened in
            if opened != song { dismiss() }
        }
        .onChange(of: source) { _, _ in refusal = nil }
        .onChange(of: target) { _, _ in refusal = nil }
    }

    private func targetTitle(_ choice: ParameterAddress) -> String {
        store.project.descriptor(for: choice)?.title ?? choice.description
    }

    private func sourceStatus(_ source: ModulationSource) -> String {
        switch source {
        case .lfo1, .weave1: return "Follows the song position."
        case .envelope1: return "Needs an active Envelope Follower insert."
        default:
            let measured = strap.measuring.union(camera.measuring).union(health.measuring).union(phoneMotion.measuring)
            return measured.contains(source) ? "Measuring now." : "No live reading now. This does not turn a sensor on."
        }
    }

    private func apply() {
        guard store.documentGeneration == song else { dismiss(); return }
        guard let source, let target else { return }
        let route = ModulationRoute(id: original?.id ?? UUID(), source: source, target: target,
                                    depth: depth, curve: curve, polarity: polarity, enabled: enabled)
        do {
            guard let command = try ModulationRouteEdit.save(route, replacing: original, owner: owner, in: store.project)
            else { dismiss(); return }
            if documents.attempt([command], title: original == nil ? "Add Modulation Route" : "Edit Modulation Route") {
                dismiss()
            } else {
                tell("The song could not take this edit.")
            }
        } catch ModulationRouteEdit.Failure.duplicatePair {
            tell("This source already moves that target. Open its existing route to edit it.")
        } catch ModulationRouteEdit.Failure.capacity {
            tell("This song is at its modulation route limit. Remove a route first.")
        } catch ModulationRouteEdit.Failure.target {
            tell("That target is not active. Choose a different target or reopen the route on its original instrument.")
        } catch {
            tell("This route changed or is no longer available. Reopen it before editing.")
        }
    }

    private func tell(_ message: String) {
        refusal = message
        if voiceOver { Theme.Accessibility.announce(Announcement(message, priority: .normal)) }
    }

    private func remove(_ original: ModulationRoute) {
        guard store.documentGeneration == song else { dismiss(); return }
        do {
            let command = try ModulationRouteEdit.remove(original, owner: owner, in: store.project)
            if documents.attempt([command], title: "Remove Modulation Route") {
                dismiss()
            } else {
                tell("The song could not remove this route.")
            }
        } catch {
            tell("This route changed or is no longer available. Reopen it before removing.")
        }
    }
}
