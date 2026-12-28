import EchoelCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// The portable document includes only the fixed vocabulary. Notes, readings,
/// credentials, media and destinations never enter this exchange.
private struct MotionSheet: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let plan: MotionGuide
    init(_ plan: MotionGuide) { self.plan = plan }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw MotionGuide.Failure.invalid }
        plan = try MotionGuide.read(data)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try plan.encoded())
    }
}

struct MotionStudioView: View {
    let filmBrief: String
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    @Environment(RecordController.self) private var recording
    @Environment(DocumentController.self) private var documents
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @Environment(\.scenePhase) private var phase
    @State private var guide = MotionGuide()
    @State private var focus = 0
    @State private var pending: MotionGuide?
    @State private var previous: MotionGuide?
    @State private var editorID = UUID()
    @State private var importing = false
    @State private var saving = false
    @State private var writer = MotionWriter()
    @State private var work: Task<Void, Never>?
    @State private var status = ""
    @State private var output: URL?
    @State private var rendered: MotionGuide?
    @State private var renderedShot: Int?
    @State private var progress = 0.0
    @State private var token = UUID()

    init(reviewing plan: MotionGuide? = nil, filmBrief: String = "") {
        self.filmBrief = filmBrief
        _pending = State(initialValue: plan)
    }

    private var blocked: Bool {
        recording.isRecording || recording.isCommitting || streaming?.isOn == true ||
        engine.streamReserved || engine.isPlaying || documents.packageIsBusy
    }

    var body: some View {
        Form {
            if let pending {
                Section("Review imported plan") {
                    Text(summary(pending))
                    ForEach(pending.stage.shots.indices, id: \.self) { i in
                        let s = pending.stage.shots[i]
                        Text("\(i + 1) · \(s.move.title) · \(s.camera.title) · \(s.prop.title) · \(s.take.title)")
                        if let track = s.track {
                            Text("Reference · \(track.target.rawValue) · \(track.keys.count) keyframes · \(track.frames) frames")
                                .font(.footnote)
                        }
                    }
                    Button("Use these four shots") {
                        previous = guide
                        guide = pending
                        editorID = UUID()
                        focus = 0
                        self.pending = nil
                        status = ""
                    }
                    .disabled(blocked || work != nil)
                    Button("Discard import", role: .cancel) { self.pending = nil }
                }
            }
            Group {
                Section {
                    MotionRehearsal(guide: guide, focus: $focus)
                    Text(summary(guide)).font(.footnote).monospacedDigit()
                }
                settings
                if guide.stage.concept.isEmpty, !filmBrief.isEmpty, filmBrief.utf8.count <= 1280 {
                    Button("Use the opening of the film brief as the concept") {
                        guide.stage.concept = filmBrief
                    }
                    .frame(minHeight: Theme.Size.touch)
                    .accessibilityHint("Copy up to 160 characters for local shot planning. This text stays out of the motion file.")
                }
                AvatarStageEditor(stage: $guide.stage, shape: guide.aspect.shape, focus: $focus, guide: guide)
                    .id(editorID)
            }
            .disabled(work != nil || pending != nil || blocked)
            if blocked { Text("Stop playback, recording, streaming and other exports to rehearse.") }
            exportControls
        }
        .navigationTitle("Avatar Studio")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: blocked) { _, value in if value { work?.cancel() } }
        .onChange(of: phase) { _, value in if value != .active { work?.cancel() } }
        .onDisappear {
            work?.cancel()
            if let output { try? FileManager.default.removeItem(at: output) }
            output = nil
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            guard work == nil else { return }
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let bytes = try handle.read(upToCount: MotionGuide.byteLimit + 1) ?? Data()
                pending = try MotionGuide.read(bytes)
            } catch {
                if (error as? CocoaError)?.code != .userCancelled { status = error.localizedDescription }
            }
        }
        .fileExporter(isPresented: $saving, document: MotionSheet(guide), contentType: .json,
                      defaultFilename: "Echoel-Motion") { result in
            if case let .failure(error) = result { status = error.localizedDescription }
        }
    }

    private func summary(_ plan: MotionGuide) -> String {
        "\(plan.stage.performer.title) · \(plan.stage.strength)% · \(plan.bpm) BPM · \(plan.bars) bars · 4/4\n" +
        "\(plan.width) × \(plan.height) · \(plan.frameCount) frames · 30 fps"
    }

    private var settings: some View {
        Section {
            Group {
                Stepper("\(guide.bpm) BPM", value: $guide.bpm, in: 40...240)
                let tempo = store.project.tempo
                if tempo.isFinite, (40.0...240.0).contains(tempo) {
                    Button("Use rounded start tempo · \(Int(tempo.rounded())) BPM") { guide.bpm = Int(tempo.rounded()) }
                }
                Picker("Bars", selection: $guide.bars) {
                    ForEach([4, 8, 16], id: \.self) { Text(String($0)).tag($0) }
                }
            }
            .disabled(guide.stage.hasTracks)
            if guide.stage.hasTracks {
                Text("Reference paths use exact shot lengths. Remove them in each tracked shot to change BPM or bars.").font(.footnote)
            }
            Picker("Frame", selection: $guide.aspect) {
                ForEach(MotionGuide.Aspect.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Silent guide", selection: $guide.quality) {
                Text("Preview · 480p").tag(MotionGuide.Quality.preview)
                Text("Full HD · 1080p").tag(MotionGuide.Quality.hd)
                Text("4K UHD · 2160p").tag(MotionGuide.Quality.uhd)
            }
            Button("Review EchoelAI plan") { importing = true }
            Button("Save plan for EchoelAI") { saving = true }.disabled(!guide.isValid)
            if let previous {
                Button("Undo import") { guide = previous; self.previous = nil; editorID = UUID() }
            }
        } header: {
            Text("Motion guide")
        } footer: {
            Text("Fixed 4/4 grid. JSON includes any attached motion coordinates. It omits notes, sensor data and media. Save the avatar preset below to reuse it in Music Clips with the song’s tempo map.")
        }
    }

    private var exportControls: some View {
        Section {
            if work != nil {
                ProgressView(value: progress) { Text(progress >= 1 ? "Checking frames…" : "Rendering…") }
                Button("Cancel render") { work?.cancel() }
            } else {
                let span = guide.frames(for: focus)
                Text("Shot \(focus + 1) · frames \(span.lowerBound + 1)–\(span.upperBound)").monospacedDigit()
                Group {
                    Button("Render only shot \(focus + 1)") { render(focus) }
                    Button("Assemble silent MP4") { render(nil) }
                }
                .disabled(!guide.isValid || pending != nil || blocked)
            }
            if !status.isEmpty { Text(status).accessibilityIdentifier("studio.motion.status") }
            if let output, let rendered, work == nil {
                let name = renderedShot.map { "Shot \($0 + 1)" } ?? "All four shots"
                if rendered != guide { Text("Previous settings · \(summary(rendered))").font(.footnote) }
                ShareLink(item: output) { Label("Share MP4 · \(name)", systemImage: "square.and.arrow.up") }
                    .disabled(pending != nil)
            }
        } footer: {
            Text("Only changed shots are encoded again. Keeps the last checked file until a new export succeeds or the editor closes.")
        }
    }

    private func render(_ shot: Int?) {
        guard work == nil, !blocked, guide.isValid, pending == nil else { return }
        let copy = guide
        let run = UUID()
        token = run
        status = ""
        progress = 0
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let url = try await writer.render(copy, shot: shot) { n, total in
                    Task { @MainActor in
                        if token == run && work != nil { progress = max(progress, Double(n) / Double(total)) }
                    }
                }
                let reused = await writer.reusedShots.count
                guard !Task.isCancelled, !blocked, guide == copy else {
                    try? FileManager.default.removeItem(at: url)
                    throw CancellationError()
                }
                if let output { try? FileManager.default.removeItem(at: output) }
                rendered = copy
                renderedShot = shot
                output = url
                status = "Verified · \(reused) shots reused."
            } catch { status = Task.isCancelled ? "Cancelled." : error.localizedDescription }
        }
    }
}

