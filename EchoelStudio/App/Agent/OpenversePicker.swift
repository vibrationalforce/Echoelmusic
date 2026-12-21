import EchoelCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Browser handoff for a build without in-app network permission. An Openverse
/// audio search export can also be inspected entirely offline. Import only
/// a user-selected file, never a URL from a JSON document.
struct OpenversePicker: View {
    let accept: @MainActor (FilmSoundAsset) throws -> Void
    @State private var term = ""
    @State private var records: [OpenverseRecording] = []
    @State private var selectedID: String?
    @State private var checkedSource = false
    @State private var picker = false
    @State private var metadata = true
    @State private var status = ""
    @State private var work: Task<Void, Never>?
    private var selected: OpenverseRecording? { records.first { $0.id == selectedID } }
    private var search: URL? {
        guard let query = OpenverseRecording.searchURL(for: term)?.query,
              var components = URLComponents(string: "https://openverse.org/search/audio/") else { return nil }
        components.percentEncodedQuery = query
        return components.url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Separate web search", text: $term)
            if let search {
                Link("Search Openverse in Browser", destination: search)
            }
            Text("Save a verified CC0 sound and choose it from Files. If you have an Openverse audio results JSON, load it here first to keep its source record.")
                .font(.footnote)
            Button("Read Openverse Results from Files") { metadata = true; picker = true }
            if !records.isEmpty {
                Picker("Results", selection: $selectedID) {
                    Text("Choose a record").tag(String?.none)
                    ForEach(records) { item in Text(item.title).tag(Optional(item.id)) }
                }.onChange(of: selectedID) { _, _ in checkedSource = false }
            }
            if let item = selected {
                Link("Check \(item.creator)’s source on Freesound", destination: item.sourceURL)
                Text("Choose the matching MP3 preview named \(item.downloadURL.lastPathComponent).")
            }
            Toggle("I checked the source and CC0 license", isOn: $checkedSource)
            Button("Choose Verified Sound") { metadata = false; picker = true }.disabled(!checkedSource)
            if !status.isEmpty { Text(status).font(.footnote) }
        }
        .buttonStyle(.borderless)
        .disabled(work != nil)
        .onDisappear { work?.cancel() }
        .fileImporter(isPresented: $picker, allowedContentTypes: metadata ? [.json] : [.audio]) { result in
            guard case .success(let url) = result else { return }
            work = Task { @MainActor in
                defer { work = nil }
                do {
                    if metadata {
                        let found = try await Self.load(url)
                        try Task.checkCancellation()
                        records = found
                        selectedID = found.first?.id
                        status = "\(found.count) CC0 previews."
                    } else if checkedSource {
                        let asset = try await Self.audio(url, record: selected)
                        try Task.checkCancellation()
                        try accept(asset)
                        status = "Added to the sound tray."
                    }
                    checkedSource = false
                } catch { status = error.localizedDescription }
            }
        }
    }

    nonisolated private static func load(_ url: URL) async throws -> [OpenverseRecording] {
        guard url.isFileURL else { throw OpenverseRecording.Failure.response }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: OpenverseRecording.searchLimit + 1) ?? Data()
        return try OpenverseRecording.results(from: data)
    }

    nonisolated private static func audio(_ url: URL, record: OpenverseRecording?) async throws -> FilmSoundAsset {
        guard let record else { return try await FilmSoundSession.localSound(url) }
        guard url.lastPathComponent == record.downloadURL.lastPathComponent else { throw OpenverseRecording.Failure.response }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let name = "CC0 Freesound \(record.sourceURL.lastPathComponent) · \(record.title) · \(record.creator)"
        return try FilmSoundAsset.read(url: url, name: name, credit: record.attribution)
    }
}
