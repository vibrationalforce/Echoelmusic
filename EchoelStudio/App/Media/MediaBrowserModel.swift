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

    /// One window at a time keeps the existing analysis and preview limits intact.
    @ObservationIgnored private var scan = BrowserSampleScan()
    private(set) var sampleWindow = MediaBrowser.SampleWindow()
    private(set) var copies: MediaBrowser.Copies?
    private(set) var checkingName: String?
    @ObservationIgnored private var compareTask: Task<Void, Never>?

    func clearComparison() {
        compareTask?.cancel()
        compareTask = nil
        checkingName = nil
        copies = nil
    }

    func compare(_ item: MediaBrowser.Item, source: URL, in page: [MediaBrowser.Item]) {
        clearComparison()
        message = nil
        checkingName = item.name
        let paths = page.compactMap { candidate in
            candidate.location.map { (id: candidate.id, url: $0) }
        }
        compareTask = Task { [weak self] in
            let work = Task.detached(priority: .utility) { try MediaBrowser.copies(of: source, among: paths) }
            do {
                let found = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: { work.cancel() }
                guard !Task.isCancelled else { return }
                self?.copies = found
            } catch {
                guard !Task.isCancelled else { return }
                self?.clearComparison()
                self?.message = "Could not read the original. Refresh and try again."
            }
        }
    }

    func show(_ window: MediaBrowser.SampleWindow, songs: [ProjectLibrary.Entry], current: URL?) {
        guard window != sampleWindow else { return }
        let pageOnly = !isLoading && indexRevision > 0
        sampleWindow = window
        reload(songs: songs, current: current, samplesOnly: pageOnly)
    }

    @ObservationIgnored private var workGeneration = 0

    func stopWork() {
        workGeneration &+= 1
        loadTask?.cancel()
        scan = BrowserSampleScan()
        isLoading = false
        clearComparison()
    }

    /// Whether the Samples folder held more sounds than the browser lists.
    private(set) var samplesCapped = false

    // MARK: - Reading

    /// Reads the library's songs other than `current`, the Samples folder and the imported files,
    /// off the main thread. The Samples folder is made the first time, so the Files app shows it.
    func reload(songs: [ProjectLibrary.Entry], current: URL?, samplesOnly: Bool = false) {
        loadTask?.cancel()
        if !samplesOnly { scan = BrowserSampleScan() }
        let pages = scan
        let existing = samplesOnly ? items : []
        clearComparison()
        let window = sampleWindow
        isLoading = true
        let open = current?.standardizedFileURL.path
        let packages = (samplesOnly ? [] : songs).filter { $0.url.standardizedFileURL.path != open }.map { (url: $0.url, name: $0.name) }
        let folder = Self.importFolder
        let samples = Self.samplesFolder

        let stop = WalkStop()
        loadTask = Task { [weak self] in
            // A detached task does not see this task's cancellation: a newer reload stops the walk
            // through `stop`, so walks over a large Samples folder never pile up.
            let found = await withTaskCancellationHandler {
                await Task.detached(priority: .userInitiated) { () -> (items: [MediaBrowser.Item], capped: Bool) in
                    var all: [MediaBrowser.Item] = []
                    if samplesOnly {
                        // Only the sample window changed. Avoid decoding every other project and
                        // probing imported movies again. Pull to refresh still reloads all sources.
                        all = existing.filter { if case .library = $0.origin { true } else { false } }
                    }
                    for package in packages {
                        if stop.isRequested { return (all, false) }
                        let document = package.url.appendingPathComponent(ProjectLibrary.documentName)
                        guard let data = try? Data(contentsOf: document), let project = try? ProjectCodec.decode(data) else { continue }
                        all += MediaBrowser.items(of: project, origin: .library(song: package.name), package: package.url)
                    }
                    var capped = false
                    if let samples {
                        try? FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
                        let listed = await pages.read(window, in: samples, stop: stop)
                        all += listed.items
                        capped = listed.capped
                    }
                    if samplesOnly {
                        all += existing.filter { $0.origin == .imported }
                    } else if let folder, !stop.isRequested {
                        all += await Self.importedItems(in: folder, stop: stop)
                    }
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

    /// The files in the import folder that are a sound, a video or a picture, measured from their
    /// headers. A file nothing can read is listed without a length, never with one made up.
    nonisolated private static func importedItems(in folder: URL, stop: WalkStop) async -> [MediaBrowser.Item] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        var items: [MediaBrowser.Item] = []
        for url in urls {
            if stop.isRequested { break }
            guard let kind = kind(of: url), let key = BrowserImport.fileKey(url) else { continue }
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
            items.append(MediaBrowser.Item(id: "imported/\(key)", name: name, kind: kind,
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
            let key = await Task.detached(priority: .utility) { job.url.flatMap(BrowserImport.fileKey) }.value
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
        let generation = workGeneration
        Task { [weak self] in
            let copied = await Task.detached(priority: .userInitiated) { () -> Bool in
                let fm = FileManager.default
                do {
                    guard BrowserImport.fileKey(source) != nil else { return false }
                    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                    guard try fm.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory
                        else { return false }
                    try fm.copyItem(at: source, to: Self.freeName(for: source, in: folder))
                    return true
                } catch {
                    return false
                }
            }.value
            guard let self, self.workGeneration == generation else { return }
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
        guard !isLoading, items.contains(item), let folder = Self.importFolder else { return }
        let generation = workGeneration
        Task { [weak self] in
            let removed = await Task.detached(priority: .userInitiated) {
                BrowserImport.removeImport(item, from: folder)
            }.value
            guard let self, self.workGeneration == generation else { return }
            self.message = removed ? nil : "The file changed or is unavailable. Check it before trying again."
            self.reload(songs: songs, current: current)
        }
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


/// Serialize access to the folder enumerator without blocking the main or audio thread.
private actor BrowserSampleScan {
    private let pages = MediaBrowser.SamplePages()

    func read(_ window: MediaBrowser.SampleWindow, in folder: URL,
              stop: WalkStop) -> (items: [MediaBrowser.Item], capped: Bool) {
        pages.read(window, in: folder, cancelled: { stop.isRequested },
                   isAudio: { MediaBrowserModel.kind(of: $0) == .audio }) { url in
            guard let h = try? AudioFileImport.header(of: url), h.sampleRate > 0 else { return nil }
            return (Double(h.frameCount) / h.sampleRate, h.sampleRate)
        }
    }
}
