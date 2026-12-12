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
    @Environment(DocumentController.self) private var documents
    @Environment(HeartRateStrap.self) private var strap
    @Environment(CameraPulseSource.self) private var camera
    @Environment(HealthHeartRate.self) private var health
    @Environment(PhoneMotionSource.self) private var phoneMotion
    let owner: ParameterAddress.Owner
    @State private var showPresets = false

    /// The sources a route can be made from today, with the words the menu uses: a body source's
    /// pulse and what its beat-to-beat intervals carry. HRV needs 8 beats and coherence 16
    /// before they add anything, the breath a few slow, even breaths.
    static let sources: [(ModulationSource, String)] = [(.heartRate, "Heart Rate"), (.hrv, "HRV"),
                                                        (.coherence, "Coherence"), (.breath, "Breath"),
                                                        (.motionTiltX, "Tilt Left/Right"), (.motionTiltY, "Tilt Forward/Back"),
                                                        (.motionRotation, "Turning"), (.motionEnergy, "Movement"),
                                                        (.lfo1, "Bar LFO"), (.weave1, "Bar Weave"),
                                                        (.envelope1, "Envelope Follower")]
    /// The depths offered, as a share of the control's travel.
    static let depths: [Double] = [0.1, 0.25, 0.5, 1]

    /// The values a route can move: the mixer's volume and pan, the track's sends, and on an instrument track the
    /// values of the built-in instrument it plays (a plugin's parameters are not routable yet).
    private func targets(in project: Project) -> [ParameterAddress] {
        switch owner {
        case .master: return [.masterVolume, .masterPan]
        case .project: return []
        case .track(let id):
            var list: [ParameterAddress] = [.volume(id), .pan(id)]
            guard let track = project.track(id) else { return list }
            list += track.sends.map { .send(id, to: $0.target) }
            if track.kind == .instrument {
                list += track.instrument.device.parameters.map { ParameterAddress(.track(id), $0.key) }
            }
            return list
        }
    }

    var body: some View {
        let project = store.project
        let routable = targets(in: project)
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
                        Menu(Self.title(of: route, in: project)) { RouteActions(route: route) }
                    }
                }
            }
            if case .track(let id) = owner, project.track(id)?.kind != .video {
                Button("Mapping Presets…") { showPresets = true }
            }
            // Prefer a live source. Keep every manual mapping available with sensors off.
            if !measuring.isEmpty {
                Section("Map a live signal") {
                    ForEach(Self.sources.filter { measuring.contains($0.0) }, id: \.0) { source, title in
                        Menu(title) {
                            ForEach(routable, id: \.self) { target in
                                if let name = project.descriptor(for: target)?.title {
                                    pair(source, target, label: name, in: project)
                                }
                            }
                        }
                    }
                }
            }
            if project.modRoutes.count >= Modulation.routeLimit {
                Text("All mapping slots are in use. Remove a mapping before adding another.")
            }
            Section("By destination") {
                ForEach(routable, id: \.self) { target in
                    if let descriptor = project.descriptor(for: target) {
                        Menu(descriptor.title) {
                            ForEach(Self.sources, id: \.0) { source, title in
                                pair(source, target, label: title + (measuring.contains(source) ? " · live" : ""), in: project)
                            }
                        }
                    }
                }
            }
        }
        .disabled(routable.isEmpty)
        .sheet(isPresented: $showPresets) {
            if case .track(let id) = owner { MappingPresetView(track: id) }
        }
    }

    @ViewBuilder private func pair(_ source: ModulationSource, _ target: ParameterAddress,
                                   label: String, in project: Project) -> some View {
        let generation = store.documentGeneration
        switch Modulation.pair(source, to: target, in: project.modRoutes) {
        case .existing(let matches):
            ForEach(matches) { route in
                Menu(Self.title(of: route, in: project)) { RouteActions(route: route) }
            }
        case .available:
            Button(label + " · 25%") {
                let current = store.project
                guard store.documentGeneration == generation, current.descriptor(for: target) != nil,
                      Modulation.pair(source, to: target, in: current.modRoutes) == .available else { return }
                let route = ModulationRoute(source: source, target: target, depth: 0.25)
                if documents.attempt([.setModRoute(route)], title: "Modulate") {
                    Theme.Accessibility.announce(Announcement(Self.title(of: route, in: current), priority: .normal))
                }
            }
            .accessibilityHint("Adds a mapping at 25 percent. Adjust it in Your mappings or undo.")
        case .full:
            Text(label + " · full")
        }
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
        let depth = NumberText.percent((route.depth * 100).rounded(), signed: true)
        return "\(source) → \(target) \(depth)\(route.enabled ? "" : " (off)")"
    }
}

/// What one route can do: its depth and sign, its polarity, on or off, removed.
private struct RouteActions: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    let route: ModulationRoute

    var body: some View {
        ForEach(ModulateMenu.depths, id: \.self) { depth in
            Button("Depth " + NumberText.percent(depth * 100)) { change { $0.depth = depth * ($0.depth < 0 ? -1 : 1) } }
        }
        Button("Invert") { change { $0.depth = -$0.depth } }
        Button(route.polarity == .unipolar ? "Center the Source (Bipolar)" : "Source from Zero (Unipolar)") {
            change { $0.polarity = $0.polarity == .unipolar ? .bipolar : .unipolar }
        }
        Button(route.enabled ? "Turn Off" : "Turn On") { change { $0.enabled.toggle() } }
        Button("Remove", role: .destructive) {
            guard isCurrent else { return }
            documents.attempt([.removeModRoute(route.id)], title: "Remove Modulation")
        }
    }

    // A menu can outlive undo. Its old “Turn Off” must never turn a route back on.
    private var isCurrent: Bool {
        guard Modulation.isCurrent(route, in: store.project.modRoutes) else {
            Theme.Accessibility.announce(Announcement("Mapping changed. Reopen Modulate.", priority: .normal))
            return false
        }
        return true
    }

    private func change(_ edit: (inout ModulationRoute) -> Void) {
        guard isCurrent else { return }
        var changed = route
        edit(&changed)
        documents.attempt([.setModRoute(changed)], title: "Modulation")
    }
}
