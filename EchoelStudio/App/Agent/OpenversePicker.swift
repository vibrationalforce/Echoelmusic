import EchoelCore
import Foundation
import SwiftUI

/// A separate query and confirmation per source. Never feed an assistant prompt
/// into the network field. Switching off removes results and cancels in-flight work.
struct OpenversePicker: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.isEnabled) private var isEnabled
    let accept: @MainActor (FilmSoundAsset) throws -> Void
    @State private var query = ""
    @State private var results: [OpenverseRecording] = []
    @State private var selectedID: String?
    @State private var checkedSource = false
    @State private var work: Task<Void, Never>?
    @State private var status = ""

    private var selected: OpenverseRecording? { results.first { $0.id == selectedID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Separate web search", text: $query)
                .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(work != nil)
                .onChange(of: query) { _, _ in clear() }
            Button("Search Openverse · CC0", systemImage: "magnifyingglass") { search() }
                .disabled(work != nil || OpenverseRecording.searchURL(for: query) == nil)
                .accessibilityIdentifier("studio.filmSound.search")
            if work != nil {
                ProgressView(status)
                Button("Cancel Request") { work?.cancel() }
            } else if !status.isEmpty { Text(status).font(.footnote) }
            if !results.isEmpty {
                Picker("Results", selection: $selectedID) {
                    Text("Choose a recording").tag(String?.none)
                    ForEach(results) { item in
                        Text("\(item.title) · \(item.creator)").tag(Optional(item.id))
                    }
                }
                .disabled(work != nil)
                .onChange(of: selectedID) { _, _ in checkedSource = false }
            }
            if let item = selected {
                details(item).disabled(work != nil)
            }
        }
        .buttonStyle(.borderless)
        .onChange(of: phase) { _, value in if value != .active { work?.cancel() } }
        .onChange(of: isEnabled) { _, value in if !value { work?.cancel() } }
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder private func details(_ item: OpenverseRecording) -> some View {
        Text("\(item.title) · \(item.creator)").font(.headline)
        if let duration = item.durationMS {
            Text("Duration · \(duration) ms").font(.footnote).monospacedDigit()
        }
        Link("Check CC0 on Freesound", destination: item.sourceURL)
        Text("Check the original license and permitted use. Only the MP3 preview is available here, up to 2 MiB and 8 seconds.")
            .font(.footnote)
        Toggle("I checked this source and its rights", isOn: $checkedSource)
        Button("Download Preview to Tray", systemImage: "arrow.down.circle") { download(item) }
            .disabled(!checkedSource)
            .accessibilityIdentifier("studio.filmSound.download")
    }

    private func clear() {
        results = []
        selectedID = nil
        checkedSource = false
        status = ""
    }

    private func search() {
        guard work == nil, isEnabled else { return }
        clear()
        let term = query
        status = "Searching Openverse…"
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let found = try await OpenverseAudio.search(term)
                try Task.checkCancellation()
                guard isEnabled, phase == .active, query == term else { throw CancellationError() }
                results = found
                status = found.isEmpty ? "No matching CC0 previews. Try another term." : "\(found.count) CC0 previews."
            } catch { status = Task.isCancelled ? "Cancelled." : error.localizedDescription }
        }
    }

    private func download(_ item: OpenverseRecording) {
        guard work == nil, isEnabled, checkedSource, selected == item else { return }
        status = "Loading Freesound preview…"
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let sound = try await Self.prepare(item)
                try Task.checkCancellation()
                guard isEnabled, phase == .active, checkedSource, selected == item else { throw CancellationError() }
                try accept(sound)
                checkedSource = false
                status = "Added to the tray. Prepare cue sheets to share the source record."
            } catch { status = Task.isCancelled ? "Cancelled." : error.localizedDescription }
        }
    }

    nonisolated private static func prepare(_ item: OpenverseRecording) async throws -> FilmSoundAsset {
        let url = try await OpenverseAudio.download(item)
        defer { try? FileManager.default.removeItem(at: url) }
        let name = "CC0 Freesound \(item.sourceURL.lastPathComponent) · \(item.title) · \(item.creator)"
        return try FilmSoundAsset.read(url: url, name: name, credit: item.attribution)
    }
}
