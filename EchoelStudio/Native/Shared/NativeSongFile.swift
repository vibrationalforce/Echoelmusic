import EchoelCore
import Foundation

enum NativeSongFile {
    struct Conflict: LocalizedError {
        var errorDescription: String? { "The song changed on disk. Reopen it before saving your edits." }
    }

    static func open(_ url: URL) throws -> Project {
        try ProjectLibrary(directory: url.deletingLastPathComponent()).read(url)
    }

    /// Coordinate with Files and other document clients before replacing the song document.
    static func save(_ project: Project, replacing original: Project, at url: URL) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError) { target in
            do {
                guard try open(target) == original else { throw Conflict() }
                try ProjectLibrary(directory: target.deletingLastPathComponent()).write(project, to: target)
            } catch { writeError = error }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
    }
}
