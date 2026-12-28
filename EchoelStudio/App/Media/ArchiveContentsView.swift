import EchoelCore
import Foundation
import SwiftUI

/// Pushed inside the existing media browser. The picker supplies a local copy. No archive member
/// becomes a URL, a song asset or an instruction to the browser.
struct ArchiveContentsView: View {
    let url: URL
    @State private var members: [ZipArchive.Member]?
    @State private var problem: String?
    @State private var search = ""

    var body: some View {
        List {
            EchoelSection(url.lastPathComponent) {
                if let problem {
                    NoteText(problem, tone: .problem)
                } else if let members {
                    NoteText("Read-only preview. Sizes come from the ZIP directory. No files have been extracted.")
                    rows(members)
                } else {
                    ProgressView("Reading ZIP directory…")
                }
            }
        }
        .echoelList()
        .navigationTitle("ZIP contents")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "File or folder")
        .task(id: url) { await load() }
    }

    @ViewBuilder private func rows(_ entries: [ZipArchive.Member]) -> some View {
        let visible = search.isEmpty ? entries : entries.filter { $0.path.localizedCaseInsensitiveContains(search) }
        if visible.isEmpty {
            NoteText(entries.isEmpty ? "This archive is empty." : "No matching paths.")
        }
        ForEach(visible) { entry in
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(verbatim: entry.path)
                NoteText(entry.isDirectory ? "Folder" : ByteCountFormatter.string(fromByteCount: Int64(entry.bytes), countStyle: .file))
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func load() async {
        members = nil
        problem = nil
        let source = url
        let worker = Task.detached(priority: .userInitiated) {
            try ZipArchive.contents(of: source).sorted { $0.path < $1.path }
        }
        let result = await withTaskCancellationHandler {
            await worker.result
        } onCancel: { worker.cancel() }
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let entries):
            members = entries
        case .failure(let error):
            switch error as? ZipArchive.ListingError {
            case .limit: problem = "This ZIP exceeds the preview limits. Try a smaller pack with up to 4,096 entries."
            case .unsupported: problem = "Choose a single, unencrypted ZIP with stored or deflated files and UTF-8 names."
            case .unsafePath: problem = "The ZIP contains a link, unsafe path or duplicate name. Preview stopped."
            default: problem = "This ZIP could not be read. Check the file and try again."
            }
        }
    }
}
