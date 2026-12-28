import Foundation

/// A local byte copy for a user-selected folder. Run on a utility task. Never opens
/// the final file for writing. The app keeps the random ticket until publication.
public enum MediaFileCopy {
    public enum Failure: Error { case unsafeItem, alreadyExists, changed, busy, cannotPublish }
    public enum Phase: Sendable { case checking, copying, verifying }
    public typealias Progress = (Phase, UInt64, UInt64) throws -> Void
    private static let block = 512 * 1_024

    public static func partialName(_ ticket: UUID) -> String { "Echoel-\(ticket.uuidString).part" }

    /// Byte equality, independent of file name and of the perceptual sound fingerprint.
    public static func identical(_ lhs: URL, _ rhs: URL) throws -> Bool {
        try Task.checkCancellation()
        let left = try input(lhs)
        defer { try? left.close() }
        let right = try input(rhs)
        defer { try? right.close() }
        let a = try snapshot(left)
        let b = try snapshot(right)
        guard a.size == b.size else { return false }
        // Exports often share long openings. Read disjoint edges first and then the entire
        // middle. An exact match still reads each byte once, even at block boundaries.
        let edge: UInt64 = a.size > UInt64(block) ? 4096 : 0
        if edge > 0 {
            guard try equalPrefix(left, right, count: edge, phase: .verifying, progress: { _, _, _ in }) else {
                return false
            }
            try left.seek(toOffset: a.size - edge)
            try right.seek(toOffset: a.size - edge)
            guard try equalPrefix(left, right, count: edge, phase: .verifying, progress: { _, _, _ in }) else {
                return false
            }
            try left.seek(toOffset: edge)
            try right.seek(toOffset: edge)
        }
        guard try equalPrefix(left, right, count: a.size - 2 * edge, phase: .verifying,
                              progress: { _, _, _ in }) else { return false }
        try confirm(left, at: lhs, was: a)
        try confirm(right, at: rhs, was: b)
        return true
    }

    /// Returns the number of bytes reused. A pause or failure leaves the part in
    /// place. No append is attempted until every pre-existing byte has matched.
    @discardableResult
    public static func run(from source: URL, into folder: URL, ticket: UUID,
                           progress: Progress = { _, _, _ in }) throws -> UInt64 {
        try Task.checkCancellation()
        let read = try input(source)
        defer { try? read.close() }
        let before = try snapshot(read)
        let name = source.lastPathComponent
        let part = partialName(ticket)
        guard safePath(folder), name != part, !name.isEmpty, !name.contains("/"),
              name != ".", name != ".." else { throw Failure.unsafeItem }
        let dir = open(folder.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard dir >= 0 else { throw Failure.unsafeItem }
        defer { _ = close(dir) }
        var target = stat()
        guard fstatat(dir, name, &target, AT_SYMLINK_NOFOLLOW) == -1, errno == ENOENT else {
            throw Failure.alreadyExists
        }
        try Task.checkCancellation()
        let flags = O_RDWR | O_APPEND | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW
        var fd = openat(dir, part, flags | O_CREAT | O_EXCL, 0o600)
        if fd < 0 && errno == EEXIST { fd = openat(dir, part, flags) }
        guard fd >= 0 else { throw Failure.unsafeItem }
        let write = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? write.close() }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
        let existing = try snapshot(write)
        guard existing.size <= before.size,
              try equalPrefix(read, write, count: existing.size, phase: .checking, progress: progress),
              try snapshot(write) == existing else { throw Failure.changed }
        try Task.checkCancellation()
        var done = existing.size
        while done < before.size {
            try Task.checkCancellation()
            let amount = try withBlock {
                let data = try next(read, remaining: before.size - done)
                try Task.checkCancellation()
                // An advisory lock alone does not stop another app from renaming or
                // relinking the part. Stop at this block if its identity changed.
                guard try snapshot(read) == before else { throw Failure.changed }
                try checkPart(dir: dir, name: part, original: existing, expected: done)
                try write.write(contentsOf: data)
                return data.count
            }
            done += UInt64(amount)
            try progress(.copying, done, before.size)
        }
        try Task.checkCancellation()
        try write.synchronize()
        try Task.checkCancellation()
        let written = try snapshot(write)
        guard written.size == before.size else { throw Failure.changed }
        if existing.size == before.size {
            // A pause during verification left the entire file. The prefix comparison
            // just read it in full. No byte was appended, so no second pass is needed.
            guard existing == written else { throw Failure.changed }
        } else {
            try write.seek(toOffset: 0)
            try read.seek(toOffset: 0)
            guard try equalPrefix(read, write, count: written.size, phase: .verifying, progress: progress) else {
                throw Failure.changed
            }
        }
        try confirm(read, at: source, was: before)
        try confirm(write, at: folder.appendingPathComponent(part), was: written)
        try checkPart(dir: dir, name: part, original: existing, expected: written.size)
        try Task.checkCancellation()
        // The publish operation itself must fail if anyone claimed the name after our check.
        #if canImport(Darwin)
        guard renameatx_np(dir, part, dir, name, UInt32(RENAME_EXCL)) == 0 else { throw Failure.cannotPublish }
        #else
        guard linkat(dir, part, dir, name, 0) == 0 else { throw Failure.cannotPublish }
        guard unlinkat(dir, part, 0) == 0 else { throw Failure.cannotPublish }
        #endif
        return existing.size
    }