private struct MotionRehearsal: View {
    let guide: MotionGuide
    @Binding var focus: Int
    @Environment(AudioEngine.self) private var engine
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityDimFlashingLights) private var dimFlashes
    @Environment(\.scenePhase) private var phase
    @Environment(\.isEnabled) private var enabled
    @State private var bodyInput = false
    @State private var started: Date?
    @State private var offset = 0
    private var canPlay: Bool { enabled && !reduced && !dimFlashes && phase == .active }

    var body: some View {
        let span = guide.frames(for: focus)
        if !span.isEmpty {
            ForegroundTimeline(.animation(minimumInterval: 1.0 / 30, paused: started == nil || !canPlay)) { now in
                let index = current(now, count: span.count)
                let pose = guide.moment(at: span.lowerBound + index)
                let live = bodyInput && canPlay && started != nil
                let pulse = live ? engine.modulation.value(.heartRate) : nil
                let breath = live ? engine.modulation.value(.breath) : nil
                VStack {
                    MotionMonitor(stage: guide.stage, moment: pose.rehearsal(pulse: pulse, breath: breath))
                        .aspectRatio(CGFloat(guide.width) / CGFloat(guide.height), contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 264)
                        .accessibilityHidden(true)
                    HStack {
                        if canPlay {
                            Button(started == nil ? "Play" : "Pause") {
                                offset = index
                                started = started == nil ? .now : nil
                            }.buttonStyle(.borderless).frame(minHeight: Theme.Size.touch)
                        }
                        Slider(value: Binding(get: { Double(index) }, set: { started = nil; offset = Int($0) }),
                               in: 0...Double(span.count - 1), step: 1)
                            .accessibilityLabel("Shot \(focus + 1) frame")
                            .accessibilityValue("\(index + 1) of \(span.count)")
                            .frame(minHeight: Theme.Size.touch)
                    }
                    Text("Shot \(focus + 1) · \(index + 1) / \(span.count)").font(.caption).monospacedDigit()
                    if live && pulse == nil && breath == nil { Text("No live signal. Using the beat grid.").font(.footnote) }
                }
            }
            .onChange(of: focus) { _, _ in stop() }
            .onChange(of: guide) { _, _ in stop() }
            .onChange(of: canPlay) { _, active in if !active { stop(); bodyInput = false } }
            .onDisappear { stop() }
            if canPlay {
                Toggle("Pulse and breath · preview only", isOn: $bodyInput)
                    .accessibilityHint("Use existing readings for camera distance while playing. No sensor is started or recorded.")
            }
        }

    }

    private func current(_ now: Date, count: Int) -> Int {
        guard let started, canPlay else { return min(max(0, offset), count - 1) }
        let elapsed = max(0, now.timeIntervalSince(started))
        return (offset + Int((elapsed * 30).truncatingRemainder(dividingBy: Double(count)))) % count
    }

    private func stop() { started = nil; offset = 0 }
}
