import EchoelCore
import Foundation

/// Local browser files only. Called on a worker, never on a render thread.
enum BrowserImport {
    /// Bind transient rows and measurements to the file, including equal-size replacements.
    static func fileKey(_ url: URL) -> String? {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.query == nil, url.fragment == nil,
              let info = try? FileManager.default.attributesOfItem(atPath: url.path),
              info[.type] as? FileAttributeType == .typeRegular,
              let size = info[.size] as? NSNumber, let date = info[.modificationDate] as? Date,
              let volume = info[.systemNumber] as? NSNumber, let inode = info[.systemFileNumber] as? NSNumber else {
            return nil
        }
        return "\(url.standardizedFileURL.path)|\(volume)|\(inode)|\(size)|\(date.timeIntervalSince1970)"
    }

    /// The caller has explicitly confirmed this one browser copy. Never remove recursively.
    static func removeImport(_ item: MediaBrowser.Item, from folder: URL) -> Bool {
        guard item.origin == .imported, let url = item.location, folder.isFileURL,
              !url.pathComponents.contains(".."), !url.path.utf8.contains(0),
              url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path,
              let info = try? FileManager.default.attributesOfItem(atPath: folder.path),
              info[.type] as? FileAttributeType == .typeDirectory,
              let key = fileKey(url), item.id == "imported/\(key)" else { return false }
        let dir = open(folder.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard dir >= 0 else { return false }
        defer { _ = close(dir) }
        let name = url.lastPathComponent
        var entry = stat()
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              fstatat(dir, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              entry.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), entry.st_nlink == 1,
              fileKey(url) == key else { return false }
        return unlinkat(dir, name, 0) == 0
    }
}
