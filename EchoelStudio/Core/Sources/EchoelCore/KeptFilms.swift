import Foundation

/// A film that was made and could not go into the song: it stays where the Files app shows it. The
/// camera's own copy is temporary, so without this a failed import deleted the only one.
public enum KeptFilms {
    public static let folderName = "Kept Films"

    /// Moves `film` into the folder under `documents` and returns where it is now. Never over another
    /// film. A move that the disk refuses is tried as a copy; when that fails too, the film stays.
    @discardableResult
    public static func keep(_ film: URL, in documents: URL, at date: Date = Date(), files: FileManager = .default) throws -> URL {
        let folder = documents.appendingPathComponent(folderName, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = "Film " + stamp.string(from: date)
        let ending = film.pathExtension.isEmpty ? "mov" : film.pathExtension
        var target = folder.appendingPathComponent(base).appendingPathExtension(ending)
        var number = 2
        while files.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(base) \(number)").appendingPathExtension(ending)
            number += 1
        }
        do {
            try files.moveItem(at: film, to: target)
        } catch {
            do {
                try files.copyItem(at: film, to: target)
            } catch {
                try? files.removeItem(at: target)
                throw error
            }
            try? files.removeItem(at: film)
        }
        return target
    }
}
