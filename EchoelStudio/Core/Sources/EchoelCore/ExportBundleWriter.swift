import Foundation

/// Writes ZIP bundles with text parts held in memory and media files streamed in pieces.
public enum ExportBundleWriter {
    public enum Source: Sendable {
        case data(Data)
        case file(URL)
    }

    public struct Part: Sendable {
        public let name: String
        public let source: Source

        public init(name: String, source: Source) {
            self.name = name
            self.source = source
        }
    }

    public enum Failure: Error, Equatable, Sendable {
        case emptyFolder
        case symbolicLink
        case notRegularFile
        case destinationInsideSource
        case destinationNotFile
    }

    private static let chunk = 1 << 20

    /// Writes parts in order into a new archive at `url`, replacing one that is there.
    /// Throws `ZipArchive.Failure.tooLarge` before writing past 4 GiB, and removes the
    /// half-written file.
    public static func write(_ parts: [Part], to url: URL) throws {
        let files = FileManager.default
        let target = url.standardizedFileURL
        let resolved = target.resolvingSymlinksInPath()
        for part in parts {
            if case .file(let file) = part.source,
               file.standardizedFileURL.resolvingSymlinksInPath().path == resolved.path {
                throw Failure.destinationInsideSource
            }
        }
        // Keep the previous archive readable until every byte has been checked and closed.
        let scratch = target.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".partial")
        try Data().write(to: scratch, options: .withoutOverwriting)
        defer { try? files.removeItem(at: scratch) }
        let out = try FileHandle(forWritingTo: scratch)
        do {
            var writer = ZipArchive.Writer()
            for part in parts {
                switch part.source {
                case .data(let data):
                    try out.write(contentsOf: try writer.header(for: part.name, size: data.count,
                                                                  crc: ZipArchive.CRC32.checksum(data)))
                    try out.write(contentsOf: data)
                case .file(let source):
                    let (size, crc) = try measure(source)
                    try out.write(contentsOf: try writer.header(for: part.name, size: size, crc: crc))
                    let input = try FileHandle(forReadingFrom: source)
                    defer { try? input.close() }
                    var copied = 0
                    var copyCRC = ZipArchive.CRC32()
                    while let piece = try input.read(upToCount: chunk), !piece.isEmpty {
                        guard piece.count <= size - copied else { throw CocoaError(.fileReadUnknown) }
                        copyCRC.update(piece)
                        try out.write(contentsOf: piece)
                        copied += piece.count
                    }
                    guard copied == size, copyCRC.checksum == crc else { throw CocoaError(.fileReadUnknown) }
                }
            }
            try out.write(contentsOf: try writer.finish())
            try out.close()
        } catch {
            try? out.close()
            throw error
        }
        if files.fileExists(atPath: target.path) {
            let info = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { throw Failure.destinationNotFile }
            #if os(Linux)
            // Corelibs Foundation lacks the Darwin replacement semantics. Map the completed file
            // and let the atomic writer publish it with a same-directory rename.
            try Data(contentsOf: scratch, options: .alwaysMapped).write(to: target, options: .atomic)
            #else
            _ = try files.replaceItemAt(target, withItemAt: scratch)
            #endif
        } else {
            try files.moveItem(at: scratch, to: target)
        }
    }

    /// Packages one regular file or every regular file in a directory. Directory paths are
    /// relative to the selected folder and sorted, so the archive is stable for the same inputs.
    /// Symbolic links are refused rather than followed outside the export.
    public static func archive(_ source: URL, to url: URL) throws {
        let files = FileManager.default
        let source = source.standardizedFileURL
        let destination = url.standardizedFileURL
        let sourcePath = source.resolvingSymlinksInPath().pathComponents
        let destinationPath = destination.resolvingSymlinksInPath().pathComponents
        guard sourcePath != destinationPath,
              !destinationPath.starts(with: sourcePath),
              !sourcePath.starts(with: destinationPath) else {
            throw Failure.destinationInsideSource
        }
        let rootValues = try source.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard rootValues.isSymbolicLink != true else { throw Failure.symbolicLink }
        if files.fileExists(atPath: destination.path) {
            let destinationValues = try destination.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey,
                                                                               .isSymbolicLinkKey])
            guard destinationValues.isRegularFile == true, destinationValues.isSymbolicLink != true else {
                throw Failure.destinationNotFile
            }
        }
        let parts: [Part]
        if rootValues.isRegularFile == true {
            parts = [Part(name: source.lastPathComponent, source: .file(source))]
        } else if rootValues.isDirectory == true {
            var pending = [source]
            var found: [Part] = []
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
            while let folder = pending.popLast() {
                let items = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
                for item in items {
                    let values = try item.resourceValues(forKeys: keys)
                    guard values.isSymbolicLink != true else { throw Failure.symbolicLink }
                    if values.isDirectory == true {
                        pending.append(item)
                        continue
                    }
                    guard values.isRegularFile == true else { throw Failure.notRegularFile }
                    let path = item.standardizedFileURL.pathComponents
                    guard path.starts(with: source.pathComponents) else { throw Failure.symbolicLink }
                    let relative = path.dropFirst(source.pathComponents.count).joined(separator: "/")
                    guard ZipArchive.isValidName(relative) else { throw ZipArchive.Failure.invalidName(relative) }
                    guard found.count < 65_535 else { throw ZipArchive.Failure.tooManyEntries }
                    found.append(Part(name: relative, source: .file(item)))
                }
            }
            guard !found.isEmpty else { throw Failure.emptyFolder }
            parts = found.sorted { $0.name < $1.name }
        } else {
            throw Failure.notRegularFile
        }
        try write(parts, to: destination)
    }

    /// The file's size and CRC-32, read once in pieces.
    private static func measure(_ url: URL) throws -> (Int, UInt32) {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var crc = ZipArchive.CRC32()
        var size = 0
        while let piece = try input.read(upToCount: chunk), !piece.isEmpty {
            crc.update(piece)
            size += piece.count
            guard UInt64(size) <= ZipArchive.maximumSize else { throw ZipArchive.Failure.tooLarge }
        }
        return (size, crc.checksum)
    }
}
