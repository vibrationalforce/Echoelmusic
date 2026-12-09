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
        if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
        guard files.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        do {
            let out = try FileHandle(forWritingTo: url)
            defer { try? out.close() }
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
                    while let piece = try input.read(upToCount: chunk), !piece.isEmpty {
                        try out.write(contentsOf: piece)
                        copied += piece.count
                    }
                    guard copied == size else { throw CocoaError(.fileReadUnknown) }
                }
            }
            try out.write(contentsOf: try writer.finish())
        } catch {
            try? files.removeItem(at: url)
            throw error
        }
    }

    /// Packages one regular file or every regular file in a directory. Directory paths are
    /// relative to the selected folder and sorted, so the archive is stable for the same inputs.
    /// Symbolic links are refused rather than followed outside the export.
    public static func archive(_ source: URL, to url: URL) throws {
        let files = FileManager.default
        let source = source.standardizedFileURL
        let destination = url.standardizedFileURL
        let sourcePath = source.pathComponents
        let destinationPath = destination.pathComponents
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
            try files.removeItem(at: destination)
        }
        do {
            let parts: [Part]
            if rootValues.isRegularFile == true {
                parts = [Part(name: source.lastPathComponent, source: .file(source))]
            } else if rootValues.isDirectory == true {
                guard let enumerator = files.enumerator(at: source, includingPropertiesForKeys: nil) else {
                    throw CocoaError(.fileReadUnknown)
                }
                var found: [Part] = []
                while let item = enumerator.nextObject() as? URL {
                    let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey,
                                                                    .isSymbolicLinkKey])
                    guard values.isSymbolicLink != true else { throw Failure.symbolicLink }
                    if values.isDirectory == true {
                        continue
                    } else if values.isRegularFile == true {
                        let relative = String(item.standardizedFileURL.path.dropFirst(source.path.count + 1))
                        guard ZipArchive.isValidName(relative) else {
                            throw ZipArchive.Failure.invalidName(relative)
                        }
                        found.append(Part(name: relative, source: .file(item)))
                    } else {
                        throw Failure.notRegularFile
                    }
                }
                guard !found.isEmpty else { throw Failure.emptyFolder }
                parts = found.sorted { $0.name < $1.name }
            } else {
                throw Failure.notRegularFile
            }
            try write(parts, to: destination)
        } catch {
            try? files.removeItem(at: destination)
            throw error
        }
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
