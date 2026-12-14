import EchoelCore
import Observation
import SwiftUI

@MainActor @Observable
final class StudioScreenSession {
    var cover = StudioDisplayPolicy.Cover.open
    var measuring = false
    var hidesLocalPreview: Bool { measuring || cover.hidesPicture }
}

/// This wraps the main Studio scene only. Separate output scenes, system controls, menus,
/// presented sheets and other apps retain their own brightness. No display setting is written.
struct StudioScreen: View {
    @State private var session = StudioScreenSession()
    @AppStorage(StudioDisplayPolicy.dimmerKey) private var level = 100
    @AccessibilityFocusState private var focusReturn: Bool

    var body: some View {
        let covered = session.cover.hidesPicture
        let blocked = session.cover.interceptsTouches || session.measuring
        StudioView()
            .environment(session)
            .allowsHitTesting(!blocked)
            .accessibilityHidden(blocked)
            .overlay {
                Theme.Color.background
                    .accessibilityIgnoresInvertColors(true)
                    .opacity(StudioDisplayPolicy.shade(level: level, covered: covered))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .animation(.linear(duration: 1.8), value: level)
            }
            .overlay {
                if session.measuring {
                    StudioReferencePatch(level: $level) { session.measuring = false }
                } else if blocked {
                    Button(action: restore) {
                        Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Show Studio")
                    .accessibilityHint("Restore this window. Audio keeps playing.")
                    .accessibilityAction(.escape, restore)
                    .accessibilityFocused($focusReturn)
                    .accessibilityIdentifier("display.restore")
                    .onAppear { focusReturn = true }
                }
            }
            .statusBarHidden(blocked)
            .persistentSystemOverlays(blocked ? .hidden : .automatic)
    }

    private func restore() {
        guard session.cover == .listening else { return }
        withAnimation(.linear(duration: 1.8), completionCriteria: .logicallyComplete) {
            session.cover.reveal()
        } completion: {
            session.cover.didReveal()
        }
    }
}

/// Shared entry point in the Song and Looks menus, including the no-Metal fallback.
struct StudioDisplayMenu: View {
    @Environment(StudioScreenSession.self) private var session: StudioScreenSession?
    @AppStorage(StudioDisplayPolicy.dimmerKey) private var level = 100

    var body: some View {
        Menu("Display", systemImage: "sun.min") {
            Section("Studio image · system brightness unchanged") {
                Picker("Image level", selection: Binding(
                    get: { StudioDisplayPolicy.level(level) }, set: { level = $0 }
                )) {
                    if !StudioDisplayPolicy.levels.contains(StudioDisplayPolicy.level(level)) {
                        Text("Custom · \(level)%").tag(level)
                    }
                    ForEach(StudioDisplayPolicy.levels, id: \.self) { choice in
                        Text(choice == 100 ? "Original" : "\(choice)%").tag(choice)
                    }
                }
                .pickerStyle(.inline)
                .accessibilityHint("Dims the Studio workspace. Menus and separate displays keep their own brightness.")
                .accessibilityIdentifier("display.imageLevel")
                if let session {
                    Button("Fine Tune · Static Grey", systemImage: "square.fill") {
                        session.measuring = true
                    }
                    .accessibilityHint("Adjust the image in one percent steps. An external light meter is needed to measure the display.")
                    .accessibilityIdentifier("display.reference")
                    Button("Black Studio · tap to return", systemImage: "moon.fill") {
                        session.cover.listen()
                    }
                    .accessibilityHint("Covers this window. Playback, recording and stage outputs continue. Activate anywhere to return.")
                    .accessibilityIdentifier("display.listen")
                }
            }
            FieldFlickerControl()
        }
        .accessibilityIdentifier("display.menu")
    }
}

/// Static reference on a fixed black background. The same overlay as the workspace is
/// applied to this patch only, keeping the controls legible even at the lowest setting.
private struct StudioReferencePatch: View {
    @Binding var level: Int
    let close: () -> Void
    @AccessibilityFocusState private var focusDone: Bool

    private var selected: Int { StudioDisplayPolicy.level(level) }

    private func adjust(_ step: Int) {
        let next = selected + step
        if StudioDisplayPolicy.levelRange.contains(next) { level = next }
    }

    var body: some View {
        VStack(spacing: Theme.Space.m) {
            HStack {
                Text("Static Grey").font(Theme.Font.title)
                Spacer()
                Button("Done", action: close)
                    .buttonStyle(ToolButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .accessibilityFocused($focusDone)
            }
            ScrollView {
                VStack(spacing: Theme.Space.l) {
                    Theme.Color.text.opacity(0.5)
                        .background(Theme.Color.background)
                        .overlay {
                            Theme.Color.background
                                .opacity(StudioDisplayPolicy.shade(level: level, covered: false))
                                .animation(.linear(duration: 1.8), value: level)
                        }
                        .frame(height: Theme.Size.touch * 3)
                        .accessibilityIgnoresInvertColors(true)
                        .accessibilityHidden(true)
                    HStack(spacing: Theme.Space.m) {
                        Button { adjust(-1) } label: { Image(systemName: "minus") }
                            .accessibilityLabel("Dim by one percent")
                            .disabled(selected == StudioDisplayPolicy.levelRange.lowerBound)
                        Text("\(selected)%")
                            .font(Theme.Font.value)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("Image level")
                            .accessibilityValue("\(selected) percent")
                            .accessibilityAdjustableAction { direction in
                                switch direction {
                                case .increment: adjust(1)
                                case .decrement: adjust(-1)
                                @unknown default: break
                                }
                            }
                        Button { adjust(1) } label: { Image(systemName: "plus") }
                            .accessibilityLabel("Brighten by one percent")
                            .disabled(selected == StudioDisplayPolicy.levelRange.upperBound)
                    }
                    .buttonStyle(ToolButtonStyle())
                    .accessibilityIdentifier("display.fineTune")
                    Text("Set a comfortable brightness in Control Center. Adjust this grey patch to match a previous reading with an external sensor. Let the image settle before measuring.")
                    Text("Only the Studio image changes. This app cannot sense or cancel panel PWM.")
                        .foregroundStyle(Theme.Color.textSecondary)
                }
                .font(Theme.Font.body)
            }
        }
        .padding(Theme.Space.l)
        .foregroundStyle(Theme.Color.text)
        .background(Theme.Color.background.ignoresSafeArea())
        .accessibilityAction(.escape, close)
        .onAppear { focusDone = true }
    }
}
