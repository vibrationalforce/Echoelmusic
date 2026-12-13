import EchoelCore
import SwiftUI

/// "Modulate" for one owner (wave W2): the body moves the owner's volume, pan or instrument values. Only sources
/// with a producer are offered — the pulse, HRV, coherence and breath of the chest strap or the
/// camera (W1; the breath, read from the timing of the heartbeat, since W12b), and the phone's own tilt, turning and
/// movement (Recovery 9), the Bar LFO, a sine over each bar read from the song position
/// (`Modulation.songLFO`), and the Bar Weave, a value for each bar from the Weave of the song's key
/// (`Modulation.songWeave`), and the Envelope Follower, the level of the song's first follower
/// insert (`envelope.1`); a source nothing measures would be a control that does nothing. Every change goes through
/// `ProjectStore.perform` (`modulation.set` / `modulation.remove`), one undo step each.
struct ModulateMenu: View {
    @Environment(ProjectStore.self) private var store
    @Environment(HeartRateStrap.self) private var strap
    @Environment(CameraPulseSource.self) private var camera
    @Environment(HealthHeartRate.self) private var health
    @Environment(PhoneMotionSource.self) private var phoneMotion
    let owner: ParameterAddress.Owner
    @Environment(StudioRouter.self) private var router

    /// The sources a route can be made from today, with the words the menu uses: a body source's
    /// pulse and what its beat-to-beat intervals carry. HRV needs 8 beats and coherence 16
    /// before they add anything, the breath a few slow, even breaths.
    static let pulseSources: [(ModulationSource, String)] = [
        (.heartRate, "Heart Rate"), (.hrv, "HRV"), (.coherence, "Coherence"), (.breath, "Breath")
    ]
    static let sources: [(ModulationSource, String)] = pulseSources + [
        (.motionTiltX, "Tilt Left/Right"), (.motionTiltY, "Tilt Forward/Back"),
        (.motionRotation, "Turning"), (.motionEnergy, "Movement"),
        (.lfo1, "Bar LFO"), (.weave1, "Bar Weave"), (.envelope1, "Envelope Follower")
    ]

    /// The depths offered, as a share of the control's travel.
    static let depths: [Double] = [0.1, 0.25, 0.5, 1]

    var body: some View {
        let project = store.project
        let generation = store.documentGeneration
        let routable = Modulation.targets(for: owner, in: project)
        let routes = project.modRoutes.filter { routable.contains($0.target) }
        let measuring = strap.measuring.union(camera.measuring).union(health.measuring).union(phoneMotion.measuring)
        Menu("Modulate", systemImage: "waveform.path.ecg") {
            Text(Self.measuringLine(measuring, sourceOn: strap.isOn || camera.isOn || health.isOn || phoneMotion.isOn))
            if camera.isOn, measuring.isEmpty {
                Text(PulseReading.words(for: camera.status, cue: camera.cue))
            }
            BodySourceMenu()
            if !routes.isEmpty {
                Section("Your mappings") {
                    ForEach(routes) { route in
                        RouteMenu(route: route, generation: generation)
                    }
                }
            }
            if case .track(let id) = owner, project.track(id)?.kind != .video {
                Button("Mapping Presets…") {
                    guard store.documentGeneration == generation, store.project.track(id) != nil else { return }
                    router.sheet = .mappingPresets(id)
                }
            }
            // Prefer a live source. Keep every manual mapping available with sensors off.
            if !measuring.isEmpty {
                Section("Map a live signal") {
                    ForEach(Self.sources.filter { measuring.contains($0.0) }, id: \.0) { source, title in
                        Menu(title) {
                            ForEach(routable, id: \.self) { target in
                                if let name = project.descriptor(for: target)?.title {
                                    MappingChoice(source: source, target: target, label: name, generation: generation)
                                }
                            }
                        }
                    }
                }
            }
            if project.modRoutes.count + project.keptRouteCount >= Modulation.routeLimit {
                Text("All mapping slots are in use. Remove a mapping before adding another.")
            }
            Section("By destination") {
                ForEach(routable, id: \.self) { target in
                    if let descriptor = project.descriptor(for: target) {
                        Menu(descriptor.title) {
                            ForEach(Self.sources, id: \.0) { source, title in
                                MappingChoice(source: source, target: target,
                                              label: title + (measuring.contains(source) ? " · live" : ""),
                                              generation: generation)
                            }
                        }
                    }
                }
            }
        }
        .disabled(routable.isEmpty)
    }

