import EchoelCore
import EchoelEngine
import EchoelHost
import SwiftUI
import UIKit

/// A loaded plugin's own interface, inside the page that shows it rather than in a sheet of its
/// own (one presentation slot, law 7). It is drawn the full width of the page at the unit's
/// preferred height, or at the unit's full size where that fits and is larger; Full Size raises the
/// height ceiling in place, never into a second sheet. A unit without an interface of
/// its own shows value fields. Closing the page saves the settings in the song as one step, or
/// without one while Redo still holds something: a new step would empty it.
struct PluginInterfaceSection: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    let slot: PluginHost.Slot

    @State private var controller: UIViewController?
    @State private var hasNoInterface = false
    /// The sizes the unit says its interface can take, queried for the page width and display mode.
    @State private var sizes: [CGSize] = []
    /// The interface drawn full size, in place.
    @State private var isExpanded = false
    /// The width the page gives the interface.
    @State private var width: CGFloat = 0

    /// The height the page offers an expanded interface: room for the full-size one (1024 × 700).
    private static let expandedHeight: CGFloat = 760

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            PluginHealthRow(slot: slot)
            HostedPresetRow(slot: slot)
            interface
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { proxy in proxy.size.width } action: { newWidth in width = newWidth }
        // Asked again for every unit loaded into the slot — at a new rate, say — so the knobs on
        // screen are the playing unit's (audit 2026-10-23).
        .task(id: engine.plugins.loadNumber(of: slot)) {
            controller = nil
            hasNoInterface = false
            sizes = []
            let found = await engine.plugins.interface(for: slot)
            guard !Task.isCancelled else { return }
            controller = found
            hasNoInterface = found == nil && engine.plugins.isLoaded(slot)
        }
        .onDisappear(perform: storeSettings)
    }

    @ViewBuilder private var interface: some View {
        if let controller {
            expandButton
            sized(controller)
                .onChange(of: PluginViewSize.offered(width: width, preferredHeight: controller.preferredContentSize.height,
                                                     isExpanded: isExpanded), initial: true) { _, offers in
                    sizes = engine.plugins.interfaceSizes(for: slot, candidates: offers)
                }
                .id(ObjectIdentifier(controller))
        } else if hasNoInterface {
            Text("This plugin has no interface of its own. Its parameters:")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
            HostedParameterGrid(slot: slot)
        }
    }

    private var expandButton: some View {
        Button {
            isExpanded.toggle()
        } label: {
            Label(isExpanded ? "Compact" : "Full Size",
                  systemImage: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(Theme.Font.body)
        }
        .buttonStyle(ToolButtonStyle(isActive: isExpanded))
        .accessibilityLabel("Full Size Interface")
        .accessibilityValue(isExpanded ? "On" : "Off")
        .accessibilityHint("Shows the plugin's interface as large as this page allows.")
    }

    /// The interface at the size `PluginViewSize` chooses; the unit is told which of its sizes it got.
    private func sized(_ controller: UIViewController) -> some View {
        let ceiling = isExpanded ? Self.expandedHeight : PluginViewSize.compactCeiling
        let choice = PluginViewSize.choose(reported: sizes, available: CGSize(width: width, height: ceiling),
                                           preferredHeight: controller.preferredContentSize.height, ceiling: ceiling)
        let frameWidth: CGFloat?, frameHeight: CGFloat
        switch choice {
        case .configuration(_, let size):
            frameWidth = size.width
            frameHeight = size.height
        case .height(let height):
            frameWidth = nil
            frameHeight = height
        }
        return PluginControllerHost(controller: controller)
            .frame(width: frameWidth, height: frameHeight)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.medium))
            .onChange(of: choice, initial: true) { _, chosen in
                if case .configuration(_, let size) = chosen { engine.plugins.selectInterfaceSize(size, for: slot) }
            }
    }

    /// A take that Undo took back lives only in Redo. Closing a page is no reason to lose it.
    private func storeSettings() {
        if store.canRedo {
            engine.plugins.store(into: store, only: slot)
        } else {
            engine.plugins.keepSettings(of: [slot], in: store)
        }
    }
}

