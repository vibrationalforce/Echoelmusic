import EchoelCore
import EchoelDSP
import EchoelEngine
import SwiftUI

/// The preview uses the sampler's decoded PCM, never the live note router or an external
/// MIDI destination. Serialize bounded renders, even across a quick dismiss and reopen.
private actor PadGrooveAudition {
    static let shared = PadGrooveAudition()

    func render(_ project: Project, origin: Tick, id: MediaID, buffer: SampleBuffer) -> SampleBuffer? {
        guard !Task.isCancelled else { return nil }
        let rate = SketchAudition.sampleRate
        let samples = [id: buffer]
        let frames = OfflineRender.fixedFrameCount(project, sampleRate: rate, tailSeconds: 0.25,
                                                   samples: samples, arrangementSwingOrigin: origin)
        guard frames > 0, !Task.isCancelled else { return nil }
        let count = Int(min(frames, Int64(SketchAudition.maximumFrames)))
        let audio = OfflineRender.render(project, sampleRate: rate, tailSeconds: 0, ringOutSeconds: 0,
                                         samples: samples, frameCount: count, arrangementSwingOrigin: origin)
        guard !Task.isCancelled, audio.frameCount == count, audio.right.count == count,
              audio.peak.isFinite, audio.peak > 0, audio.left.allSatisfy(\.isFinite),
              audio.right.allSatisfy(\.isFinite) else { return nil }
        let gain: Float = min(1, 0.85 / audio.peak)
        return SampleBuffer(left: audio.left.map { $0 * gain }, right: audio.right.map { $0 * gain },
                            sampleRate: rate)
    }
}

@MainActor
struct VideoPadGrooveView: View {
    let track: TrackID
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @Environment(\.scenePhase) private var phase
    @Environment(\.isEnabled) private var enabled
    @State private var expanded = false
    @State private var selected: ClipID?
    @State private var options = VideoPadGroove.Options()
    @State private var preview: VideoPadGroove.Proposal?
    @State private var task: Task<Void, Never>?
    @State private var take: UInt64?
    @State private var status = ""

    private var ready: Bool {
        enabled && phase == .active && !recording.isRecording && !recording.isCommitting &&
            !engine.isPlaying && !engine.streamReserved && streaming?.isOn != true && !documents.packageIsBusy
    }

    private func canUndo(_ clip: Clip) -> Bool {
        guard let last = store.undoStack.last, last.title == "Vary Video Pads",
              let before = last.before.track(track)?.clips.first(where: { $0.id == clip.id }),
              let after = last.after.track(track)?.clips.first(where: { $0.id == clip.id }) else { return false }
        return before != after && after == clip
    }

    var body: some View {
        DisclosureGroup("Vary a pad take", isExpanded: $expanded) {
            if expanded, let target = store.project.track(track), let pads = target.instrument.slices {
                controls(clips: target.clips.filter { $0.audio == nil && !$0.notes.isEmpty }, count: pads.count)
                    .disabled(!ready)
                    .onChange(of: target.instrument) { resetBank() }
                    .onChange(of: target.clips) { if preview != nil { clear() } }
            }
        }
        .onChange(of: expanded) { clear() }
        .onChange(of: selected) { clear() }
        .onChange(of: options) { if let preview, preview.options != options { clear() } }
        .onChange(of: documents.mediaRevision) { clear() }
        .onChange(of: store.documentGeneration) { resetBank() }
        .onChange(of: ready) { _, value in if !value { clear() } }
        .onDisappear { clear() }
        .task(id: take) {
            guard let playing = take else { return }
            while engine.preview.isPlaying(playing) {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            if !Task.isCancelled, playing == take { take = nil }
        }
    }

    @ViewBuilder private func controls(clips: [Clip], count: Int) -> some View {
        if let clip = clips.first(where: { $0.id == selected }) ?? clips.first {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Picker("Take", selection: Binding<ClipID>(get: { clip.id }, set: { selected = $0 })) {
                    ForEach(clips) { item in
                        Text("\(item.name) · \(item.notes.count) hits").tag(item.id)
                    }
                }
                .pickerStyle(.menu)
                .frame(minHeight: Theme.Size.touch)
                padLocks(count)
                Toggle("Shuffle unlocked pads", isOn: $options.shuffle)
                Picker("Repeat held hits", selection: $options.repeats) {
                    ForEach(VideoPadGroove.Repeat.allCases, id: \.self) { value in
                        Text(value.rawValue).tag(value)
                    }
                }.pickerStyle(.menu).frame(minHeight: Theme.Size.touch)
                SettingField(title: "Velocity variation ±", value: options.velocitySpread,
                             range: 0...32, standard: 10, commit: { options.velocitySpread = $0 })
                SettingField(title: "Variation seed", value: options.seed, range: 0...999_999,
                             standard: 1, commit: { options.seed = $0 })
                Button("Preview Variation") { propose(clip.id) }
                    .buttonStyle(ToolButtonStyle(isActive: true))
                    .accessibilityIdentifier("studio.videoSampler.groove.preview")
                if let preview, preview.options == options { audition(preview, clip: clip.id) }
                if !status.isEmpty { Text(status).font(Theme.Font.caption) }
                if canUndo(clip) {
                    Button("Undo Pad Variation") {
                        guard ready, canUndo(clip) else { return }
                        clear()
                        store.undo()
                    }.buttonStyle(ToolButtonStyle())
                }
            }
        } else {
            Text("Record a pad take first, then stop to try other grooves.").font(Theme.Font.caption)
        }
    }

