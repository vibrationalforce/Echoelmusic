import EchoelCore
import SwiftUI

/// The host supplies the selected track's mode. This view does not start playback,
/// request sensor permission, load a model or change the song on appearance.
@MainActor
struct CreativeFilterView: View {
    @State private var mode: CreativeFilterMode
    @State private var feedback: String?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    init(store: ProjectStore, track: TrackID) {
        _mode = State(initialValue: CreativeFilterMode(store: store, track: track))
    }

    var body: some View {
        Group {
            if let name = mode.trackName, let current = mode.cutoff {
                Section("Filter von \(name)") {
                    Text("Aktuell \(hz(current))")
                    Button("Dunkler vorschlagen") { propose(.darker) }
                    Button("Heller vorschlagen") { propose(.brighter) }
                }
            } else {
                Text("Wähle eine Spur mit dem internen Synthesizer.")
            }
            if let idea = mode.proposal {
                Section("Vorschlag") {
                    Text("\(hz(idea.fromHz)) → \(hz(idea.toHz))")
                        .accessibilityLabel("Filter von \(hz(idea.fromHz)) auf \(hz(idea.toHz))")
                    Button("Für diese Spur übernehmen") {
                        do {
                            try mode.apply()
                            tell("Filter übernommen. Mit Rückgängig lässt sich der vorige Klang wiederherstellen.")
                        } catch { tell("Spur oder Filter haben sich geändert. Wähle einen neuen Vorschlag.") }
                    }
                    Button("Verwerfen") {
                        mode.discard()
                        tell("Vorschlag verworfen.")
                    }
                }
            }
            if let feedback { Text(feedback) }
        }
        .onDisappear {
            mode.discard()
            feedback = nil
        }
    }

    private func propose(_ direction: CreativeFilterMode.Direction) {
        do {
            try mode.propose(direction)
            feedback = nil
            if voiceOver, let idea = mode.proposal {
                AccessibilityNotification.Announcement("Vorschlag: \(hz(idea.toHz)). Übernehmen oder verwerfen.").post()
            }
        } catch CreativeFilterMode.Problem.atLimit {
            tell("Der Filter ist in dieser Richtung bereits am Anschlag.")
        } catch {
            tell("Wähle eine Spur mit dem internen Synthesizer.")
        }
    }

    private func hz(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0...2)))) Hertz"
    }

    private func tell(_ message: String) {
        feedback = message
        if voiceOver { AccessibilityNotification.Announcement(message).post() }
    }
}
