import EchoelCore
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
#if canImport(ImagePlayground)
import ImagePlayground
#endif

/// Supplies a local working file. Its recipient owns it until the project import finishes.
struct FilmStillGeneration: View {
    let shotDescription: String
    let onImage: @MainActor (URL) -> Void
    @State private var picking = false
    @State private var errorMessage: String?

    var body: some View {
        Group {
            #if canImport(ImagePlayground)
            if #available(iOS 18.4, *) {
                FilmStillPlayground(shotDescription: shotDescription, onImage: accept, choose: { picking = true },
                                    wait: { errorMessage = OnDeviceModelStatus.audioPriority.sentence })
            } else {
                chooseButton
            }
            #else
            chooseButton
            #endif
            if let errorMessage { Text(errorMessage).foregroundStyle(.secondary) }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                accept(url)
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { errorMessage = error.localizedDescription }
            }
        }
    }

    private var chooseButton: some View {
        Button("Choose Still Image…") { picking = true }
    }

    private func accept(_ source: URL) {
        do {
            // Apple's completion URL and the file picker's security scope can both end on return.
            let owned = try FilmStillFile.copy(from: source)
            errorMessage = nil
            onImage(owned)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

#if canImport(ImagePlayground)
@available(iOS 18.4, *)
private struct FilmStillPlayground: View {
    let shotDescription: String
    let onImage: @MainActor (URL) -> Void
    let choose: () -> Void
    /// Says that audio goes first.
    let wait: () -> Void
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @Environment(DocumentController.self) private var documents
    @Environment(\.supportsImagePlayground) private var supported
    @State private var presenting = false

    private var audioRuns: Bool {
        OnDeviceModel.activity(engine: engine, recording: recording, streaming: streaming, documents: documents).runs
    }

    var body: some View {
        Group {
            if supported {
                Button("Generate Shot Image…") { if audioRuns { wait() } else { presenting = true } }
                    .disabled(shotDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Button("Choose Still Image…", action: choose)
        }
        .onChange(of: audioRuns) { _, runs in
            guard runs, presenting else { return }
            presenting = false
            wait()
        }
        .imagePlaygroundSheet(isPresented: $presenting, concept: shotDescription, onCompletion: onImage)
        .imagePlaygroundGenerationStyle(.illustration, in: [.illustration, .animation, .sketch])
    }
}
#endif

enum FilmStillFile {
    static func copy(from url: URL) throws -> URL {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let source = url.resolvingSymlinksInPath()
        guard let image = CGImageSourceCreateWithURL(source as CFURL, nil),
              CGImageSourceGetCount(image) > 0, let identifier = CGImageSourceGetType(image),
              let kind = UTType(identifier as String), kind.conforms(to: .image),
              let suffix = kind.preferredFilenameExtension else { throw CocoaError(.fileReadCorruptFile) }
        let manager = FileManager.default
        let owned = manager.temporaryDirectory.appendingPathComponent("FilmStill-" + UUID().uuidString)
            .appendingPathExtension(suffix)
        do {
            try manager.copyItem(at: source, to: owned)
            return owned
        } catch {
            try? manager.removeItem(at: owned)
            throw error
        }
    }
}
