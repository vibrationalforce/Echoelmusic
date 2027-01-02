import EchoelCore
import SwiftUI

/// What one mixer channel needs less often than its fader: effects, sends, routing, the place in
/// the 3D scene and the body mappings of its level and pan; for the master, effects, automation and
/// modulation. Part of the mixer's own view, not a sheet: its fields type on the studio's number pad
/// and its doors open the studio's one sheet, which closes back to the same channel.
struct MixerChannelDetail: View {
    @Environment(ProjectStore.self) private var store
    @Environment(StudioRouter.self) private var router
    let channel: MixerChannel
    let spoken: AccessibilityFocusState<MixerFocus?>.Binding
    let close: () -> Void

    private var track: Track? {
        guard case .track(let id) = channel else { return nil }
        return store.project.track(id)
    }

    private var title: String { track?.name ?? "Master" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.Space.s) {
                Text(title)
                    .font(Theme.Font.title)
                    .foregroundStyle(Theme.Color.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Details of \(title)")
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused(spoken, equals: .details)
                    .accessibilityIdentifier("studio.mixer.detail.title")
                Button("Done", action: close)
                    .buttonStyle(ToolButtonStyle())
                    .accessibilityHint("Returns to the strip of \(title).")
                    .accessibilityIdentifier("studio.mixer.detail.done")
            }
            .padding(Theme.Space.m)
            .background(Theme.Color.surface)
            Rectangle().fill(Theme.Color.border).frame(height: 1).accessibilityHidden(true)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    if let track { trackSections(track) } else { masterSections }
                }
                .padding(Theme.Space.m)
                .clearsFieldWindow()
            }
            // Another channel starts at its top, not at the last one's scroll position.
            .id(channel)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.Color.background)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Details of \(title)")
        .accessibilityAction(.escape, close)
        .task(id: channel) {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            spoken.wrappedValue = .details
        }
    }

    @ViewBuilder private func trackSections(_ track: Track) -> some View {
        section("Effects") {
            let active = track.inserts.filter { !$0.isBypassed }.count
            effectsButton(count: track.inserts.count, active: active, label: "Effects on \(track.name)") {
                router.sheet = .effects(track.id)
            }
        }
        if track.kind != .returnTrack {
            let returns = store.project.tracks.filter { $0.kind == .returnTrack }
            section("Sends") {
                if returns.isEmpty {
                    Text("Add a Return on the Tracks page to send this track to it.")
                        .font(Theme.Font.label)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(returns) { target in
                    ParameterField(address: .send(track.id, to: target.id))
                }
            }
        }
        section("Routing") {
            if track.kind == .audio { InputMenu(track: track) }
            OutputMenu(track: track)
            if (track.kind == .instrument || track.kind == .audio) && track.output == nil {
                Button { router.sheet = .spatialObject(track.id) } label: { wide("3D Object") }
                    .buttonStyle(ToolButtonStyle(isActive: track.spatialObject != nil))
                    .accessibilityLabel("Spatial object for " + track.name)
            }
        }
        bodySection(volume: .volume(track.id), pan: .pan(track.id))
    }

    @ViewBuilder private var masterSections: some View {
        section("Effects") {
            let inserts = store.project.masterInserts
            effectsButton(count: inserts.count, active: inserts.filter { !$0.isBypassed }.count, label: "Master Effects") {
                router.sheet = .masterEffects
            }
        }
        // The master's lanes and routes, here as well as behind a hold on the song length in
        // Arrange (hidden-features audit 2026-11-20 #7).
        section("Automation and Modulation") {
            AutomateMenu(owner: .master)
                .menuStyle(.button)
                .buttonStyle(ToolButtonStyle())
                .labelStyle(.titleOnly)
                .accessibilityLabel("Automate Master")
            ModulateMenu(owner: .master)
                .menuStyle(.button)
                .buttonStyle(ToolButtonStyle())
                .labelStyle(.titleOnly)
                .accessibilityLabel("Modulate Master")
        }
        bodySection(volume: .masterVolume, pan: .masterPan)
    }

    private func bodySection(volume: ParameterAddress, pan: ParameterAddress) -> some View {
        section("Body Mapping") {
            BodyMappingMenu(target: volume, prompt: "Map Level")
                .accessibilityIdentifier("studio.mixer.detail.mapLevel")
            BodyMappingMenu(target: pan, prompt: "Map Pan")
                .accessibilityIdentifier("studio.mixer.detail.mapPan")
        }
    }

    private func section<Content: View>(_ name: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(name)
                .font(Theme.Font.label)
                .foregroundStyle(Theme.Color.textSecondary)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func effectsButton(count: Int, active: Int, label: String, open: @escaping () -> Void) -> some View {
        Button(action: open) { wide(count == 0 ? "Effects" : "Effects \(active)/\(count)") }
            .buttonStyle(ToolButtonStyle(isActive: active > 0))
            .accessibilityLabel(label)
            .accessibilityValue(count == 0 ? "None" : "\(active) of \(count) on")
            .accessibilityIdentifier("studio.mixer.detail.effects")
    }

    private func wide(_ words: String) -> some View {
        Text(words).frame(maxWidth: .infinity)
    }
}
