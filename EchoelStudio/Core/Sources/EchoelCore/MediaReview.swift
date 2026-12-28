import Foundation

extension MediaBrowser {
    /// A page of the user's Samples folder, not a second sound index. Check the path before
    /// opening audio. An unreadable header never consumes a place or moves the next page.
    public struct SampleWindow: Equatable, Sendable {
        public static let limit = 2_000
        public let search: String
        public let page: Int
        public init(search: String = "", page: Int = 0) {
            self.search = search.trimmingCharacters(in: .whitespacesAndNewlines)
            self.page = min(max(0, page), Int.max / Self.limit - 1)
        }

        public func read(in folder: URL, cancelled: () -> Bool, isAudio: (URL) -> Bool,
                         header: (URL) -> (seconds: Double, rate: Double)?) -> (items: [Item], capped: Bool) {
            SamplePages().read(self, in: folder, cancelled: cancelled, isAudio: isAudio, header: header)
        }
    }

    /// One browser owns this non-Sendable cursor on its scan actor. Only an adjacent forward
    /// request with the same folder and filter may use it. Keep one lookahead URL, no page cache.
    public final class SamplePages {
        private struct Folder: Equatable {
            let path: String
            let device: UInt64
            let inode: UInt64
            let modified: Date
            init?(_ url: URL) {
                guard url.isFileURL, (url.host ?? "").isEmpty, url.query == nil, url.fragment == nil,
                      let info = try? FileManager.default.attributesOfItem(atPath: url.path),
                      info[.type] as? FileAttributeType == .typeDirectory,
                      let volume = info[.systemNumber] as? NSNumber, let file = info[.systemFileNumber] as? NSNumber,
                      let date = info[.modificationDate] as? Date else { return nil }
                path = url.resolvingSymlinksInPath().standardizedFileURL.path
                device = volume.uint64Value
                inode = file.uint64Value
                modified = date
            }
        }

        private struct Cursor {
            let folder: Folder
            let next: SampleWindow
            let enumerator: FileManager.DirectoryEnumerator
            let lookahead: URL
        }
        private var cursor: Cursor?

        public init() {}

        public func read(_ window: SampleWindow, in folder: URL, cancelled: () -> Bool, isAudio: (URL) -> Bool,
                         header: (URL) -> (seconds: Double, rate: Double)?) -> (items: [Item], capped: Bool) {
            let previous = cursor
            cursor = nil
            guard !cancelled(), let root = Folder(folder) else { return ([], false) }
            let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
            let requested = Set(keys)
            let rootParts = MediaBrowser.folderParts(folder)
            let walker: FileManager.DirectoryEnumerator
            var first: URL?
            var skip = 0
            if let previous, previous.folder == root, previous.next == window {
                walker = previous.enumerator
                // Recheck the boundary file, including its type and audio header, after the pause.
                first = URL(fileURLWithPath: previous.lookahead.path)
            } else {
                guard let fresh = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return ([], false) }
                walker = fresh
                skip = window.page * SampleWindow.limit
            }
            var items: [Item] = []
            let words = searchWords(window.search)
            while !cancelled() {
                guard let url = first ?? (walker.nextObject() as? URL) else { break }
                first = nil
                guard isAudio(url), let values = try? url.resourceValues(forKeys: requested),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      let path = MediaBrowser.samplesFolder(of: url, rootParts: rootParts) else { continue }
                let name = url.deletingPathExtension().lastPathComponent
                let origin = Origin.samples(folder: path)
                guard (words.isEmpty || MediaBrowser.matches(name + " " + origin.title, words: words)),
                      !cancelled(), let info = header(url), info.rate.isFinite, info.rate > 0,
                      info.seconds.isFinite, info.seconds >= 0 else { continue }
                if cancelled() { return ([], false) }
                if skip > 0 { skip -= 1; continue }
                guard items.count < SampleWindow.limit else {
                    if Folder(folder) == root {
                        cursor = Cursor(folder: root, next: SampleWindow(search: window.search, page: window.page + 1),
                                        enumerator: walker, lookahead: url)
                    }
                    return (items, true)
                }
                let key = url.resolvingSymlinksInPath().standardizedFileURL.path
                items.append(Item(id: "samples:" + key, name: name, kind: .audio, origin: origin, location: url,
                                  duration: info.seconds, sampleRate: info.rate))
            }
            return cancelled() ? ([], false) : (items, false)
        }
    }

    /// Virtual organization. Rules live only in this browser session. They use the existing
    /// search, tags and measured readings every time the displayed list changes.
    public struct Rule: Equatable, Sendable {
        public let query: String
        public let kind: Kind?
        public let category: Category?
        public let sort: Sort
        public let window: SampleWindow
        public init(query: String, kind: Kind?, category: Category?, sort: Sort, window: SampleWindow) {
            self.query = query
            self.kind = kind
            self.category = kind == nil || kind == .audio ? category : nil
            self.sort = sort
            self.window = window
        }
        public func apply(to items: [Item], analysis: [String: Analysis]) -> [Item] {
            MediaBrowser.shown(items, kind: kind, query: query, sort: sort, category: category, analysis: analysis)
        }
    }

    public struct Copies: Sendable {
        public let ids: Set<String>
        public let unavailable: Int
    }

    /// Compare a single chosen file with the loaded page. No similarity scores, no automatic
    /// deletions, no writes. A second reference to the same path is not a second copy.
    public static func copies(of original: URL, among files: [(id: String, url: URL)]) throws -> Copies {
        func size(_ file: URL) throws -> UInt64 {
            guard file.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let bytes = attributes[.size] as? NSNumber else { throw CocoaError(.fileReadUnknown) }
            return bytes.uint64Value
        }
        try Task.checkCancellation()
        let initial = try MediaFileCopy.revision(of: original)
        var seen = Set([original.standardizedFileURL.path])
        var ids = Set<String>()
        var unavailable = 0
        for file in files {
            try Task.checkCancellation()
            guard seen.insert(file.url.standardizedFileURL.path).inserted else { continue }
            do {
                guard try size(file.url) == initial.size else { continue }
                if try MediaFileCopy.identical(original, file.url) { ids.insert(file.id) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                unavailable += 1
            }
        }
        try Task.checkCancellation()
        guard try MediaFileCopy.revision(of: original) == initial else { throw MediaFileCopy.Failure.changed }
        return Copies(ids: ids, unavailable: unavailable)
    }
}
