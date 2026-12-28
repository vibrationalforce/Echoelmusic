import AppKit
import AVFoundation
import EchoelCore
import SwiftUI
import UniformTypeIdentifiers

@main enum EchoelMac {
    @MainActor static func main() async {
        let args = CommandLine.arguments
        if args.dropFirst().first == "--render" {
            guard args.count == 4 else {
                FileHandle.standardError.write(Data("Usage: Echoelmusic --render Song.echoel Mix.wav\n".utf8))
                exit(EXIT_FAILURE)
            }
            do {
                let package = URL(fileURLWithPath: args[2])
                try await MacSong.render(NativeSongFile.open(package), package: package, to: URL(fileURLWithPath: args[3]))
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(EXIT_FAILURE)
            }
        } else {
            MacSongSuggestions.observeMemory()
            MacStudioApp.main()
        }
    }
}

private struct MacStudioApp: App {
    var body: some SwiftUI.Scene {
        Window("Echoelmusic", id: "song") { MacMixView() }
    }
}

@MainActor
private struct MacMixView: View {
    @State private var store = ProjectStore()
    @State private var source: URL?
    @State private var busy = false
    @State private var message = ""
    @State private var player: AVAudioPlayer?
    @State private var previewFile: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button("Open Song…", action: chooseSong).keyboardShortcut("o")
                if let source {
                    Button("Undo") { edit(source) { store.undo() } }.disabled(store.undoStack.isEmpty)
                    Button("Redo") { edit(source) { store.redo() } }.disabled(store.redoStack.isEmpty)
                }
            }
            if let source {
                Text(store.project.name).font(.title)
                Text("\(store.project.tempo.formatted()) BPM · \(source.lastPathComponent)").foregroundStyle(.secondary)
                ConcertPitchField(hertz: store.project.context.concertPitch) { hertz in
                    edit(source) { try store.perform(.setConcertPitch(hertz: hertz)) }
                }
                .id(store.documentGeneration)
                Text("Edits save to this song.").font(.caption)
                MacSongSuggestions(store: store, busy: $busy, player: $player)
                    .id(store.documentGeneration)
                List(store.project.tracks) { track in
                    HStack {
                        Text(track.name)
                        Spacer()
                        Toggle("Mute", isOn: Binding(get: { track.mixer.isMuted }, set: { value in
                            edit(source) { try store.perform(.setMute(track.id, value)) }
                        }))
                    }
                }
                HStack {
                    Button("Play Mix") {
                        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
                        render(source, to: file, preview: true)
                    }
                    Button("Stop", action: stopPreview).disabled(player == nil)
                    Button("Export WAV…") {
                        let panel = NSSavePanel()
                        panel.allowedContentTypes = [.wav]
                        panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + ".wav"
                        if panel.runModal() == .OK, let url = panel.url { render(source, to: url, preview: false) }
                    }
                }
            } else {
                Text("Open an Echoel song to hear its mix, mute tracks or export a stereo WAV.")
            }
            if busy { ProgressView("Rendering mix…") }
            if !message.isEmpty { Text(message).textSelection(.enabled) }
        }
        .padding(20)
        .frame(minWidth: 540, minHeight: 360, alignment: .topLeading)
        .disabled(busy)
        .onOpenURL(perform: open)
        .onDisappear { stopPreview() }
    }

    private func chooseSong() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(importedAs: "com.echoelmusic.song")]
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    private func open(_ url: URL) {
        guard !busy else { return }
        do {
            let next = try NativeSongFile.open(url)
            stopPreview()
            store.open(next)
            source = url
            message = ""
        } catch { message = error.localizedDescription }
    }

    private func edit(_ url: URL, change: () throws -> Void) {
        let before = store.project
        stopPreview()
        do {
            try change()
            try NativeSongFile.save(store.project, replacing: before, at: url)
            message = ""
        } catch {
            // The in-memory mix must still represent the song we last opened.
            store.open(before)
            message = error.localizedDescription
        }
    }

    private func stopPreview() {
        player?.stop()
        player = nil
        if let previewFile { try? FileManager.default.removeItem(at: previewFile) }
        previewFile = nil
    }

    private func render(_ source: URL, to file: URL, preview: Bool) {
        stopPreview()
        busy = true
        message = ""
        let project = store.project
        Task {
            defer { busy = false }
            do {
                try await Task.detached { try await MacSong.render(project, package: source, to: file) }.value
                if preview {
                    previewFile = file
                    let made = try AVAudioPlayer(contentsOf: file)
                    guard made.play() else { throw CocoaError(.fileReadUnknown) }
                    player = made
                } else { message = "Exported \(file.lastPathComponent)." }
            } catch {
                if preview { stopPreview() }
                message = error.localizedDescription
            }
        }
    }
}

/// Commit one frequency when the musician presses Return or Apply.
private struct ConcertPitchField: View {
    let hertz: Double
    let apply: (Double) -> Void
    @State private var entry = ""

    var body: some View {
        HStack {
            Text("Concert pitch (A4)").accessibilityHidden(true)
            TextField("Concert pitch in hertz", text: $entry)
                .labelsHidden()
                .frame(width: 80)
                .onSubmit(commit)
                .accessibilityHint("Enter a frequency from 400 to 480 hertz.")
            Text("Hz").accessibilityHidden(true)
            Button("Apply", action: commit).disabled(!hasChange)
            if !entry.isEmpty, candidate == nil {
                Text("Enter 400–480 Hz with up to two decimal places.").font(.caption)
            }
        }
        .onAppear { entry = displayedHertz }
        .onChange(of: hertz) { _, _ in entry = displayedHertz }
    }

    private var candidate: Double? { MusicalContext.typedConcertPitch(entry) }

    private var displayedHertz: String {
        hertz.formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
    }

    private var hasChange: Bool { entry != displayedHertz && candidate != nil && candidate != hertz }

    private func commit() {
        guard hasChange, let candidate else { return }
        apply(candidate)
    }
}