    private func padLocks(_ count: Int) -> some View {
        VStack(alignment: .leading) {
            Text("Lock pads to keep their hits unchanged.").font(Theme.Font.caption)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: Theme.Space.s)]) {
                ForEach(0..<count, id: \.self) { index in
                    let locked = options.locked.contains(index)
                    Button("\(index + 1)", systemImage: locked ? "lock.fill" : "lock.open") {
                        if locked { options.locked.remove(index) } else { options.locked.insert(index) }
                    }
                    .buttonStyle(ToolButtonStyle(isActive: locked))
                    .accessibilityLabel("Pad \(index + 1)")
                    .accessibilityValue(locked ? "Locked" : "Unlocked")
                    .accessibilityHint(locked ? "Unlock for variations." : "Keep this pad unchanged.")
                }
            }
        }
    }

    private func audition(_ proposal: VideoPadGroove.Proposal, clip: ClipID) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(proposal.edit.detail)
            Text("Hear up to 12 seconds of the dry sampler. Keep before creating a film. Existing films stay unchanged.")
                .font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary)
            Button("Listen to Original") { listen(proposal, varied: false) }
            Button("Listen to Variation") { listen(proposal, varied: true) }
            if task != nil { ProgressView("Preparing audio…") }
            if task != nil || take != nil { Button("Stop Preview") { stop() } }
            Button("Re-roll") {
                stop()
                options.seed = (options.seed + 1) % 1_000_000
                propose(clip)
            }
            .accessibilityHint("Try another pattern with the same locks and settings.")
            Button("Keep Variation") {
                guard ready else { return }
                clear()
                do {
                    try proposal.edit.apply(to: store)
                    report("Updated the pad take. Undo restores the previous groove.")
                } catch { report(error.localizedDescription) }
            }
            .accessibilityIdentifier("studio.videoSampler.groove.keep")
            Button("Discard Preview") { clear() }
        }.buttonStyle(ToolButtonStyle())
    }

    private func propose(_ clip: ClipID) {
        clear()
        guard ready else { return }
        do { preview = try VideoPadGroove.preview(track: track, clip: clip, options: options, in: store) }
        catch { report(error.localizedDescription) }
    }

    private func listen(_ proposal: VideoPadGroove.Proposal, varied: Bool) {
        stop()
        status = ""
        guard ready, engine.canPlay() else { return }
        let id = proposal.sample
        guard let sample = documents.samples[id] else { report("Restore this sampler's audio first."); return }
        let original = store.project, generation = store.documentGeneration, revision = documents.mediaRevision
        let song = varied ? proposal.variation : proposal.original
        let origin = proposal.swingOrigin
        task = Task { @MainActor in
            let buffer = await PadGrooveAudition.shared.render(song, origin: origin, id: id, buffer: sample)
            guard !Task.isCancelled else { return }
            task = nil
            guard ready, store.documentGeneration == generation, documents.mediaRevision == revision,
                  original == store.project else { clear(); return }
            guard let buffer else { report("No sound in this preview. Check the first 12 seconds."); return }
            engine.stopAudition()
            take = engine.preview.play(buffer)
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
        if let take, engine.preview.isPlaying(take) { engine.preview.stop() }
        take = nil
    }

    private func resetBank() { clear(); selected = nil; options = .init() }
    private func clear() { stop(); preview = nil; status = "" }

    private func report(_ text: String) {
        status = text
        Theme.Accessibility.announce(Announcement(text, priority: .normal))
    }
}
