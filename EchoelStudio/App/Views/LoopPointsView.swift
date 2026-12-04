import EchoelCore
import SwiftUI

/// An audio clip's loop points: where in its file each pass starts, how much of the file it
/// plays and how long the loop is. The three fields edit a copy (`LoopPoints`); Done performs
/// what changed as one undo step, so a clip that is playing takes the start, the part and the
/// loop at once and never a pair that was only half typed. Opened from the slot's hold menu
/// ("Loop Points…") through the one sheet slot.
struct LoopPointsView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(\.dismiss) private var dismiss
    let clipID: ClipID

    /// The points as edited so far; nil until a field is touched, so the sheet shows the song's.
    @State private var edited: LoopPoints?
    /// Why the song did not take the points, said under the fields.
    @State private var refusal: String?

    /// The longest loop the field is dragged to: sixty-four bars of four beats, in hundredths.
    private static let loopLimit = 25_600

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Loop Points")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .keyboardShortcut(.cancelAction)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { apply() }
                    }
                }
        }
        .preferredColorScheme(.dark)
    }

    /// The clip and its file as the song has them now; nil once either is gone or the clip is
    /// a note clip.
    private var current: (clip: Clip, file: MediaFile)? {
        guard let clip = store.project.clip(clipID), let audio = clip.audio,
              let file = store.project.mediaFile(audio.media),
              file.frameCount >= 1, file.sampleRate > 0, file.sampleRate.isFinite else { return nil }
        return (clip, file)
    }

    @ViewBuilder private var content: some View {
        ScrollView {
            if let current, let points = edited ?? LoopPoints(current.clip) {
                form(current.clip, file: current.file, points: points)
                    .padding(Theme.Space.l)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            } else {
                Text("This clip is no longer in the song.")
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .padding(Theme.Space.l)
            }
        }
        .background(Theme.Color.background)
        .numberPadHost()
    }

    private func form(_ clip: Clip, file: MediaFile, points: LoopPoints) -> some View {
        let rate = file.sampleRate
        let loop = LoopPoints.hundredthBeats(points.length)
        return VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text(file.name)
                .font(Theme.Font.label)
                .foregroundStyle(Theme.Color.textSecondary)
            SettingField(title: "Start", value: LoopPoints.milliseconds(points.offset, rate: rate),
                         range: 0...LoopPoints.milliseconds(file.frameCount - 1, rate: rate), unit: "ms",
                         adjustStep: 10, standard: 0, spokenUnit: "milliseconds") { typed in
                change(clip) { $0.setStart(LoopPoints.frames(milliseconds: typed, rate: rate), fileFrames: file.frameCount) }
            }
            .accessibilityHint("Where in the file each pass of the loop starts.")
            SettingField(title: "Length", value: LoopPoints.milliseconds(points.frames, rate: rate),
                         range: 0...LoopPoints.milliseconds(file.frameCount - points.offset, rate: rate), unit: "ms",
                         adjustStep: 10, spokenUnit: "milliseconds") { typed in
                change(clip) { $0.setFrames(LoopPoints.frames(milliseconds: typed, rate: rate), fileFrames: file.frameCount) }
            }
            .accessibilityHint("How much of the file each pass plays.")
            // In hundredths of a quarter note: three beats of a bar or a sixteenth are loops too.
            SettingField(title: "Loop", value: loop, range: 1...Swift.max(Self.loopLimit, loop), unit: "beats",
                         decimals: 2, adjustStep: 100, spokenUnit: "beats") { typed in
                change(clip) { $0.setLength(LoopPoints.ticks(hundredthBeats: typed)) }
            }
            .accessibilityHint("How long the loop is before the next pass starts.")
            if let beats = points.beats(rate: rate, bpm: store.project.tempo) {
                Text("The part lasts \(NumberText.string(beats, decimals: 2, unit: "beats")) at the song's opening tempo, \(NumberText.string(store.project.tempo, decimalsUpTo: 2, unit: "BPM")). It plays at the file's own speed: a longer loop leaves silence after it, a shorter one cuts it.")
                    .font(Theme.Font.label)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let refusal {
                Text(refusal)
                    .font(Theme.Font.label)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func change(_ clip: Clip, _ edit: (inout LoopPoints) -> Void) {
        guard var points = edited ?? LoopPoints(clip) else { return }
        edit(&points)
        edited = points
        refusal = nil
    }

    /// Done: what changed, as one undo step. The sheet stays open when the song refuses it.
    private func apply() {
        guard let current, let edited else {
            dismiss()
            return
        }
        let commands = edited.commands(for: current.clip)
        if commands.isEmpty || documents.attempt(commands, title: "Change Loop Points") {
            dismiss()
        } else {
            refusal = documents.lastError ?? "Not done: that does not fit this file."
        }
    }
}
