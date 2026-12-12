import EchoelCore
import EchoelEngine
import SwiftUI

/// A modulation route as a row of the arrangement, under its track's automation lanes (Michael on
/// 10083: "Die Modulation sollte auch in der automation wieder zu finden sein"). Before, a route
/// lived only inside two levels of the Modulate menu, and after it was made nothing showed it.
/// Here it is one row: its name on the left; on the right its depth as a value field in tenths of
/// a percent (drag, type, or VoiceOver swipe), on or off, the source centred or from zero, and
/// remove. Every change is one undo step through the one door; a drag of the depth is one step.
struct ModulationName: View {
    @Environment(\.arrangeVerticalZoom) private var rowScale
    @Environment(ProjectStore.self) private var store
    let route: ModulationRoute

    var body: some View {
        // This column stays on screen as Follow pages the timeline. All editing
        // actions remain reachable here, including exact entry without dragging.
        let selection = ModulationRouteSelection(route, generation: store.documentGeneration)
        Menu {
            RouteActions(selection: selection)
        } label: {
            HStack(spacing: Theme.Space.xs) {
                Text(Self.title(of: route, in: store.project))
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                Image(systemName: "chevron.down").accessibilityHidden(true)
            }
            .font(Theme.Font.caption)
            .foregroundStyle(route.enabled ? Theme.Color.textSecondary : Theme.Color.textTertiary)
            .padding(.leading, Theme.Space.s)
            .padding(.trailing, Theme.Space.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Theme.Size.trackRowHeight * rowScale)
            .background(Theme.Color.background)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Edit mapping, " + Self.spoken(route, in: store.project))
        .accessibilityValue((route.enabled ? "On, " : "Off, ") + NumberText.percent(route.depth * 100))
    }

    static func spoken(_ route: ModulationRoute, in project: Project) -> String {
        let path = title(of: route, in: project).replacingOccurrences(of: " → ", with: " to ")
        switch route.target.owner {
        case .track(let id):
            guard let track = project.track(id) else { return path }
            return path + ", " + track.name
        case .master: return path + ", Master"
        case .project: return path + ", Song"
        }
    }

    /// "Heart Rate → Cutoff": the source and the value it moves, no depth (the row shows it).
    static func title(of route: ModulationRoute, in project: Project) -> String {
        let source = ModulateMenu.sources.first { $0.0 == route.source }?.1 ?? route.source.rawValue
        let target = project.descriptor(for: route.target)?.title ?? route.target.description
        return "\(source) → \(target)"
    }
}

struct ModulationLane: View {
    @Environment(ArrangeContacts.self) private var contacts
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    let route: ModulationRoute

    var body: some View {
        let path = ModulationName.spoken(route, in: store.project)
        let selection = ModulationRouteSelection(route, generation: store.documentGeneration)
        HStack(spacing: Theme.Space.s) {
            SettingField(title: "Depth", value: Int((route.depth * 1_000).rounded()), range: -1_000...1_000,
                         unit: "%", decimals: 1, adjustStep: 10, standard: 250, spokenUnit: "percent", spokenTitle: "Depth, " + path,
                         canvasContacts: contacts, padOwner: selection.depthPadOwner, commit: { tenths in
                documents.editMapping(selection) { $0.depth = Double(tenths) / 1_000 }
            })
            .frame(width: 150)
            Toggle("On", isOn: Binding(get: { route.enabled }, set: { on in
                documents.editMapping(selection) { $0.enabled = on }
            }))
                .toggleStyle(EchoelToggleStyle())
                .fixedSize()
                .accessibilityLabel("Mapping, " + path)
            Picker("Polarity", selection: Binding(get: { route.polarity }, set: { polarity in
                documents.editMapping(selection) { $0.polarity = polarity }
            })) {
                Text("From Zero").tag(ModulationRoute.Polarity.unipolar)
                Text("Centred").tag(ModulationRoute.Polarity.bipolar)
            }
            .pickerStyle(.menu)
            .fixedSize()
            .accessibilityLabel("Polarity, " + path)
            .accessibilityHint("From zero applies the signed depth in one direction. Centred moves both ways.")
            ModulationLiveMeter(route: route)
            Button(role: .destructive) {
                documents.removeMapping(selection)
            } label: {
                Image(systemName: "trash")
                    .frame(minWidth: Theme.Size.touch, minHeight: Theme.Size.touch)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove mapping, " + path)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Space.s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Theme.Color.surface.opacity(route.enabled ? 1 : 0.5))
        .id(selection.generation)
    }
}

/// What a route is doing right now (Michael on 10084: "Mir fehlt die Visualisierung, was gerade
/// bei den meisten Parametern wirklich passiert"): the source's reading as a bar, 0 … 100 %, and
/// what the route adds to its value — "+12.5 %" — the same arithmetic the engine adds
/// (`Modulation.contribution`). Its own leaf, refreshed ten times a second while it shows, so no
/// view above it reads a live value (Law 6). A source nothing measures says so instead of a bar.
struct ModulationLiveMeter: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    let route: ModulationRoute

    var body: some View {
        ForegroundTimeline(.periodic(from: .now, by: 0.1)) { _ in
            let reading = route.enabled ? currentReading() : nil
            let added = Modulation.contribution(of: reading, depth: route.depth, curve: route.curve,
                                                polarity: route.polarity)
            HStack(spacing: Theme.Space.xs) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Theme.Color.surfaceRaised)
                        Rectangle().fill(route.enabled ? Theme.Color.accent : Theme.Color.textTertiary)
                            .frame(width: geometry.size.width * CGFloat(reading ?? 0))
                    }
                }
                .frame(width: 64, height: 6)
                .clipShape(RoundedRectangle(cornerRadius: 2))
                Text(reading == nil ? idleLabel : NumberText.signed(added * 100, decimals: 1, unit: "%"))
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(minWidth: 72, alignment: .leading)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Now, " + ModulationName.spoken(route, in: store.project))
            .accessibilityValue(reading.map { "source \(Int(($0 * 100).rounded())) percent, adds "
                + NumberText.signed(added * 100, decimals: 1, unit: "percent") } ?? idleLabel)
        }
    }

    private var idleLabel: String { route.enabled ? "Not measured" : "Mapping off" }

    /// The source's reading now: the body and the phone from the engine's inputs, the Bar LFO and
    /// the Bar Weave from the song position, the Envelope Follower from its unit, as the engine
    /// reads them.
    private func currentReading() -> Double? {
        let project = store.project
        switch route.source {
        case .lfo1:
            return Modulation.songLFO(at: Double(engine.playheadTick(in: project)), meter: project.meterMap)
        case .weave1:
            let seed = BarWeave.seed(keyMask: BarWeave.keyMask(project.context))
            return Modulation.songWeave(at: Double(engine.playheadTick(in: project)), meter: project.meterMap, seed: seed)
        case .envelope1:
            return engine.plugins.followerLevel(in: project)
        default:
            return engine.modulation.value(route.source)
        }
    }
}