    private static func checkPart(dir: Int32, name: String, original: Revision, expected: UInt64) throws {
        var entry = stat()
        guard fstatat(dir, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              entry.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), entry.st_nlink == 1,
              UInt64(truncatingIfNeeded: entry.st_dev) == original.device,
              UInt64(entry.st_ino) == original.inode, entry.st_size >= 0,
              UInt64(entry.st_size) == expected else { throw Failure.changed }
    }

    private static func equalPrefix(_ source: FileHandle, _ other: FileHandle, count: UInt64,
                                    phase: Phase, progress: Progress) throws -> Bool {
        var offset: UInt64 = 0
        while offset < count {
            try Task.checkCancellation()
            let matched = try withBlock {
                let a = try next(source, remaining: count - offset)
                let b = try next(other, remaining: count - offset)
                return a == b ? a.count : 0
            }
            guard matched > 0 else { return false }
            offset += UInt64(matched)
            try progress(phase, offset, count)
        }
        return true
    }

    // Bound the lifetime of bridged NSData buffers even inside a long-running task.
    private static func withBlock(_ body: () throws -> Int) rethrows -> Int {
        #if canImport(ObjectiveC)
        return try autoreleasepool(invoking: body)
        #else
        return try body()
        #endif
    }

    private static func next(_ handle: FileHandle, remaining: UInt64) throws -> Data {
        let amount = Int(min(remaining, UInt64(block)))
        guard let data = try handle.read(upToCount: amount), data.count == amount else { throw Failure.changed }
        return data
    }

    /// Only these two Darwin aliases are interchangeable. Never resolve arbitrary
    /// links on the main thread when matching a folder selection to a partial copy.
    public static func selectionPath(_ path: String) -> String {
        #if canImport(Darwin)
        if path.hasPrefix("/private/var/") || path.hasPrefix("/private/tmp/") {
            return String(path.dropFirst("/private".count))
        }
        #endif
        return path
    }

    private static func safePath(_ url: URL) -> Bool {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil, url.path.hasPrefix("/"),
              !url.path.utf8.contains(0), !url.pathComponents.contains("..") else { return false }
        let path = url.path
        let resolved = url.resolvingSymlinksInPath().path
        return selectionPath(path) == selectionPath(resolved)
    }

    static func input(_ url: URL) throws -> FileHandle {
        guard safePath(url) else { throw Failure.unsafeItem }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.unsafeItem }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    static func revision(of url: URL) throws -> Revision {
        try Task.checkCancellation()
        let current = try input(url)
        defer { try? current.close() }
        return try snapshot(current)
    }

    struct Revision: Equatable, Sendable {
        let device: UInt64
        let inode: UInt64
        let size: UInt64
        let seconds: Int64
        let nanos: Int64
        let changedSeconds: Int64
        let changedNanos: Int64
    }

    static func snapshot(_ handle: FileHandle) throws -> Revision {
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_size >= 0, info.st_nlink == 1 else {
            throw Failure.unsafeItem
        }
        #if canImport(Darwin)
        let date = info.st_mtimespec
        let changed = info.st_ctimespec
        #else
        let date = info.st_mtim
        let changed = info.st_ctim
        #endif
        return Revision(device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(info.st_ino),
                        size: UInt64(info.st_size), seconds: Int64(date.tv_sec), nanos: Int64(date.tv_nsec),
                        changedSeconds: Int64(changed.tv_sec), changedNanos: Int64(changed.tv_nsec))
    }

    static func confirm(_ handle: FileHandle, at url: URL, was old: Revision) throws {
        let current = try input(url)
        defer { try? current.close() }
        guard try snapshot(handle) == old, try snapshot(current) == old else { throw Failure.changed }
    }
}
