import EchoelCore
import Foundation
#if os(iOS)
import EchoelDSP
import EchoelEngine
#endif

/// A user-started disk check. No access to song folders, routes, microphones or the network.
/// The iPhone uses a private, disconnected preview player. Linux checks only file operations.
/// External providers, connected drives and a real share require separate, deliberate checks.
enum MediaFileCheck {
    enum Failure: Error { case listing, preview, copies, archive, pause, resume, removal, conflict }
    private static let frames = 131_072
    private static let rate = 48_000.0

    static func run() throws -> UInt64 {
        try Task.checkCancellation()
        #if os(iOS)
        guard !Thread.isMainThread else { throw Failure.listing }
        #endif
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        do {
            let count = try check(in: root)
            try fm.removeItem(at: root)
            return count
        } catch {
            try? fm.removeItem(at: root)
            throw error
        }
    }

    #if os(iOS)
    /// Two isolated impulses identify the channel order and level. The player has no audio route.
    private static func checkPreview(_ url: URL) throws {
        let buffer = try AudioFileImport.decode(url, maximumSeconds: 3, maximumFrames: frames, maximumValues: 2 * frames)
        guard buffer.channelCount == 2, buffer.frameCount == frames, buffer.sampleRate == rate else {
            throw Failure.preview
        }
        try Task.checkCancellation()
        let player = PreviewPlayer()
        let take = player.play(buffer)
        guard player.isPlaying(take) else { throw Failure.preview }
        var left = [Float](repeating: 0, count: 1024)
        var right = [Float](repeating: 0, count: 1024)
        player.render(left: &left, right: &right, frames: 1024, outputRate: rate)
        let peak = PreviewPlayer.level * 0.125
        guard abs(left[384] - peak) < 0.0001, abs(right[640] + peak) < 0.0001,
              abs(left[640]) < 0.0001, abs(right[384]) < 0.0001 else { throw Failure.preview }
        player.stop()
        player.render(left: &left, right: &right, frames: 1024, outputRate: rate)
        guard !player.isPlaying(take), player.heldTakes == 0 else { throw Failure.preview }
    }
    #endif

