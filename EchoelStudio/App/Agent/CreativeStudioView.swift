import EchoelCore
import EchoelEngine
import SwiftUI

/// A local instrument and song editor. Opening it has no effect on playback, sensors or the song.
struct CreativeStudioView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(PhoneMotionSource.self) private var motion
    @Environment(\.dismiss) private var dismiss
    @State private var selection: TrackID?
    @State private var range = TiltFilterControl.Range.standard
    @State private var problem: String?

    private var synths: [Track] {
        store.project.tracks.filter { $0.kind == .instrument && $0.instrument.device == .synth }
    }

    private var target: TrackID? {
        let tracks = synths
        for id in [motion.filterTrack, selection, engine.liveTrack].compactMap({ $0 }) where tracks.contains(where: { $0.id == id }) {
            return id
        }
        return tracks.first?.id
    }

    private func selectTrack(_ track: TrackID) {
        if let active = motion.filterTrack, active != track { motion.stop() }
        selection = track
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("EchoelAI-Modell noch nicht verfügbar")
                    Text("Der Kreativmodus arbeitet lokal mit festen Regeln. Du entscheidest, was sich am Song ändert.")
                        .foregroundStyle(.secondary)
                }
                Section("Instrument") {
                    if let id = target {
                        Picker("Synthspur", selection: Binding(get: { id }, set: { selected in
                            selectTrack(selected)
                        })) {
                            ForEach(synths) { track in Text(track.name).tag(track.id) }
                        }
                        Button("Ton anhören") { engine.audition(track: id, pitch: 48, velocity: 72) }
                    }
                    Button("Handfilter-Beispielspur hinzufügen") {
                        do {
                            let track = try CreativeFilterMode.addExample(to: store)
                            selectTrack(track)
                            problem = nil
                        } catch { problem = "Die Beispielspur konnte nicht hinzugefügt werden." }
                    }
                    if let problem { Text(problem) }
                }
                if let id = target {
                    motionControls(track: id)
                    CreativeFilterView(store: store, track: id).id(id)
                }
                Section {
                    NavigationLink("Kompositionsplan") { CompositionPlanView(project: store.project) }
                    NavigationLink("Songwerkzeuge") { SongToolsView() }
                    Button("Rückgängig" + (store.undoTitle.map { " · " + $0 } ?? "")) { store.undo() }
                        .disabled(!store.canUndo)
                }
            }
            .navigationTitle("Kreativmodus")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Schließen") { dismiss() } } }
            .onChange(of: store.documentGeneration) { selection = nil; problem = nil }
        }
    }

    @ViewBuilder private func motionControls(track: TrackID) -> some View {
        Section("Handfilter mit Geräteneigung") {
            Text("Halte das Gerät bequem. Beim Start wird diese Lage zur Mitte. Seitliches Neigen bewegt den Tiefpass der gewählten Spur.")
            Picker("Bewegungsumfang", selection: $range) {
                Text("Klein · 15°").tag(TiltFilterControl.Range.smallMovement)
                Text("Mittel · 45°").tag(TiltFilterControl.Range.standard)
                Text("Weit · 90°").tag(TiltFilterControl.Range.wideMovement)
            }
            .disabled(motion.filterTrack != nil)
            if motion.filterTrack != nil {
                Text(motion.status == .measuring ? "Signal aktiv" : "Warte auf eine gültige Haltung")
                Button("Handfilter sofort ausschalten") { motion.stop() }
            } else if motion.acceptsMotion {
                if motion.isOn { Text("Starten wechselt von Phone Motion zum lokalen Handfilter.") }
                Button("Kalibrieren und starten") { motion.start(track: track, range: range) }
            } else {
                Text("Kein Bewegungssensor verfügbar. Du kannst den Filter über Heller und Dunkler bedienen.")
            }
            if let reason = motion.pauseReason { Text(reason) }
        }
    }
}