    /// The menu's first line: which sources a route would follow right now. HRV, coherence and
    /// the breath arrive after enough clean beats; with nothing measured a route adds nothing.
    static func measuringLine(_ measuring: Set<ModulationSource>, sourceOn: Bool) -> String {
        let names = sources.filter { measuring.contains($0.0) }.map(\.1)
        if !names.isEmpty { return "Measuring: " + names.joined(separator: ", ") }
        return sourceOn ? "Nothing measured yet" : "Body source off — body routes add nothing"
    }

    static func title(of route: ModulationRoute, in project: Project) -> String {
        let source = sources.first { $0.0 == route.source }?.1 ?? route.source.rawValue
        let target = project.descriptor(for: route.target)?.title ?? route.target.description
        let depth = NumberText.percent(route.depth * 100, decimals: 1, signed: true)
        return "\(source) → \(target) \(depth)\(route.enabled ? "" : " (off)")"
    }
}

/// The button is a sibling of the scrub control, so opening the source picker never
/// starts a drag, opens the number pad or resets the parameter.
struct BodyMappingMenu: View {
    @Environment(ProjectStore.self) private var store
    @Environment(HeartRateStrap.self) private var strap
    @Environment(CameraPulseSource.self) private var camera
    @Environment(HealthHeartRate.self) private var health
    @Environment(MIDIInput.self) private var midi
    let target: ParameterAddress
    var prompt = "Map Body"

    private var measuring: Set<ModulationSource> {
        strap.measuring.union(camera.measuring).union(health.measuring)
    }

    private func signal(_ source: ModulationSource) -> String {
        if measuring.contains(source) {
            return health.measuring.contains(source) ? "Recent Health reading" : "Live"
        }
        if health.isOn && !camera.isOn && !strap.isOn && source != .heartRate {
            return "Needs camera or strap"
        }
        if measuring.contains(.heartRate), source != .heartRate { return "Waiting for clean beats" }
        return strap.isOn || camera.isOn || health.isOn ? "No signal" : "Source off"
    }

    var body: some View {
        let project = store.project
        let generation = store.documentGeneration
        let routes = project.modRoutes.filter { route in
            route.target == target && ModulateMenu.pulseSources.contains { $0.0 == route.source }
        }
        let status = summary(routes)
        Menu {
            BodySourceMenu()
            if camera.isOn && !measuring.contains(.heartRate) {
                Text(PulseReading.words(for: camera.status, cue: camera.cue))
            } else if strap.isOn && !measuring.contains(.heartRate) {
                Text(PulseReading.words(for: strap.status))
            } else if health.isOn && !measuring.contains(.heartRate) {
                Text(PulseReading.words(for: health.status))
            }
            if routes.isEmpty {
                Text("Choose a signal to add 25% depth. Reopen to edit. Undo removes it.")
            }
            Section(project.descriptor(for: target)?.title ?? prompt) {
                ForEach(ModulateMenu.pulseSources, id: \.0) { source, title in
                    MappingChoice(source: source, target: target, label: title + " · " + signal(source),
                                  generation: generation, signal: { signal(source) })
                }
            }
        } label: {
            Label(status ?? prompt, systemImage: "waveform.path.ecg")
                .font(Theme.Font.caption)
                .foregroundStyle(status == nil ? Theme.Color.textSecondary : Theme.Color.accent)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: Theme.Size.touch)
                .contentShape(Rectangle())
        }
        .disabled(midi.isLearning)
        .accessibilityLabel(prompt + ", " + (project.descriptor(for: target)?.title ?? target.description))
        .accessibilityValue(status ?? "No body mapping")
        .accessibilityHint("Choose a pulse source or edit a mapping. Body Source connects a sensor.")
    }

    private func summary(_ routes: [ModulationRoute]) -> String? {
        guard let first = routes.first else { return nil }
        if routes.count == 1 {
            let name = ModulateMenu.pulseSources.first { $0.0 == first.source }?.1 ?? first.source.rawValue
            let amount = NumberText.percent(first.depth * 100, decimals: 1, signed: true)
            let state = first.enabled ? signal(first.source) : "Mapping off"
            return name + " " + amount + " · " + state
        }
        let active = routes.filter { $0.enabled && $0.depth != 0 && measuring.contains($0.source) }
        return "\(routes.count) mapped · \(active.count) receiving"
    }
}