    private static func check(in root: URL) throws -> UInt64 {
        let fm = FileManager.default
        #if os(iOS)
        let ext = "wav"
        var l = [Float](repeating: 0, count: frames)
        var r = [Float](repeating: 0, count: frames)
        l[384] = 0.125
        r[640] = -0.125
        var original = WAVFile.data(left: l, right: r, sampleRate: rate, bitDepth: .sixteen)
        #else
        let ext = "bin"
        var original = Data(repeating: 19, count: frames * 4 + 44)
        #endif
        guard original.count > 524_288 else { throw Failure.pause }
        let files = ["Take A", "Take B", "Take C"].map { root.appendingPathComponent($0).appendingPathExtension(ext) }
        try Task.checkCancellation()
        try original.write(to: files[0])
        try original.write(to: files[1])
        original[original.count - 1] ^= 1
        try original.write(to: files[2])
        try Task.checkCancellation()
        let pages = MediaBrowser.SamplePages()
        let window = MediaBrowser.SampleWindow(search: "take")
        var interrupted = false
        let cancelled = pages.read(window, in: root, cancelled: { interrupted || Task.isCancelled },
                                   isAudio: { $0.pathExtension == ext }) { _ in
            interrupted = true
            return (1, rate)
        }
        try Task.checkCancellation()
        guard interrupted, cancelled.items.isEmpty, !cancelled.capped else { throw Failure.listing }
        let page = pages.read(window, in: root, cancelled: { Task.isCancelled },
                              isAudio: { $0.pathExtension == ext }) { url in
            #if os(iOS)
            guard let h = try? AudioFileImport.header(of: url), h.frameCount == frames, h.channels == 2,
                  h.sampleRate == rate else { return nil }
            return (Double(h.frameCount) / h.sampleRate, h.sampleRate)
            #else
            return (Double(frames) / rate, rate)
            #endif
        }
        try Task.checkCancellation()
        let rule = MediaBrowser.Rule(query: "Take B", kind: .audio, category: nil, sort: .name, window: .init())
        let all = MediaBrowser.Rule(query: "", kind: nil, category: nil, sort: .name, window: .init())
        guard page.items.count == 3, rule.apply(to: page.items, analysis: [:]).map(\.name) == ["Take B"],
              all.apply(to: page.items, analysis: [:]).map(\.name) == ["Take A", "Take B", "Take C"] else {
            throw Failure.listing
        }
        #if os(iOS)
        try checkPreview(files[0])
        #endif
        let paths = files.map { (id: $0.lastPathComponent, url: $0) }
        let matches = try MediaBrowser.copies(of: files[0], among: paths)
        guard matches.ids == [files[1].lastPathComponent], matches.unavailable == 0 else { throw Failure.copies }
        let zip = root.appendingPathComponent("Pack.zip")
        try ZipArchive.archive([("Folder/Take.bin", Data([1, 2]))]).write(to: zip)
        guard try ZipArchive.contents(of: zip).map(\.path) == ["Folder/Take.bin"],
              !fm.fileExists(atPath: root.appendingPathComponent("Folder").path) else { throw Failure.archive }
        let destination = root.appendingPathComponent("Output")
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        let ticket = UUID()
        var saved: UInt64 = 0
        do {
            try MediaFileCopy.run(from: files[0], into: destination, ticket: ticket) { phase, done, count in
                if phase == .copying, done > 0, done < count { saved = done; throw CancellationError() }
            }
            throw Failure.pause
        } catch is CancellationError { try Task.checkCancellation() }
        let target = destination.appendingPathComponent(files[0].lastPathComponent)
        guard saved == 524_288, !fm.fileExists(atPath: target.path) else { throw Failure.pause }
        let other = UUID()
        let damaged = destination.appendingPathComponent(MediaFileCopy.partialName(other))
        let wrong = Data([0, 0, 0])
        try wrong.write(to: damaged)
        do {
            try MediaFileCopy.run(from: files[0], into: destination, ticket: other)
            throw Failure.conflict
        } catch MediaFileCopy.Failure.changed {}
        guard try Data(contentsOf: damaged) == wrong, !fm.fileExists(atPath: target.path) else { throw Failure.conflict }
        let reused = try MediaFileCopy.run(from: files[0], into: destination, ticket: ticket)
        do {
            try MediaFileCopy.run(from: files[0], into: destination, ticket: UUID())
            throw Failure.conflict
        } catch MediaFileCopy.Failure.alreadyExists {}
        guard reused == saved, try MediaFileCopy.identical(files[0], target) else { throw Failure.resume }
        try Task.checkCancellation()
        // The confirmation belongs to the exact file seen by the browser. A same-name
        // replacement must survive even if it has exactly the same bytes and time.
        let keptFile = destination.appendingPathComponent("Saved").appendingPathExtension(ext)
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: target.path)
        func imported() throws -> MediaBrowser.Item {
            guard let key = BrowserImport.fileKey(target) else { throw Failure.removal }
            return MediaBrowser.Item(id: "imported/\(key)", name: "Take", kind: .audio,
                                     origin: .imported, location: target)
        }
        let old = try imported()
        try fm.moveItem(at: target, to: keptFile)
        try fm.copyItem(at: keptFile, to: target)
        try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: target.path)
        guard !BrowserImport.removeImport(old, from: destination),
              fm.fileExists(atPath: target.path) else { throw Failure.removal }
        let current = try imported()
        guard !BrowserImport.removeImport(current, from: root),
              BrowserImport.removeImport(current, from: destination),
              !fm.fileExists(atPath: target.path),
              try MediaFileCopy.identical(files[0], keptFile) else { throw Failure.removal }
        return reused
    }
}
