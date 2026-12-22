import EchoelCore
import EchoelDSP
import EchoelEngine
import EchoelHost
import Foundation
import Observation
import UniformTypeIdentifiers

/// What the media browser reads from the device (Recovery 7): the files of the other songs in the
/// library and the files picked into the browser, both read off the main thread; and listening to
/// one of them through the engine's `PreviewPlayer`, decoded off the main and the render thread.
/// The open song's own files are not kept here — the browser reads them from the store, so an
/// edit shows at once. Local only: nothing here asks a network.
@MainActor
@Observable
final class MediaBrowserModel {
    /// The longest stretch of a file the browser decodes to listen to: half a minute is enough to
    /// judge a sound and costs at most a few megabytes, whatever the file's length.
    nonisolated static let listeningSeconds: Double = 30

    private(set) var indexRevision = 0

    /// The files of the library's other songs and the imported ones, as last read.
    private(set) var items: [MediaBrowser.Item] = []
    private(set) var isLoading = false
    /// The item being heard, and the take the player knows it by.
    private(set) var listening: (id: String, take: UInt64)?
    /// Why the last action did nothing, in a sentence; nil when it worked.
    var message: String?

    struct SoundReading: Sendable {
        let pitch: SamplePitch.Reading?
        let bpm: Double?
        let fingerprint: SoundFingerprint?
    }

    private(set) var isIndexing = false
    private var indexGeneration = 0
    private(set) var readings: [String: SoundReading] = [:]
    /// File revisions, shared across browser presentations. Holds descriptions only.
    private static var fileReadings: [String: SoundReading] = [:]
    @ObservationIgnored private var preferredItem: String?

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var listenTask: Task<Void, Never>?