/// A pair has one creation path in the parameter and track menus. A second tap
/// opens the existing route, including when that route is switched off.
private struct MappingChoice: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    let source: ModulationSource
    let target: ParameterAddress
    let label: String
    let generation: Int
    var signal: (@MainActor () -> String)? = nil

    var body: some View {
        switch Modulation.pair(source, to: target, in: store.project) {
        case .existing(let matches):
            ForEach(matches) { route in
                RouteMenu(route: route, generation: generation, signal: signal?())
            }
        case .available:
            Button(label + " · 25%") {
                guard let route = Modulation.newRoute(source, to: target, in: store, generation: generation) else {
                    Theme.Accessibility.announce(Announcement("Mapping changed. Reopen the mapping menu.", priority: .normal))
                    return
                }
                if documents.attempt([.setModRoute(route)], title: "Modulate") {
                    let title = ModulateMenu.title(of: route, in: store.project)
                    let suffix = signal.map { ", " + $0() } ?? ""
                    Theme.Accessibility.announce(Announcement(title + suffix, priority: .normal))
                }
            }
            .accessibilityHint("Adds a mapping at 25 percent. Choose it again to edit, or undo.")
        case .full:
            Text(label + " · mapping limit reached")
        case .preserved:
            Text(label + " · mapped in a newer version")
        }
    }
}

private struct RouteMenu: View {
    @Environment(ProjectStore.self) private var store
    let route: ModulationRoute
    let generation: Int
    var signal: String? = nil

    var body: some View {
        let title = ModulateMenu.title(of: route, in: store.project)
        Menu(title + (signal.map { " · " + $0 } ?? "")) {
            RouteActions(selection: ModulationRouteSelection(route, generation: generation))
        }
    }
}

extension ModulationRouteSelection {
    var depthPadOwner: String { "modulation.depth.\(generation).\(route.id)" }
}

/// What one route can do: its depth and sign, its polarity, on or off, removed.
struct RouteActions: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(NumberPadController.self) private var pad: NumberPadController?
    let selection: ModulationRouteSelection

    var body: some View {
        let route = selection.route
        if let pad {
            Button("Type Depth…") {
                let name = ModulationName.title(of: route, in: store.project)
                pad.open(NumberPadRequest(owner: selection.depthPadOwner, title: "Depth · " + name,
                                          format: ModulationRouteSelection.depthFormat,
                                          range: -1...1, value: route.depth, standard: 0.25,
                                          acceptsEntry: { Double($0).map { (-100...100).contains($0) } ?? false }) { depth in
                    documents.editMapping(selection) { $0.depth = depth }
                })
            }
        }
        ForEach(ModulateMenu.depths, id: \.self) { depth in
            Button("Depth " + NumberText.percent(depth * 100)) {
                documents.editMapping(selection) { $0.depth = depth * ($0.depth < 0 ? -1 : 1) }
            }
        }
        Button("Invert") { documents.editMapping(selection) { $0.depth = -$0.depth } }
        Button(route.polarity == .unipolar ? "Center the Source (Bipolar)" : "Source from Zero (Unipolar)") {
            documents.editMapping(selection) { $0.polarity = $0.polarity == .unipolar ? .bipolar : .unipolar }
        }
        Button(route.enabled ? "Turn Off" : "Turn On") { documents.editMapping(selection) { $0.enabled.toggle() } }
        Button("Remove", role: .destructive) {
            documents.removeMapping(selection)
        }
    }
}
