import EchoelCore
import SwiftUI

/// An audio clip's loop points: where in its file each pass starts, how much of the file it
/// plays and how long the loop is, and whether it follows the song's tempo from the tempo its
/// file was played at. The fields edit a copy (`LoopPoints`); Done performs what changed as one
/// undo step, so a clip that is playing takes the start, the part, the loop and the tempo at once
/// and never a pair that was only half typed. Opened from the slot's hold menu ("Loop Points…")
/// through the one sheet slot.
struct LoopPointsView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(\.dismiss) private var dismiss
    let clipID: ClipID

    /// The points as edited so far; nil until a field is touched, so the sheet shows the song's.
    @State private var edited: LoopPoints?
    /// Why the song did not take the points, said under the fields.
    @State private var refusal: String?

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
        func swipe(_ field: LoopPoints.Adjustment) -> (Bool) -> Void {
            { up in
                change(clip) { $0.adjust(field, increment: up, fileFrames: file.frameCount, rate: rate) }
            }
        }
        return VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text(file.name)
                .font(Theme.Font.label)
                .foregroundStyle(Theme.Color.textSecondary)
            SettingField(title: "Start", value: LoopPoints.milliseconds(points.offset, rate: rate),
                         range: 0...LoopPoints.milliseconds(file.frameCount - 1, rate: rate), unit: "ms",
                         standard: 0, spokenUnit: "milliseconds", exactAdjustment: swipe(.start)) { typed in
                change(clip) { $0.setStart(LoopPoints.frames(milliseconds: typed, rate: rate), fileFrames: file.frameCount) }
            }
            .accessibilityHint("Where in the file each pass of the loop starts.")
            SettingField(title: "Length", value: LoopPoints.milliseconds(points.frames, rate: rate),
                         range: 0...LoopPoints.milliseconds(file.frameCount - points.offset, rate: rate), unit: "ms",
                         spokenUnit: "milliseconds", exactAdjustment: swipe(.frames)) { typed in
                change(clip) { $0.setFrames(LoopPoints.frames(milliseconds: typed, rate: rate), fileFrames: file.frameCount) }
            }
            .accessibilityHint("How much of the file each pass plays.")
            // In hundredths of a quarter note: three beats of a bar or a sixteenth are loops too.
            SettingField(title: "Loop", value: loop, range: 1...Swift.max(LoopPoints.loopLimit, loop), unit: "beats",
                         decimals: 2, spokenUnit: "beats", exactAdjustment: swipe(.length)) { typed in
                change(clip) { $0.setLength(LoopPoints.ticks(hundredthBeats: typed)) }
            }
            .accessibilityHint("How long the loop is before the next pass starts.")
            Toggle("Follow Song Tempo", isOn: Binding(get: { points.followsTempo }, set: { on in
                change(clip) { $0.setFollowsTempo(on, songBPM: store.project.tempo) }
            }))
            .toggleStyle(EchoelToggleStyle())
            .accessibilityHint("Plays the clip in time with the song's opening tempo, its pitch unchanged.")
            // In hundredths of a BPM, as a region's native tempo: typed or stepped, never dragged,
            // since every value is a new stretch.
            SettingField(title: "Native Tempo", value: RegionEditView.hundredths(points.nativeBPM ?? store.project.tempo),
                         range: RegionEditView.hundredths(AudioRegion.nativeBPMRange.lowerBound)...RegionEditView.hundredths(AudioRegion.nativeBPMRange.upperBound),
                         unit: "BPM", decimals: 2, standard: RegionEditView.hundredths(store.project.tempo),
                         spokenUnit: "beats a minute", drags: false, exactAdjustment: swipe(.nativeBPM)) { typed in
                change(clip) { $0.setNativeBPM(Double(typed) / 100) }
            }
            .disabled(!points.followsTempo)
            .accessibilityHint("The tempo the file was played at.")
            if let beats = points.beats(rate: rate, bpm: points.countingBPM(songBPM: store.project.tempo)) {
                Text(sentence(beats: beats, points: points))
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

    /// How long the part lasts, and at which speed it plays: the file's own, or stretched to the
    /// song's opening tempo, which a following clip keeps wherever it is launched.
    private func sentence(beats: Double, points: LoopPoints) -> String {
        let part = NumberText.string(beats, decimals: 2, unit: "beats")
        let song = NumberText.string(store.project.tempo, decimalsUpTo: 2, unit: "BPM")
        guard points.followsTempo, let native = points.nativeBPM else {
            return "The part lasts \(part) at the song's opening tempo, \(song). It plays at the file's own speed: a longer loop leaves silence after it, a shorter one cuts it."
        }
        let file = NumberText.string(native, decimalsUpTo: 2, unit: "BPM")
        return "The part lasts \(part) at its native tempo, \(file). It is stretched to the song's opening tempo, \(song), its pitch unchanged: a longer loop leaves silence after it, a shorter one cuts it."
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