    /// Where files picked into the browser stay until the musician removes them: the app's own
    /// support folder, never a song package.
    nonisolated static var importFolder: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Browser Imports", isDirectory: true)
    }

    /// The Samples folder: Files › Echoelmusic › Samples, where the musician keeps sample folders of
    /// their own. The browser lists its sounds, subfolders included, to hear and to place, and never
    /// changes or removes a file there.
    nonisolated static var samplesFolder: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent(MediaBrowser.samplesFolderName, isDirectory: true)
    }

    /// The most sounds the Samples folder lists, so a very large folder cannot stall the browser.
    nonisolated static let samplesLimit = 2_000

    /// Whether the Samples folder held more sounds than the browser lists.
    private(set) var samplesCapped = false

    // MARK: - Reading

    /// Reads the library's songs other than `current`, the Samples folder and the imported files,
    /// off the main thread. The Samples folder is made the first time, so the Files app shows it.
    func reload(songs: [ProjectLibrary.Entry], current: URL?) {
        loadTask?.cancel()
        isLoading = true
        let open = current?.standardizedFileURL.path
        let packages = songs.filter { $0.url.standardizedFileURL.path != open }.map { (url: $0.url, name: $0.name) }
        let folder = Self.importFolder
        let samples = Self.samplesFolder
        if let samples { try? FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true) }
        let stop = WalkStop()
        loadTask = Task { [weak self] in
            // A detached task does not see this task's cancellation: a newer reload stops the walk
            // through `stop`, so walks over a large Samples folder never pile up.
            let found = await withTaskCancellationHandler {
                await Task.detached(priority: .userInitiated) { () -> (items: [MediaBrowser.Item], capped: Bool) in
                    var all: [MediaBrowser.Item] = []
                    for package in packages {
                        if Task.isCancelled { return (all, false) }
                        let document = package.url.appendingPathComponent(ProjectLibrary.documentName)
                        guard let data = try? Data(contentsOf: document), let project = try? ProjectCodec.decode(data) else { continue }
                        all += MediaBrowser.items(of: project, origin: .library(song: package.name), package: package.url)
                    }
                    var capped = false
                    if let samples {
                        let listed = Self.samplesItems(in: samples, stop: stop)
                        all += listed.items
                        capped = listed.capped
                    }
                    if let folder { all += await Self.importedItems(in: folder) }
                    return (all, capped)
                }.value
            } onCancel: {
                stop.request()
            }
            guard let self, !Task.isCancelled, !stop.isRequested else { return }
            self.indexRevision += 1
            self.items = found.items
            self.samplesCapped = found.capped
            self.isLoading = false
        }
    }

    /// The sounds in the Samples folder and its subfolders, measured from their headers, at most
    /// `samplesLimit` of them. Synchronous on purpose: a directory enumerator may not be walked
    /// from an async context.
    nonisolated private static func samplesItems(in folder: URL, stop: WalkStop) -> (items: [MediaBrowser.Item], capped: Bool) {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            return ([], false)
        }
        var items: [MediaBrowser.Item] = []
        while let next = walker.nextObject() {
            if stop.isRequested { return (items, false) }
            guard let url = next as? URL, kind(of: url) == .audio,
                  let subfolder = MediaBrowser.samplesFolder(of: url, in: folder) else { continue }
            // Only what plays: a pack's MIDI files count as audio by type but hold no sound.
            guard let header = try? AudioFileImport.header(of: url), header.sampleRate > 0 else { continue }
            if items.count >= samplesLimit { return (items, true) }
            let path = url.resolvingSymlinksInPath().standardizedFileURL.path
            items.append(MediaBrowser.Item(id: "samples:" + path, name: url.deletingPathExtension().lastPathComponent,
                                           kind: .audio, origin: .samples(folder: subfolder), location: url,
                                           duration: Double(header.frameCount) / header.sampleRate,
                                           sampleRate: header.sampleRate))
        }
        return (items, false)
    }

    /// The files in the import folder that are a sound, a video or a picture, measured from their
    /// headers. A file nothing can read is listed without a length, never with one made up.
    nonisolated private static func importedItems(in folder: URL) async -> [MediaBrowser.Item] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        var items: [MediaBrowser.Item] = []
        for url in urls {
            guard let kind = kind(of: url) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            var duration: Double?
            var rate: Double?
            switch kind {
            case .audio:
                if let header = try? AudioFileImport.header(of: url), header.sampleRate > 0 {
                    duration = Double(header.frameCount) / header.sampleRate
                    rate = header.sampleRate
                }
            case .video:
                if let file = try? await VideoFileImport.describe(url, id: MediaID(), name: name, path: "Media/x") {
                    duration = file.duration
                }
            case .image:
                break
            }
            items.append(MediaBrowser.Item(id: "imported/\(url.lastPathComponent)", name: name, kind: kind,
                                           origin: .imported, location: url, duration: duration, sampleRate: rate))
        }
        return items
    }

    /// What a file is by its type: a sound, a video, a picture, or nothing the browser lists.
    nonisolated static func kind(of url: URL) -> MediaBrowser.Kind? {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return nil }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .movie) { return .video }
        if type.conforms(to: .image) { return .image }
        return nil
    }

    // MARK: - Local sound index

    struct SoundJob: Sendable {
        let id: String
        let url: URL?
        let loaded: SampleBuffer?
        let duration: Double?
    }

    /// One analysis worker for the visible browser. A tap moves a file to the head of the
    /// remaining queue. Leaving the browser cancels the task, including its current analysis.
    func index(_ jobs: [SoundJob]) async {
        indexGeneration += 1
        let generation = indexGeneration
        isIndexing = !jobs.isEmpty
        defer { if indexGeneration == generation { isIndexing = false } }
        var pending: [String: SoundJob] = [:]
        for job in jobs { pending[job.id] = job }
        var ordered = jobs.makeIterator()
        var batch: [String: SoundReading] = [:]
        readings.removeAll()
        while !Task.isCancelled, !pending.isEmpty {
            let next: SoundJob?
            if let id = preferredItem, let preferred = pending.removeValue(forKey: id) {
                next = preferred
            } else {
                guard let job = ordered.next() else { break }
                next = pending.removeValue(forKey: job.id)
            }
            guard let job = next else { continue }
            let key = await Task.detached(priority: .utility) { job.url.flatMap(Self.fileKey) }.value
            guard !Task.isCancelled else { return }
            let result: SoundReading
            if let key, let cached = Self.fileReadings[key] {
                result = cached
            } else {
                let work = Task.detached(priority: .utility) {
                    Self.measure(job)
                }
                let measured = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled else { return }
                guard let measured else { continue }
                result = measured
                if let key {
                    if Self.fileReadings.count >= 4096 { Self.fileReadings.removeAll(keepingCapacity: true) }
                    Self.fileReadings[key] = result
                }
            }
            batch[job.id] = result
            if readings.isEmpty || batch.count >= 8 || preferredItem == job.id {
                readings.merge(batch) { _, new in new }
                batch.removeAll(keepingCapacity: true)
            }
        }
        if !Task.isCancelled { readings.merge(batch) { _, new in new } }
    }

    nonisolated private static func measure(_ job: SoundJob) -> SoundReading? {
        guard !Task.isCancelled, let buffer = job.loaded ?? job.url.flatMap({
            decodeOpening(of: $0, seconds: listeningSeconds)
        }) else { return nil }
        let pitch = SamplePitch.reading(of: buffer)
        guard !Task.isCancelled else { return nil }
        let duration = job.duration ?? Double(buffer.frameCount) / buffer.sampleRate
        let bpm = duration >= TempoDetector.minimumSeconds
            ? TempoDetector.detect(buffer, mediaDurationSeconds: duration, isCancelled: { Task.isCancelled })?.bpm : nil
        guard !Task.isCancelled else { return nil }
        let fingerprint = SoundFingerprint.measure(buffer, isCancelled: { Task.isCancelled })
        guard !Task.isCancelled else { return nil }
        return SoundReading(pitch: pitch, bpm: bpm, fingerprint: fingerprint)
    }

    /// A file's identity for the cache: its path, size and date, so a changed file is measured again.
    nonisolated static func fileKey(_ url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
        let date = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(url.standardizedFileURL.path)|\(size)|\(date)"
    }

    // MARK: - Importing into the browser

    /// Copies a picked file (the picker's own copy) into the import folder, then reads it.
    func importFile(_ source: URL, songs: [ProjectLibrary.Entry], current: URL?) {
        guard let folder = Self.importFolder else {
            message = "There is no place on this device to keep the file."
            return
        }
        guard Self.kind(of: source) != nil else {
            message = "This file is not a sound, a video or a picture."
            return
        }
        Task { [weak self] in
            let copied = await Task.detached(priority: .userInitiated) { () -> Bool in
                let fm = FileManager.default
                do {
                    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                    try fm.copyItem(at: source, to: Self.freeName(for: source, in: folder))
                    return true
                } catch {
                    return false
                }
            }.value
            guard let self else { return }
            if copied {
                self.message = nil
                self.reload(songs: songs, current: current)
            } else {
                self.message = "Could not keep the file. Try again."
            }
        }
    }

    /// `source`'s name in `folder`, numbered when it is taken: "Kick.wav", "Kick 2.wav".
    nonisolated static func freeName(for source: URL, in folder: URL) -> URL {
        let ext = source.pathExtension
        let stem = source.deletingPathExtension().lastPathComponent
        let base = stem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "File" : String(stem.prefix(Names.maximumLength))
        func named(_ text: String) -> URL {
            let url = folder.appendingPathComponent(text)
            return ext.isEmpty ? url : url.appendingPathExtension(ext)
        }
        var candidate = named(base)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = named("\(base) \(number)")
            number += 1
        }
        return candidate
    }

    /// Takes an imported file out of the browser: only its own copy, never a song's file.
    func remove(_ item: MediaBrowser.Item, songs: [ProjectLibrary.Entry], current: URL?) {
        guard item.origin == .imported, let url = item.location, let folder = Self.importFolder,
              url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path else { return }
        try? FileManager.default.removeItem(at: url)
        reload(songs: songs, current: current)
    }

    // MARK: - Listening

    /// Plays `item` through `player`: the decoded buffer the song already holds, or the first half
    /// minute of the file at `url`, decoded off the main thread first. A file already heard stops.
    func listen(_ item: MediaBrowser.Item, url: URL?, loaded: SampleBuffer?, player: PreviewPlayer,
                mayPlayAfterDecode: @escaping @MainActor () -> Bool = { true }) {
        if listening?.id == item.id, let take = listening?.take, player.isPlaying(take) {
            stopListening(player)
            return
        }
        listenTask?.cancel()
        guard item.canListen else { return }
        preferredItem = item.id
        if let loaded {
            listening = (item.id, player.play(loaded))
            message = nil
            return
        }
        guard let url else {
            stopListening(player)
            message = "This file is not on the device."
            return
        }
        player.stop()
        listening = nil
        let id = item.id
        listenTask = Task { [weak self] in
            let decoded = await Task.detached(priority: .userInitiated) { () -> SampleBuffer? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return Self.decodeOpening(of: url, seconds: MediaBrowserModel.listeningSeconds)
            }.value
            guard let self, !Task.isCancelled else { return }
            // A picker can become stale before SwiftUI delivers its change/disappear callbacks.
            guard mayPlayAfterDecode() else {
                self.message = nil
                return
            }
            guard let decoded else {
                self.message = "This file could not be read."
                return
            }
            self.listening = (id, player.play(decoded))
            self.message = nil
        }
    }

    func stopListening(_ player: PreviewPlayer) {
        listenTask?.cancel()
        if let take = listening?.take, player.isPlaying(take) { player.stop() }
        listening = nil
    }

    /// The first `seconds` of the file at `url`, both sides kept; nil when it is unreadable or the
    /// memory is not there.
    nonisolated private static func decodeOpening(of url: URL, seconds: Double) -> SampleBuffer? {
        guard let reader = try? SampleFile.Reader(url, maximumSeconds: .infinity) else { return nil }
        let room = Swift.min(reader.frameCount, Int((seconds * reader.sampleRate).rounded(.up)))
        guard room > 0 else { return nil }
        return try? SampleBuffer(capacity: room, channels: reader.keptChannels, sampleRate: reader.sampleRate,
                                 fill: { try reader.read(sidesInto: $0) })
    }
}

/// Asked by a newer reload to stop an older walk of the Samples folder, which runs detached and
/// cannot see its task's cancellation. Read from the walk's thread, set from wherever the task is
/// cancelled.
final class WalkStop: @unchecked Sendable {
    private let lock = NSLock()
    private var requested = false

    var isRequested: Bool {
        lock.lock()
        defer { lock.unlock() }
        return requested
    }

    func request() {
        lock.lock()
        requested = true
        lock.unlock()
    }
}
