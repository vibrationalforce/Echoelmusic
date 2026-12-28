import CryptoKit
import EchoelCore
import Foundation
import Observation
import SwiftUI

/// The URL from the folder picker is used only while copying. Retain the opaque
/// part ticket, never a security-scoped bookmark, file name or media payload.
@MainActor
@Observable
final class MediaCopyModel {
    private(set) var isRunning = false
    private(set) var message: String?
    private(set) var fraction: Double?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()

    func start(source: URL, folder: URL) {
        guard !isRunning else { return }
        let current = UUID()
        generation = current
        isRunning = true
        fraction = nil
        message = "Preparing \(source.lastPathComponent)…"
        let key = Self.ticketKey(source: source, folder: folder)
        let ticket = UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
        UserDefaults.standard.set(ticket.uuidString, forKey: key)
        work = Task.detached(priority: .utility) { [self] in
            var latest = -1
            var stage: MediaFileCopy.Phase?
            let outcome: String
            do {
                let reused = try Self.copy(source: source, folder: folder, ticket: ticket) { phase, done, total in
                    let value = Double(done) / Double(max(1, total))
                    let mark = Int(value * 100)
                    guard stage != phase || mark != latest else { return }
                    stage = phase
                    latest = mark
                    Task { @MainActor in
                        guard self.generation == current, self.isRunning else { return }
                        self.fraction = value
                        switch phase {
                        case .checking: self.message = "Checking the previous copy…"
                        case .copying: self.message = "Copying \(source.lastPathComponent)…"
                        case .verifying: self.message = "Verifying the copy…"
                        }
                    }
                }
                UserDefaults.standard.removeObject(forKey: key)
                outcome = reused > 0 ? "Resumed and verified \(source.lastPathComponent)." : "Copied and verified \(source.lastPathComponent)."
            } catch is CancellationError {
                outcome = "Paused. Choose the same file and folder to resume."
            } catch MediaFileCopy.Failure.alreadyExists {
                outcome = "A file with that name already exists. Choose another folder."
            } catch MediaFileCopy.Failure.changed {
                outcome = "The source or partial copy changed. Check both files and choose a new folder."
            } catch MediaFileCopy.Failure.unsafeItem {
                outcome = "Choose a regular file and a writable folder on this device or a connected drive."
            } catch {
                outcome = "Copy stopped. Check storage and access, then choose the same file and folder to retry."
            }
            await finish(outcome)
        }
    }

    func stop() { work?.cancel() }

    func clear() {
        guard !isRunning else { return }
        message = nil
    }

    private func finish(_ result: String) {
        work = nil
        isRunning = false
        fraction = nil
        message = result
    }

    private static func ticketKey(source: URL, folder: URL) -> String {
        let from = MediaFileCopy.selectionPath(source.path)
        let to = MediaFileCopy.selectionPath(folder.path)
        let data = Data((from + "\u{0}" + to).utf8)
        return "browser.copy." + Data(SHA256.hash(data: data)).base64EncodedString()
    }

    nonisolated private static func copy(source: URL, folder: URL, ticket: UUID,
                                         progress: MediaFileCopy.Progress) throws -> UInt64 {
        let scope = folder.startAccessingSecurityScopedResource()
        defer { if scope { folder.stopAccessingSecurityScopedResource() } }
        let volume = try folder.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey])
        guard volume.volumeIsLocal == true, volume.isUbiquitousItem != true else { throw MediaFileCopy.Failure.unsafeItem }
        try Task.checkCancellation()
        var coordinationError: NSError?
        var outcome: Result<UInt64, Error>?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges,
                                       writingItemAt: folder, options: .forMerging, error: &coordinationError) { input, directory in
            outcome = Result {
                try MediaFileCopy.run(from: input, into: directory, ticket: ticket, progress: progress)
            }
        }
        if let outcome { return try outcome.get() }
        if let coordinationError { throw coordinationError }
        throw MediaFileCopy.Failure.unsafeItem
    }
}

struct MediaCopySection: View {
    let model: MediaCopyModel

    var body: some View {
        if let message = model.message {
            EchoelSection("File Copy") {
                NoteText(message)
                if model.isRunning {
                    if let fraction = model.fraction {
                        ProgressView(value: fraction).accessibilityLabel("File copy progress")
                    }
                    Button("Pause Copy") { model.stop() }
                } else {
                    Button("Dismiss Copy Status") { model.clear() }
                }
            }
        }
    }
}
