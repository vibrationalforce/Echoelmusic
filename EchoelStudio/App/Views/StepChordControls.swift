import EchoelCore
import SwiftUI

/// The note editor owns the existing audition route and its recording and monitoring guards.
struct StepChordControls: View {
    @Environment(ProjectStore.self) private var store
    let clip: Clip
    let cell: StepEditing.Cell
    let step: Tick
    let audition: (Int, Int) -> Void

    var body: some View {
        if let location = store.project.clipLocation(clip.id) {
            let track = store.project.tracks[location.track]
            if StepChord.supports(track) {
                let target = ClipComposition.Target(track: track.id, clip: clip.id, cell: cell, step: step, in: store)
                StepChordStrip(target: target, audition: audition).id(target)
            }
        }
    }
}

private struct StepChordStrip: View {
    @Environment(ProjectStore.self) private var store
    let target: ClipComposition.Target
    let audition: (Int, Int) -> Void
    @State private var draft: StepChord.Preview?
    @State private var message: String?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Theme.Space.s) {
                Menu {
                    Section("Triads") { choices(ChordSuggest.Quality.triads) }
                    Section("Sevenths") { choices(ChordSuggest.Quality.sevenths) }
                } label: {
                    Text(draft.map { $0.quality.symbol.isEmpty ? "Maj" : $0.quality.symbol } ?? "Chord")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Preview step chord")
                .accessibilityValue(draft?.quality.spokenName ?? "Choose chord")
                .accessibilityIdentifier("steps.chord.choose")
                if let draft {
                    Menu {
                        ForEach(StepChord.Voicing.allCases, id: \.self) { voicing in
                            Button(voicing.title) { propose(draft.quality, voicing: voicing) }
                        }
                    } label: {
                        Text(draft.voicing.title).frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Chord voicing")
                    .accessibilityValue(draft.voicing.title)
                    Button("Add \(draft.additions.count)") { commit(draft) }
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel(draft.edit.detail)
                        .accessibilityIdentifier("steps.chord.add")
                    Button("Cancel") { self.draft = nil }
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("Discard chord preview")
                    tones(draft)
                }
                if let message { Text(message).font(Theme.Font.caption) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func choices(_ values: [ChordSuggest.Quality]) -> some View {
        ForEach(values, id: \.self) { quality in
            Button(quality.spokenName.capitalized) { propose(quality, voicing: draft?.voicing ?? .close) }
        }
    }

    private func propose(_ quality: ChordSuggest.Quality, voicing: StepChord.Voicing) {
        do {
            let preview = try StepChord.preview(quality, voicing: voicing, target: target, in: store)
            draft = preview
            message = nil
            Theme.Accessibility.announce(Announcement(preview.edit.detail, priority: .normal))
        } catch { report(error.localizedDescription) }
    }

    private func tones(_ preview: StepChord.Preview) -> some View {
        let key = KeySpelling(store.project.context)
        return ForEach(preview.pitches, id: \.self) { pitch in
            let outside = !store.project.context.contains(pitch)
            Button { audition(pitch, preview.velocity) } label: {
                Text(NoteNaming.english.name(ofPitch: pitch, in: key) + (outside ? "*" : ""))
                    .frame(minWidth: 44, minHeight: 44)
                    .background(Theme.Color.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.small))
            }
            .accessibilityLabel("Hear \(NoteNaming.english.spokenName(ofPitch: pitch, in: key))")
            .accessibilityHint(outside ? "Outside the song scale." : "Preview this pitch.")
        }
    }

    private func commit(_ preview: StepChord.Preview) {
        do {
            try preview.edit.apply(to: store)
            report("Added \(preview.additions.count) notes.", priority: .normal)
        } catch { report(error.localizedDescription) }
    }

    private func report(_ text: String, priority: Announcement.Priority = .urgent) {
        draft = nil
        message = text
        Theme.Accessibility.announce(Announcement(text, priority: priority))
    }
}
