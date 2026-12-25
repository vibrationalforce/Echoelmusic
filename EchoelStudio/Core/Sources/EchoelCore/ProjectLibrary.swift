import Foundation

/// The user's songs on disk. Each song is a `.echoel` package — a folder holding
/// `project.json`, with room for audio and plugin state beside it later — so a song is one
/// item in the Files app and copies, shares and backs up as one.
///
/// Plain file I/O: callers keep it off the main thread when the song is large.
public struct ProjectLibrary: Sendable {
    public static let fileExtension = "echoel"
    public static let documentName = "project.json"
    /// The version of the document before the last write that changed it, kept beside it so a
    /// document damaged on disk — by a sync service, a full disk, a hand in the Files app — still
    /// opens as the song it was one save ago (`readRecovering`).
    public static let previousDocumentName = "project.previous.json"

    public struct Entry: Equatable, Sendable, Identifiable {
        public let url: URL
        public let name: String
        public let modified: Date
        public var id: URL { url }
    }

    public enum LibraryError: Error, Equatable, Sendable {
        case notAPackage(URL)
    }

    /// A change of case that failed half way and could not go back: the package is at `url`,
    /// under the name in between, and `underlying` is why the second step failed.
    public struct RenameStranded: Error {
        public let url: URL
        public let underlying: Error
    }

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// Every song in the directory, newest first. Folders that are not songs are skipped.
    public func list() throws -> [Entry] {
        try scan().songs
    }