/// The loaded unit's presets: back and forward arrows, the menu (the unit's factory presets, then
/// the musician's own), and Save, which names a new user preset in place — no alert, the page
/// already holds its one presentation (Law 7). Choosing one stores the unit's settings in the song
/// as one undo step. Nothing shows while the unit is not loaded or offers no presets at all. Also
/// on the page of one of Echoel's own effects (`StandardEffectPanel`), for the presets it offers.
struct HostedPresetRow: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    let slot: PluginHost.Slot

    private typealias Presets = (menu: [HostedPresets.Entry], current: HostedPresets.Entry?)

    /// The name being typed for a new user preset; nil while none is.
    @State private var naming: String?
    @FocusState private var focused: Bool

    var body: some View {
        let host = engine.plugins
        let presets = host.presets(for: slot)
        let saves = host.savesUserPresets(slot)
        if !presets.menu.isEmpty || saves {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack(spacing: Theme.Space.s) {
                    arrow(-1, presets: presets)
                    menu(presets)
                    arrow(1, presets: presets)
                    if saves {
                        Button("Save Preset") {
                            naming = presets.current?.isUser == true ? presets.current?.name ?? "" : ""
                            focused = true
                        }
                        .buttonStyle(ToolButtonStyle())
                        .accessibilityHint("Saves this plugin's sound as a preset of your own.")
                    }
                }
                if naming != nil { nameRow }
            }
        }
    }

    private func arrow(_ offset: Int, presets: Presets) -> some View {
        Button {
            if let target = HostedPresets.step(from: presets.current, by: offset, in: presets.menu) { choose(target) }
        } label: {
            Image(systemName: offset < 0 ? "chevron.left" : "chevron.right")
                .frame(minWidth: Theme.Size.touch, minHeight: Theme.Size.touch)
        }
        .buttonStyle(ToolButtonStyle())
        .disabled(presets.menu.isEmpty)
        .accessibilityLabel(offset < 0 ? "Previous Preset" : "Next Preset")
    }

    private func menu(_ presets: Presets) -> some View {
        let factory = presets.menu.filter { !$0.isUser }
        let user = presets.menu.filter(\.isUser)
        let name = presets.current?.name ?? "No Preset"
        return Menu {
            if !factory.isEmpty {
                Section("Factory") {
                    ForEach(factory) { entry in item(entry, current: presets.current) }
                }
            }
            if !user.isEmpty {
                Section("User Presets") {
                    ForEach(user) { entry in item(entry, current: presets.current) }
                }
            }
            if presets.menu.isEmpty { Text("No presets yet") }
        } label: {
            HStack(spacing: Theme.Space.xs) {
                Text("Preset").foregroundStyle(Theme.Color.textSecondary)
                Text(name).foregroundStyle(Theme.Color.text).lineLimit(1)
                Image(systemName: "chevron.down").foregroundStyle(Theme.Color.textSecondary)
                    .accessibilityHidden(true)
            }
            .font(Theme.Font.body)
            .frame(maxWidth: .infinity, minHeight: Theme.Size.touch, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Preset")
        .accessibilityValue(name)
    }

    @ViewBuilder private func item(_ entry: HostedPresets.Entry, current: HostedPresets.Entry?) -> some View {
        Button {
            choose(entry)
        } label: {
            if entry == current { Label(entry.name, systemImage: "checkmark") } else { Text(entry.name) }
        }
    }

    private var nameRow: some View {
        HStack(spacing: Theme.Space.s) {
            TextField("Preset Name", text: Binding(get: { naming ?? "" }, set: { naming = $0 }))
                .font(Theme.Font.body)
                .foregroundStyle(Theme.Color.text)
                .autocorrectionDisabled()
                .focused($focused)
                .submitLabel(.done)
                .onSubmit(save)
                .padding(.horizontal, Theme.Space.s)
                .frame(minHeight: Theme.Size.touch)
                .background(Theme.Color.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.medium))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.medium).stroke(Theme.Color.borderStrong, lineWidth: 1))
                .accessibilityLabel("Preset Name")
            Button("Save", action: save)
                .buttonStyle(ToolButtonStyle())
                .disabled(HostedPresets.userName(naming ?? "") == nil)
            Button("Cancel") { naming = nil }
                .buttonStyle(ToolButtonStyle())
        }
    }

    private func choose(_ entry: HostedPresets.Entry) {
        engine.plugins.choose(preset: entry.number, for: slot, into: store)
    }

    /// Saves under the typed name; the row closes once the unit kept it.
    private func save() {
        guard let typed = naming, engine.plugins.saveUserPreset(named: typed, for: slot) != nil else { return }
        naming = nil
    }
}

/// Holds the plugin's view controller as a child, so it receives its appearance calls.
private struct PluginControllerHost: UIViewControllerRepresentable {
    let controller: UIViewController

    func makeUIViewController(context: Context) -> UIViewController {
        let container = UIViewController()
        container.addChild(controller)
        controller.view.frame = container.view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.view.addSubview(controller.view)
        controller.didMove(toParent: container)
        return container
    }

    func updateUIViewController(_ container: UIViewController, context: Context) {}

    static func dismantleUIViewController(_ container: UIViewController, coordinator: ()) {
        for child in container.children {
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
    }
}

/// Reload Plugin, for a unit that did not load or that refuses audio blocks, how many blocks it
/// refused, and why its settings did not reach the song. A leaf of its own that reads the count once a second, so the page around it never
/// reads a value the render thread moves (law 6).
private struct PluginHealthRow: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    @State private var pendingReload: PluginHost.Reload?
    let slot: PluginHost.Slot

    var body: some View {
        let target = PluginHost.Reload(slot: slot, document: store.documentGeneration,
                                       loadNumber: engine.plugins.loadNumber(of: slot))
        ForegroundTimeline(.periodic(from: .now, by: 1)) { _ in
            let host = engine.plugins
            let refused = host.renderFailures(in: slot)
            let reloadable = !host.holdsPlugins && (host.problems[slot] != nil || refused > 0)
            if reloadable || host.saveProblems[slot] != nil {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    if let saveProblem = host.saveProblems[slot] {
                        Text(saveProblem)
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Color.textSecondary)
                    }
                    if refused > 0 {
                        Text(refused == 1 ? "The plugin refused 1 audio block since it was loaded."
                                          : "The plugin refused \(refused) audio blocks since it was loaded.")
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Color.textSecondary)
                    }
                    if reloadable {
                        Button("Reload Plugin") { reload(target) }
                            .buttonStyle(ToolButtonStyle())
                            .accessibilityHint("Saves the current settings before reloading a running plugin.")
                    }
                }
            }
        }
        .confirmationDialog("The plugin’s current settings could not be read.",
                            isPresented: Binding(get: { pendingReload != nil },
                                                 set: { if !$0 { pendingReload = nil } }),
                            titleVisibility: .visible, presenting: pendingReload) { request in
            Button("Reload Anyway", role: .destructive) { reload(target, confirming: request) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Reloading from the song can discard changes you made since the last save.")
        }
        .onChange(of: target) { pendingReload = nil }
        .onDisappear { pendingReload = nil }
    }

    private func reload(_ target: PluginHost.Reload, confirming: PluginHost.Reload? = nil) {
        let decision = engine.plugins.reload(target, in: store, confirming: confirming) { engine.update($0) }
        pendingReload = decision == .confirmLoss ? target : nil
    }
}