    /// A package can arrive before its document. Launch may offer a demo only when
    /// there are no packages at all. Decide from the same directory read as the list.
    public func scan() throws -> (songs: [Entry], hasSongPackages: Bool) {
        let fm = FileManager.default
        let urls: [URL]
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: directory.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            throw CocoaError(.fileReadUnknown)
        }
        do {
            urls = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey],
                                               options: [.skipsHiddenFiles])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return ([], false)
        }
        let songs = urls
            .filter { $0.pathExtension == Self.fileExtension }
            .compactMap { url -> Entry? in
                let document = url.appendingPathComponent(Self.documentName)
                guard let attributes = try? fm.attributesOfItem(atPath: document.path) else { return nil }
                let modified = attributes[.modificationDate] as? Date ?? .distantPast
                return Entry(url: url, name: url.deletingPathExtension().lastPathComponent, modified: modified)
            }
            .sorted { $0.modified != $1.modified ? $0.modified > $1.modified : $0.name < $1.name }
        return (songs, urls.contains { $0.pathExtension.lowercased() == Self.fileExtension })
    }

    /// A package URL for a new song called `name` that does not exist yet: "Song", then
    /// "Song 2", "Song 3"… Characters a file name cannot hold become dashes.
    public func newURL(for name: String) -> URL {
        let base = Self.fileName(for: name)
        var candidate = directory.appendingPathComponent(base).appendingPathExtension(Self.fileExtension)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base) \(n)").appendingPathExtension(Self.fileExtension)
            n += 1
        }
        return candidate
    }

    /// Writes `project` into the package at `url`, creating it if needed. The document is
    /// replaced atomically, so a crash mid-save leaves the previous version intact. Before that,
    /// the document on disk becomes `previousDocumentName` when it opens and differs from what is
    /// written: the copy is always a song that opens, one change back. A copy that cannot be
    /// written does not stop the save — the song itself matters more than its spare.
    public func write(_ project: Project, to url: URL) throws {
        let data = try ProjectCodec.encode(project)
        let document = url.appendingPathComponent(Self.documentName)
        if FileManager.default.fileExists(atPath: document.path) {
            // Another editor may have saved a newer song since this window opened.
            // Read errors must not be interpreted as permission to replace it either.
            let old = try Self.boundedContents(of: document)
            if old != data {
                do {
                    _ = try ProjectCodec.decode(old)
                    // A recovered document must retain its own save time. Giving it the
                    // copy time hides the take recorded between the two saves.
                    let spare = url.appendingPathComponent(Self.previousDocumentName)
                    let date = try? document.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    if (try? old.write(to: spare, options: .atomic)) != nil, let date {
                        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: spare.path)
                    }
                } catch {
                    if (error as? ProjectCodec.DecodeError)?.isFromNewerBuild == true { throw error }
                    // A decode failure does not prove corruption. Preserve the exact bytes
                    // before replacing anything, even when repairing from the previous save.
                    // Share Song builds a new package and never copies these local files.
                    let original = url.appendingPathComponent("project.unreadable-\(UUID().uuidString).json")
                    try old.write(to: original, options: .withoutOverwriting)
                }
            }
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try data.write(to: document, options: .atomic)
    }

    /// Writes `project` as a new package at `target` to hand to someone: its document with the chosen recorded-body scope,
    /// and each media file the song names, read from `package` and placed at the same path. Files
    /// the song does not name (a take being recorded, an import the song let go) stay out. Returns
    /// the names of media files that are not in `package`; their entries stay in the song, which
    /// then opens without them on the other side, as it would here. Prepare the new package
    /// before moving a previous export aside. Never replace the source or one of its parents.
    /// Normal Share Song copies omit recorded body takes. A separate explicit choice can include
    /// only the reviewed phone-motion channels; no source project or recording is changed.
    public static func shareableCopy(of project: Project, mediaIn package: URL?, at proposed: URL,
                                     recordedBodyData: RecordedBodySharing = .omit) throws -> [String] {
        let files = FileManager.default
        if let package {
            let sourcePath = canonicalPath(package).lowercased() + "/"
            let targetPath = canonicalPath(proposed).lowercased() + "/"
            guard !sourcePath.hasPrefix(targetPath), !targetPath.hasPrefix(sourcePath),
                  !isSameItem(package, proposed) else { throw CocoaError(.fileWriteInvalidFileName) }
        }
        let parent = proposed.deletingLastPathComponent()
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        let earlier = identity(of: proposed)
        let target = parent.appendingPathComponent(".share-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: target, withIntermediateDirectories: false)
        do {
            try writeDocument(project.copyForSharing(recordedBodyData: recordedBodyData), to: target)
            var missing: [String] = []
            for file in project.media {
                guard let package, let source = file.url(in: package), let destination = file.url(in: target),
                      files.fileExists(atPath: source.path) else {
                    missing.append(file.name)
                    continue
                }
                // Two entries on one path share one file.
                guard !files.fileExists(atPath: destination.path) else { continue }
                try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try copySharedFile(source, to: destination)
            }
            if let package {
                for format in MPEPerformance.Format.allCases {
                    for clip in MPEPerformance.savedClips(in: project, package: package, format: format) {
                        guard let source = MPEPerformance.url(for: clip, in: package, format: format),
                              let destination = MPEPerformance.url(for: clip, in: target, format: format) else {
                            throw CocoaError(.fileReadInvalidFileName)
                        }
                        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try copySharedFile(source, to: destination)
                    }
                }
            }
            guard identity(of: proposed) == earlier else { throw CocoaError(.fileWriteFileExists) }
            if earlier != nil {
                let backup = parent.appendingPathComponent(".previous-\(UUID().uuidString)", isDirectory: true)
                try files.moveItem(at: proposed, to: backup)
                do {
                    try files.moveItem(at: target, to: proposed)
                } catch {
                    let failure = error
                    do { try files.moveItem(at: backup, to: proposed) }
                    catch { throw RenameStranded(url: backup, underlying: failure) }
                    throw failure
                }
                try? files.removeItem(at: backup)
            } else {
                try files.moveItem(at: target, to: proposed)
            }
            return missing
        } catch {
            try? files.removeItem(at: target)
            throw error
        }
    }

    /// A media path names one file. A folder at that path must never recursively
    /// export unrelated takes. Refuse changes observed while making the copy.
    private static func copySharedFile(_ source: URL, to destination: URL) throws {
        let before = try OversizeRecovery.Version(source)
        try FileManager.default.copyItem(at: source, to: destination)
        let copied = try OversizeRecovery.Version(destination)
        guard copied.item != before.item, copied.bytes == before.bytes,
              try OversizeRecovery.Version(source) == before else { throw CocoaError(.fileReadUnknown) }
    }

    private static func writeDocument(_ project: Project, to url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let data = try ProjectCodec.encode(project)
        try data.write(to: url.appendingPathComponent(documentName), options: .atomic)
    }

    public func read(_ url: URL) throws -> Project {
        let document = url.appendingPathComponent(Self.documentName)
        guard FileManager.default.fileExists(atPath: document.path) else { throw LibraryError.notAPackage(url) }
        return try ProjectCodec.decode(Self.boundedContents(of: document))
    }

    /// Reject oversized files before reading them. The file may grow after the metadata
    /// check. Never read more than the limit plus a single byte in that case either.
    static func boundedContents(of document: URL) throws -> Data {
        let attributes = try FileManager.default.attributesOfItem(atPath: document.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.intValue, size >= 0 else {
            throw CocoaError(.fileReadUnknown)
        }
        let limit = ProjectCodec.maximumDocumentBytes
        guard size <= limit else { throw ProjectCodec.DecodeError.tooLarge(bytes: size) }
        let input = try FileHandle(forReadingFrom: document)
        defer { try? input.close() }
        var data = Data()
        while let block = try input.read(upToCount: min(128 * 1024, limit + 1 - data.count)), !block.isEmpty {
            guard block.count <= limit - data.count else {
                throw ProjectCodec.DecodeError.tooLarge(bytes: data.count + block.count)
            }
            data.append(block)
        }
        return data
    }

    /// Never infer the format of an oversized document. It and its package stay where
    /// they were. A recovery edit requires an initial inventory of the private files.
    public struct OversizeRecovery: Equatable, Sendable {
        fileprivate struct Version: Equatable, Sendable {
            let item: PackageIdentity
            let bytes: UInt64
            let modified: Date
            let isFolder: Bool

            init(_ url: URL, allowingDirectory: Bool = false) throws {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                let type = attributes[.type] as? FileAttributeType
                guard type == .typeRegular || (allowingDirectory && type == .typeDirectory),
                      let file = attributes[.systemFileNumber] as? NSNumber,
                      let volume = attributes[.systemNumber] as? NSNumber,
                      let size = attributes[.size] as? NSNumber,
                      let date = attributes[.modificationDate] as? Date else {
                    throw CocoaError(.fileReadUnknown)
                }
                item = PackageIdentity(volume: volume.uint64Value, file: file.uint64Value)
                bytes = size.uint64Value
                modified = date
                isFolder = type == .typeDirectory
            }
        }

        fileprivate let folder: PackageIdentity
        fileprivate let primary: Version
        fileprivate let previous: Version
        fileprivate let contents: [String: Version]

        fileprivate func check(_ url: URL) throws {
            let root = try Version(url, allowingDirectory: true)
            guard root.isFolder, root.item == folder,
                  try Version(url.appendingPathComponent(ProjectLibrary.documentName)) == primary,
                  try Version(url.appendingPathComponent(ProjectLibrary.previousDocumentName)) == previous else {
                throw CocoaError(.fileWriteUnknown)
            }
        }

        /// Include hidden files, orphan takes, and the original MIDI 1 and MIDI 2 performances.
        /// Never follow a link, enter a special file, or walk an arbitrarily deep package.
        fileprivate static func inventory(_ root: URL) throws -> [String: Version] {
            var result: [String: Version] = [:]
            var pending = [(root, "", 0)]
            while let (folder, prefix, depth) = pending.popLast() {
                guard depth <= 32, try Version(folder, allowingDirectory: true).isFolder else {
                    throw CocoaError(.fileReadUnknown)
                }
                for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
                    if depth == 0 && name == ProjectLibrary.documentName { continue }
                    let path = prefix + name
                    guard result.count < 8192, result[path] == nil else { throw CocoaError(.fileReadUnknown) }
                    let child = folder.appendingPathComponent(name)
                    let entry = try Version(child, allowingDirectory: true)
                    result[path] = entry
                    if entry.isFolder { pending.append((child, path + "/", depth + 1)) }
                }
            }
            return result
        }
    }

    /// The entire private song, including body takes, gets a new package. The original
    /// is only a source, even if it is replaced in Files while the copy is being made.
    /// No share/export filtering, hard links, or writes into an existing destination.
    public func saveRecoveredCopy(_ project: Project, from source: URL, after recovery: OversizeRecovery)
        throws -> (url: URL, identity: PackageIdentity) {
        let files = FileManager.default
        let data = try ProjectCodec.encode(project)
        try recovery.check(source)
        let contents = try OversizeRecovery.inventory(source)
        for (path, seen) in recovery.contents {
            // A missing file can finish downloading before a retry. Existing media
            // and directory identities must still match the opened song.
            guard let now = contents[path], now.item == seen.item, now.isFolder == seen.isFolder,
                  seen.isFolder || now == seen else { throw CocoaError(.fileReadUnknown) }
        }
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: directory, create: true)
        defer { try? files.removeItem(at: staging) }
        let copy = staging.appendingPathComponent("Song", isDirectory: true)
        try files.createDirectory(at: copy, withIntermediateDirectories: false)
        // Parents before children. Copy only verified regular files, never a directory tree
        // through a single unchecked copyItem. Foundation can clone files on the same volume.
        for path in contents.keys.sorted() {
            guard let entry = contents[path] else { throw CocoaError(.fileReadUnknown) }
            let input = source.appendingPathComponent(path)
            let output = copy.appendingPathComponent(path)
            guard entry.item != recovery.primary.item,
                  try OversizeRecovery.Version(input, allowingDirectory: true) == entry else {
                throw CocoaError(.fileReadUnknown)
            }
            if entry.isFolder {
                try files.createDirectory(at: output, withIntermediateDirectories: false)
            } else {
                try files.copyItem(at: input, to: output)
                let copied = try OversizeRecovery.Version(output)
                guard copied.item != entry.item, copied.bytes == entry.bytes else { throw CocoaError(.fileWriteUnknown) }
            }
        }
        let previous = copy.appendingPathComponent(Self.previousDocumentName)
        let saved = try ProjectCodec.decode(Self.boundedContents(of: previous))
        for song in [saved, project] {
            for file in song.media {
                guard let url = file.url(in: copy), let entry = contents[file.path], !entry.isFolder,
                      try OversizeRecovery.Version(url).bytes == entry.bytes else { throw CocoaError(.fileReadUnknown) }
            }
        }
        try data.write(to: copy.appendingPathComponent(Self.documentName), options: .withoutOverwriting)
        // JSON can encode values that the reader refuses. Keep a failed edit
        // retryable rather than publishing a song that immediately falls back.
        _ = try read(copy)
        try recovery.check(source)
        guard try OversizeRecovery.inventory(source) == contents else { throw CocoaError(.fileReadUnknown) }
        let target = newURL(for: project.name + " Recovered")
        // Publish the whole package in one move. A late name collision fails the save.
        guard let identity = Self.identity(of: copy) else { throw CocoaError(.fileWriteUnknown) }
        try files.moveItem(at: copy, to: target)
        return (target, identity)
    }

    /// A song read by `readRecovering`, and whether it came from the copy kept one save back.
    public struct Recovered: Equatable, Sendable {
        public let project: Project
        public let fromPrevious: Bool
        public let oversizeRecovery: OversizeRecovery?

        init(project: Project, fromPrevious: Bool, oversizeRecovery: OversizeRecovery? = nil) {
            self.project = project
            self.fromPrevious = fromPrevious
            self.oversizeRecovery = oversizeRecovery
        }
    }

    /// Reads the song at `url`. A document from a newer build is never replaced with an
    /// earlier save. A package without a primary is not a song, copy or not. If the
    /// previous save is unusable, report the original error.
    public func readRecovering(_ url: URL) throws -> Recovered {
        do {
            return Recovered(project: try read(url), fromPrevious: false)
        } catch {
            if (error as? ProjectCodec.DecodeError)?.isFromNewerBuild == true { throw error }
            if case LibraryError.notAPackage = error { throw error }
            let previous = url.appendingPathComponent(Self.previousDocumentName)
            var recovery: OversizeRecovery?
            if case let .tooLarge(bytes) = error as? ProjectCodec.DecodeError {
                let document = url.appendingPathComponent(Self.documentName)
                guard let folder = Self.identity(of: url),
                      let primary = try? OversizeRecovery.Version(document), primary.bytes == UInt64(bytes),
                      let spare = try? OversizeRecovery.Version(previous),
                      let contents = try? OversizeRecovery.inventory(url) else { throw error }
                recovery = OversizeRecovery(folder: folder, primary: primary, previous: spare,
                                            contents: contents)
            }
            guard let data = try? Self.boundedContents(of: previous), let project = try? ProjectCodec.decode(data) else { throw error }
            try recovery?.check(url)
            return Recovered(project: project, fromPrevious: true, oversizeRecovery: recovery)
        }
    }

    /// Brings in a song from outside the library — tapped in Files, sent by AirDrop, shared from
    /// another app — and returns where it now lives. One already in the library stays where it
    /// is. Any other is read first, so a damaged file is refused before anything is copied, and
    /// then copied whole, media and all, under a free name; one in the system's `Inbox` is moved
    /// instead, so it leaves no second copy behind.
    public func adopt(_ source: URL) throws -> URL {
        guard source.pathExtension == Self.fileExtension else { throw LibraryError.notAPackage(source) }
        let folder = Self.canonicalPath(source.deletingLastPathComponent())
        if folder == Self.canonicalPath(directory) { return source }
        _ = try read(source)
        let target = newURL(for: source.deletingPathExtension().lastPathComponent)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if folder == Self.canonicalPath(directory.appendingPathComponent("Inbox")) {
            try FileManager.default.moveItem(at: source, to: target)
        } else {
            try FileManager.default.copyItem(at: source, to: target)
        }
        return target
    }

    /// One spelling per folder: no trailing slash, no `..`, symbolic links resolved (`/var` is
    /// `/private/var` on Apple systems).
    private static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Where the package at `current` goes for a song now called `name`: `current` itself when its
    /// file name already spells `name`, else the first free spelling — "Beat", "Beat 2"… — with
    /// `current` counted as free, so "Beat 2" named "Beat" stays "Beat 2" while another song holds
    /// "Beat". A spelling that differs from `current` only in case is `current` on a volume that
    /// does not tell them apart, and is returned as it is spelled: that is a change of case.
    public func renamedURL(for name: String, from current: URL) -> URL {
        let base = Self.fileName(for: name)
        for number in 1...10_000 {
            let stem = number == 1 ? base : "\(base) \(number)"
            let candidate = directory.appendingPathComponent(stem).appendingPathExtension(Self.fileExtension)
            if candidate.lastPathComponent == current.lastPathComponent { return current }
            if !FileManager.default.fileExists(atPath: candidate.path) || Self.isSameItem(candidate, current) {
                return candidate
            }
        }
        return current
    }

    /// Moves the package at `url`, media and all, to `renamedURL(for: name, from: url)` and returns
    /// where it is now; `url` itself when nothing moves. A change of case only goes through a
    /// name of its own first, so it works where the volume holds "beat" and "Beat" as one name; that
    /// name stays visible in the list, so a song caught between the two steps is never hidden. A
    /// spelling taken between the look and the move — the earlier songs' import reserves names off
    /// the main thread — is passed over for the next free one.
    public func rename(_ url: URL, to name: String) throws -> URL {
        try rename(url, to: name, moving: { try FileManager.default.moveItem(at: $0, to: $1) })
    }

    /// `rename(_:to:)` with the move in the caller's hand, so a test can fail one step of it.
    func rename(_ url: URL, to name: String, moving move: (URL, URL) throws -> Void) throws -> URL {
        guard url.pathExtension == Self.fileExtension,
              Self.canonicalPath(url.deletingLastPathComponent()) == Self.canonicalPath(directory) else {
            throw LibraryError.notAPackage(url)
        }
        let files = FileManager.default
        for _ in 0..<8 {
            let target = renamedURL(for: name, from: url)
            guard target.lastPathComponent != url.lastPathComponent else { return url }
            if target.lastPathComponent.lowercased() == url.lastPathComponent.lowercased() {
                let between = directory.appendingPathComponent(Self.betweenStem(for: url.deletingPathExtension().lastPathComponent))
                    .appendingPathExtension(Self.fileExtension)
                try move(url, between)
                do {
                    try move(between, target)
                } catch {
                    do { try move(between, url) } catch {}
                    // Ask the package, not its old name: another song may hold that name by now (the
                    // earlier songs' import reserves names off the main thread, review 006 round 3).
                    // Still under the name in between, the caller learns where it is, instead of
                    // writing into that other package.
                    guard !files.fileExists(atPath: between.path) else { throw RenameStranded(url: between, underlying: error) }
                    throw error
                }
                return target
            }
            do {
                try move(url, target)
                return target
            } catch {
                guard files.fileExists(atPath: target.path), files.fileExists(atPath: url.path) else { throw error }
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// The name a change of case passes through: the stem, " renaming " and the first eight
    /// characters of a fresh UUID, in capitals on every platform. Visible on purpose, so a song
    /// caught between the two steps is never hidden.
    static func betweenStem(for stem: String) -> String {
        "\(stem) renaming \(UUID().uuidString.prefix(8).uppercased())"
    }

    /// Whether `stem` is a name in between exactly as `rename` writes it: a song left there by a
    /// change of case that did not finish, not a name anyone chose. Only capitals count, so a name
    /// typed by hand in lower case is never taken for one (review 007 round 1).
    public static func isBetweenStem(_ stem: String) -> Bool {
        guard let marker = stem.range(of: " renaming ", options: .backwards),
              marker.lowerBound > stem.startIndex else { return false }
        let tail = stem[marker.upperBound...]
        return tail.count == 8 && tail.allSatisfy { "0123456789ABCDEF".contains($0) }
    }

    /// Two paths that name one item on disk, as one volume spells it two ways.
    private static func isSameItem(_ a: URL, _ b: URL) -> Bool {
        guard let first = identity(of: a), let second = identity(of: b) else { return false }
        return first == second
    }

    /// A package as the disk knows it: its volume and its file number, which a rename or a move
    /// within the volume keeps — in the Files app as much as here.
    public struct PackageIdentity: Equatable, Sendable {
        let volume: UInt64
        let file: UInt64
    }

    /// The identity of the item at `url`, nil when nothing is there.
    public static func identity(of url: URL) -> PackageIdentity? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let file = attributes[.systemFileNumber] as? NSNumber,
              let volume = attributes[.systemNumber] as? NSNumber else { return nil }
        return PackageIdentity(volume: volume.uint64Value, file: file.uint64Value)
    }

    /// Where an open song's package is now, after the Files app may have renamed, deleted or
    /// replaced it while the song stayed open.
    public enum Whereabouts: Equatable, Sendable {
        /// At its URL, or never written yet, so nothing can have moved it.
        case inPlace
        /// Renamed outside: the package is here now, media and all.
        case renamed(URL)
        /// Gone, and another song's package has its name now: it is written under this free name.
        case nameTaken(free: URL)
        /// Gone — deleted, or moved out of the library: the next write makes it again by its name.
        case gone
    }

    /// Where the package the open song wrote at `url` is now. `identity` is the package's as the
    /// last open or write found it; nil when the song has never been written, as a new song before
    /// its first save, which nothing can have moved (second night review, 2026-10-23). A folder
    /// without a document at `url` is the song's own — a take or an import made it again after the
    /// package was deleted — and the write that follows completes it.
    public func whereabouts(of url: URL, identity: PackageIdentity?) -> Whereabouts {
        guard let identity else { return .inPlace }
        let files = FileManager.default
        if files.fileExists(atPath: url.path) {
            guard let now = Self.identity(of: url), now != identity else { return .inPlace }
        }
        if let moved = package(identity) { return .renamed(moved) }
        if files.fileExists(atPath: url.appendingPathComponent(Self.documentName).path) {
            return .nameTaken(free: newURL(for: url.deletingPathExtension().lastPathComponent))
        }
        return .gone
    }

    /// The song package in the directory that is `identity`, under whatever name it has now: a
    /// song renamed in the Files app while it was open is found here, rather than written again
    /// under its old name without its media. Nil when no package in the directory is it — the song
    /// was deleted or moved somewhere else (audit 2026-10-23).
    public func package(_ identity: PackageIdentity) -> URL? {
        let files = FileManager.default
        guard let urls = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles]) else { return nil }
        return urls.first { url in
            url.pathExtension == Self.fileExtension && Self.identity(of: url) == identity
                && files.fileExists(atPath: url.appendingPathComponent(Self.documentName).path)
        }
    }

    /// Deletes only a direct child of this library. An external package (for example a Files
    /// import) must not be removed by an action intended for a song in the library.
    public func delete(_ url: URL) throws {
        guard url.pathExtension == Self.fileExtension,
              Self.canonicalPath(url.deletingLastPathComponent()) == Self.canonicalPath(directory) else {
            throw LibraryError.notAPackage(url)
        }
        try FileManager.default.removeItem(at: url)
    }

    /// A file name for `name`, for exports beside the library.
    public static func safeFileName(for name: String) -> String { fileName(for: name) }

    /// How the open song is titled on screen. Its file name when that is the song's own name with
    /// the number `newURL` added ("New Song 2"): every new song is "New Song" inside, so the name
    /// alone cannot tell three apart, and the Open list and the exports already go by the file.
    /// Otherwise the name inside, so a rename shows at once, before or without its package moving.
    public static func title(name: String, stem: String?) -> String {
        guard let stem else { return name }
        let base = fileName(for: name)
        guard stem.hasPrefix(base + " "), let number = Int(stem.dropFirst(base.count + 1)), number >= 2 else {
            return name
        }
        return stem
    }

    /// The most bytes a file name's stem takes in UTF-8. A file system limits a name in bytes (255),
    /// not in characters, and one character can carry many scalars — a letter with marks, an
    /// emoji with a skin tone — so a name the door accepts could be far too long for a file. 200
    /// leaves room for " 10000", a rename's " renaming 1A2B3C4D" and ".echoel" (review 006).
    static let stemByteLimit = 200

    static func fileName(for name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines).union(.controlCharacters)
        let cleaned = name.unicodeScalars.map { forbidden.contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: .whitespaces)
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        var stem = String(trimmed.prefix(100))
        while stem.utf8.count > stemByteLimit { stem.removeLast() }
        // A cut can end on a space or a dot, which a file name does not keep well.
        stem = stem.trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespaces))
        return stem.isEmpty ? "Untitled" : stem
    }
}
