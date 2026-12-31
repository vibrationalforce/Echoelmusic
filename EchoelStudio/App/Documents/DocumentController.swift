import AVFoundation
import EchoelCore
import EchoelDSP
import EchoelEngine
import EchoelKernels
import Foundation
import Observation
import os
#if canImport(UIKit)
import UIKit
#endif

/// Which song is open and where it lives. Saves automatically: a short pause after the last
/// edit, and at once when the app leaves the foreground. There is no Save button to forget.
@MainActor
@Observable
final class DocumentController {
    private(set) var currentURL: URL?
    private(set) var mpeClips: Set<ClipID> = []
    private(set) var midi2Clips: Set<ClipID> = []
    private(set) var songs: [ProjectLibrary.Entry] = []
    private(set) var lastError: String?
    /// The open song has changes that could not be written. Its own line, which only a write
    /// clears: an export or an open that went well says nothing about the song on disk, and
    /// clearing this with `lastError` hid the one message about losing work (review 2026-10-22).
    private(set) var saveError: String?
    private(set) var isExporting = false
    /// Which step of a running export is under way, for the status line; nil when it has only one.
    private(set) var exportProgress: String?
#if ECHOEL_MEDIA_ACCEPTANCE
    /// The disposable Simulator probe injects an edit precisely after the mix snapshot.
    @ObservationIgnored var didCaptureStereoMixForAcceptance: (() -> Void)?
#endif
    /// How loud the open song's last WAV export came out — and, brought to a loudness, how loud the
    /// mix was before — for the status line; nil before one.
    private(set) var lastExportLoudness: MixLoudness.Report?
    var lastWAVIsSilent: Bool { lastExportLoudness?.truePeak == LoudnessMeter.silent }
    /// The export just finished and nothing has played since. Then its loudness shows under a
    /// standing error or notice; an older one only when nothing else stands, so a message never
    /// hides the result of the export the user just made (review 2026-10-21).
    private(set) var lastExportIsNews = false
    /// What this launch has to say about the last one — a held song, a song that did not open;
    /// what became of the import is `earlierSongsWarning`. Its own line under the messages, so
    /// clearing one does not take it along and it hides nothing raised later. Play and opening
    /// another song clear it (review 2026-10-21).
    private(set) var launchNote: String?
    /// The import of the earlier app's songs brought some over in this launch. Its own line, in
    /// the quiet colour: it is news, not a warning, and no message hides it. Play and opening
    /// another song clear it (review 2026-10-21).
    private(set) var earlierSongsNote: String?
    /// Earlier songs that could not be saved, could not be read, or were left out, and whether
    /// they are tried again: a warning, so it stands in the record colour, beside the news and not
    /// inside it. It stays true after a Play or another song, so only the musician hides it
    /// (`hideEarlierSongsWarning`) — or, for the songs a run could not save, a later run that
    /// brings everything over (round 4, C4).
    var earlierSongsWarning: String? {
        var lines = importLaunchWarning.map { [$0] } ?? []
        if importLeftOut > 0 {
            lines.append(importLeftOut == 1
                ? "One earlier song could not be read, so it is left out."
                : "\(importLeftOut) earlier songs could not be read, so they are left out.")
        }
        if !importUnsaved.isEmpty {
            let shown = importUnsaved.prefix(3).map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ")
            let more = importUnsaved.count > 3 ? " and \(importUnsaved.count - 3) more" : ""
            let songs = importUnsaved.count == 1 ? "The earlier song \(shown) could" : "The earlier songs \(shown)\(more) could"
            lines.append("\(songs) not be saved here; Echoelmusic tries again \(importRetriesOnReturn ? "once Echoelmusic is back in front" : "at the next start").")
        }
        return lines.isEmpty ? nil : (lines + [Self.earlierFilesKept]).joined(separator: " ")
    }
    /// What became of a run the last launch ended in the middle of: a song left out, or the
    /// import given up. No later run makes it untrue.
    private var importLaunchWarning: String?
    /// Songs the runs of this launch could not read. Each is left out for good, so no later run
    /// takes the count back (review 2026-10-22).
    private var importLeftOut = 0
    /// The names of the songs that could not be saved, as of the last run that went through every
    /// place; a paused run adds to them, since it may not have reached the others.
    private var importUnsaved: [String] = []
    /// The last run paused, so the unsaved songs are tried again once the app is back in front.
    private var importRetriesOnReturn = false
    private(set) var isImporting = false
    /// Changes whenever `samples` does; observe this, not the buffers.
    private(set) var mediaRevision = 0

    /// The open song's audio files, decoded, for the engine and the export. A file that is
    /// missing or unreadable is simply absent, and its track stays silent.
    @ObservationIgnored private(set) var samples: [MediaID: SampleBuffer] = [:]
    /// The open song's audio files that were not loaded, and why: an export names them for what
    /// they are, not as missing.
    @ObservationIgnored private var unfitMedia: [MediaID: NotLoaded] = [:]
    /// The channels a decode keeps for each audio file of the open song, 1 or 2, as the files'
    /// headers have them: what the memory plan counts (W17 — a stereo file keeps both sides). The
    /// song does not store them; the open reads them, and an import, a take and a bake add theirs.
    @ObservationIgnored private var mediaChannels: [MediaID: Int] = [:]

    /// Why an audio file of the open song was not loaded. A file the free memory could not take
    /// at the open is not a song too large for the device: said as the song being too large, it
    /// steered the musician to delete audio the next open loads (seventh night review, 2026-10-23).
    private enum NotLoaded {
        /// Past the song's memory budget (`AudioFileImport.songBudgetBytes`).
        case overBudget
        /// The memory was not free when the file was loaded — at the open, or for a take.
        case noFreeMemory
    }

    @ObservationIgnored private let library: ProjectLibrary
    @ObservationIgnored private let store: ProjectStore
    /// The refusal `attempt` put in `lastError`; the next edit the song takes clears it again.
    @ObservationIgnored private var shownRefusal: String?
    /// How many edits the song has refused: VoiceOver hears each (`StatusStrip.refusals`).
    private(set) var refusals = 0
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    /// When the oldest change the disk does not hold yet arrived (`autosaveLongest`).
    @ObservationIgnored private var firstUnsavedChange: ContinuousClock.Instant?
    @ObservationIgnored private var savedProject: Project?
    @ObservationIgnored private var oversizeRecovery: ProjectLibrary.OversizeRecovery?
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    @ObservationIgnored private var recoveryPerformances: [(LiveRouter.OriginalRecordings, ClipID)] = []
    #if canImport(UIKit)
    @ObservationIgnored private var recoveryBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif
    /// The open song is the starter a launch opened and has not been written yet, so nothing on
    /// disk holds its name.
    @ObservationIgnored private var isUnwritten = false
    /// The package folder at `currentURL` exists because an import or a take made it, while
    /// nothing of the open song is written there yet: the unwritten starter's, or the free name a
    /// song waits at (`awaitsFirstWriteAtFreeName`). Any other folder there is another song's — a
    /// copy still under way has its folder before its document (fourth night review, 2026-10-23).
    @ObservationIgnored private var starterMadeFolder = false
    /// The open song's package as the disk knows it, taken when it is read or written, so a
    /// rename in the Files app while it is open is followed (`followMovedPackage`).
    @ObservationIgnored private var packageIdentity: ProjectLibrary.PackageIdentity?
    /// The name the open song had when its package was found gone and another song's under that
    /// name, until a write tells the musician (second night review, 2026-10-23).
    @ObservationIgnored private var nameTakenFrom: String?
    /// The identity the open song's package had before its name was taken, so the package is
    /// recognised if it comes back into the library while the song waits at a free name.
    @ObservationIgnored private var formerIdentity: ProjectLibrary.PackageIdentity?
    /// The name that package followed (`fileName`) when the song left it: a rename while the song
    /// waits at a free name moves only the free name, so the package that comes back still takes
    /// the song's name at the next write (sixth night review, 2026-10-23).
    @ObservationIgnored private var formerFileName = SongFileName()
    /// The free-name folder a take or an import of the open song still writes into, after the
    /// song's own package came back and everything else there moved in (`gather`): its last files
    /// move in when that work lands (`settleLeftBehind`).
    @ObservationIgnored private var leftBehind: URL?
    /// The import copying into the package right now, so a gather leaves its file to the import.
    @ObservationIgnored private var importingMedia: MediaID?
    /// The open song was sent to a free name and is not written there yet, so nothing at its path
    /// is its own but a folder a take or an import made: a song that arrived there meanwhile —
    /// received, brought back by the earlier-songs import, renamed to that name in Files — is
    /// another song, never written over (third night review, 2026-10-23).
    private var awaitsFirstWriteAtFreeName: Bool { !isUnwritten && packageIdentity == nil && nameTakenFrom != nil }
    /// Counts song switches, so an export that finishes after another song opened does not
    /// report its loudness as that song's, and a sheet opened for one song closes when another
    /// opens.
    private(set) var songsOpened = 0
    /// Only a new example requests the Session grid. Never infer this from a saved song's name.
    private(set) var sessionStart: Int?
    @ObservationIgnored private var mediaLoad: Task<Void, Never>?
    /// Stops the file being written for another program (`handOver`).
    @ObservationIgnored private var stopHandOver: (() -> Void)?
    /// The open song's audio files are being decoded from its package.
    private var isLoadingMedia = false
    /// The takes being written into the package, each from `newTakeTarget` until it is committed
    /// or given up (`takeAbandoned`). One per take: a take that ends while the next one starts
    /// must not free the package from under the other (review 006, round 1).
    private var takesInFlight = TakesInFlight()
    @ObservationIgnored private var lostTakes = TakeRecovery.Found()
    /// MIDI takes and their copies in the Media folder (`MIDITakeJournal`): the one being played, those
    /// the next written song makes superfluous, and those found that no song names.
    @ObservationIgnored private var runningMIDITake: ClipID?
    @ObservationIgnored private var landedMIDITakes: Set<ClipID> = []
    @ObservationIgnored private var lostMIDITakes: [(clip: ClipID, take: MIDITakeJournal.Take)] = []
    /// Who waits for the last take in flight to land (`takesSettled`).
    @ObservationIgnored private var takeWaiters: [CheckedContinuation<Void, Never>] = []
    /// The name the package follows: a renamed song moves its package to match, once nothing
    /// reads or writes into it.
    @ObservationIgnored private var fileName = SongFileName()
    /// The line a failed move added to `lastError`. The move is tried again at every write; the
    /// line is said once, and goes as soon as nothing is owed any more.
    @ObservationIgnored private var failedMoveLine: String?
    @ObservationIgnored private var isRestored = false
    @ObservationIgnored private var pendingIncoming: URL?
    @ObservationIgnored private var launch = LaunchRecord()
    /// The launches before this one died twice or more in a row (stage two of the safe start):
    /// the Field window starts off and plugins of other makers wait until the musician loads
    /// them (`PluginHost.holdsPlugins`). Set by `restore`, for the whole launch.
    private(set) var startsSafe = false
    @ObservationIgnored private var quarantine = SongQuarantine()
    @ObservationIgnored private var launchBegan: ContinuousClock.Instant?
    @ObservationIgnored private var launchCheck: Task<Void, Never>?
    /// Confirms the launch once the app has left the foreground, or stopped being active, and the
    /// song open then is loaded.
    @ObservationIgnored private var launchLeave: Task<Void, Never>?
    /// The run of the earlier songs' import in flight; leaving the foreground cancels it, and it
    /// then pauses between two songs.
    @ObservationIgnored private var importRun: Task<Void, Never>?
    /// The wait before a paused or not yet started import starts once the app is back in front.
    @ObservationIgnored private var importWait: Task<Void, Never>?
    /// A run of the import ended (not paused) in this process; the next one is at the next start.
    @ObservationIgnored private var importRanThisLaunch = false
    /// Songs the import brought over in this process, for the status line.
    @ObservationIgnored private var earlierSongsWritten = 0
    /// The app is in the background: from `sceneLeft` until `sceneEntered`. A launch starts in
    /// front, so this starts false.
    @ObservationIgnored private var isInBackground = false
    /// The app is in front but not active — the app switcher, Control Center, a call coming in:
    /// from `sceneInactive` until `sceneEntered`. The app switcher is where an app is swiped away.
    @ObservationIgnored private var isInactive = false
    #if canImport(UIKit)
    /// Background time asked for while a run on its way out reaches its pause point.
    @ObservationIgnored private var importBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    /// Background time asked for while a launch that left waits for its song to load: a suspended
    /// app stops decoding, and one the system then ends would be taken for a crash.
    @ObservationIgnored private var launchBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    /// Background time asked for from the end of a capture until the take has landed
    /// (`capturesEnded`).
    @ObservationIgnored private var landingBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif
    @ObservationIgnored private let log = Logger(subsystem: "com.echoelmusic.studio", category: "documents")
    /// Runs before another song replaces the open one. The app sets it to write the plugins'
    /// current settings into the song, which they keep to themselves until asked; without it a
    /// built-in effect's tweaks since the app last left the foreground were lost on a switch.
    /// Names the plugins whose settings could not go into the song: they are lost once it is left.
    @ObservationIgnored var beforeLeavingSong: (() -> [String])?
    @ObservationIgnored private var leavingWithoutSettings = PluginLossConsent()
    /// Synchronous, only after the store has accepted the new document. A refused open keeps its cue.
    @ObservationIgnored var didOpenProject: (() -> Void)?

    /// Quiet time after an edit before the song is written.
    static let autosaveDelay: Duration = .seconds(2)
    /// The longest a change waits for the pause: a control the music keeps moving — a mapped
    /// knob, an expression pedal, an automation pass — never leaves two quiet seconds, and a
    /// crash or a memory kill then lost the whole session (audit 2026-10-23).
    static let autosaveLongest: Duration = .seconds(10)

    init(store: ProjectStore, directory: URL = DocumentController.defaultDirectory) {
        self.store = store
        library = ProjectLibrary(directory: directory)
        #if canImport(UIKit)
        // The block is NS_SWIFT_SENDABLE and delivered on the main queue.
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.memoryWarned() }
        }
        #endif
    }

    @ObservationIgnored private var memoryObserver: NSObjectProtocol?

    /// iOS is short of memory: the decoded files nothing in the song plays are let go, so what
    /// plays keeps sounding (`Project.releasableMedia`). Each is marked as not loaded for want of
    /// memory, so an export or an Undo that plays it again names it, and the next open loads it.
    private func memoryWarned() {
        let released = store.project.releasableMedia(among: samples.keys)
        DiagnosticLog.app.note("memory: warning", [("released", Double(released.count)), ("loaded", Double(samples.count))])
        guard !released.isEmpty else { return }
        for id in released {
            samples[id] = nil
            unfitMedia[id] = .noFreeMemory
        }
        mediaRevision += 1
        log.info("memory warning — released \(released.count, privacy: .public) unplayed file(s)")
    }

    /// The app's Documents folder, which the Files app shows under the app's name.
    nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    /// Opens the most recent song that opens, or starts a new one when there is none — or the
    /// song the app was opened with, when one came before this. When the last launch ended before
    /// it was confirmed healthy, a new song starts instead, and the song that launch was opening
    /// is held: no launch opens it by itself until it is chosen, so a song that kills the app at
    /// open cannot do it again on every second launch (ultra-audit R4, review 2026-10-20).
    func restore() {
        // Once per launch: a second window on iPad runs its own `.task` and must not reopen a song
        // or count a second launch.
        guard !isRestored else { return }
        let (previousDied, suspect) = beginLaunch()
        // Whatever ended the app, a run of the import that was under way then is found by its own
        // mark, and what becomes of it is said in the status line. The import itself starts only
        // once this launch is confirmed (`confirmLaunch`), so it can never be what a launch that
        // dies early was doing (review 2026-10-21).
        importLaunchWarning = earlierImportLaunchBegan()
        let listing = try? library.scan()
        songs = listing?.songs ?? []
        let emptyLibrary = listing?.hasSongPackages == false && pendingIncoming == nil && lastError == nil
        isRestored = true
        // Set last, since opening a song clears it. Short enough for the status line: about three
        // lines of caption on a phone in portrait.
        var note: String?
        defer { launchNote = note }
        if let incoming = pendingIncoming {
            pendingIncoming = nil
            if open(incoming) { return }
        }
        if previousDied {
            log.error("the last launch did not finish — starting a new song")
            startSong(writing: false)
            note = suspect.map {
                "Echoelmusic did not finish starting last time, so this is a new song; \(Self.songName($0)) was open then and waits until you choose it."
            } ?? "Echoelmusic did not finish starting last time, so this is a new song. Your songs are in the list."
            if launch.startsSafe {
                // Before any view reads it: the window's own setting, so the button brings it back.
                startsSafe = true
                UserDefaults.standard.set(false, forKey: FieldWindow.shownKey)
                DiagnosticLog.app.note("launch: safe start", [("deaths", Double(launch.deathsInARow))])
                log.error("the last launches did not finish twice in a row — safe start")
                note = (note ?? "") + " It happened more than once, so the Field window is off and plugins from other makers wait until you load them."
            }
            return
        }
        // A song that does not open keeps its place and its name is shown; the newest song that
        // opens comes up instead, so a new empty song never becomes the newest over it (R8). A
        // held song is passed over the same way, and named.
        var unopened: (name: String, newer: Bool)?
        var held: String?
        for song in songs {
            if quarantine.holds(song.url.lastPathComponent) {
                if held == nil { held = song.url.deletingPathExtension().lastPathComponent }
                continue
            }
            do {
                try open(throwing: song.url)
                break
            } catch {
                if unopened == nil {
                    unopened = (name: song.url.deletingPathExtension().lastPathComponent, newer: Self.isNewer(error))
                }
            }
        }
        // The example stays in memory until edited. Recovery and unreadable libraries
        // keep the silent fallback, even when no file could be listed.
        if currentURL == nil {
            if !emptyLibrary || !startBossaNova(writing: false) {
                startSong(writing: false)
            }
        }
        if let unopened {
            note = unopened.newer
                ? "\(unopened.name) was saved by a newer Echoelmusic. It stays in your songs; update the app to open it."
                : "\(unopened.name) could not be opened. It stays in your songs."
        } else if let held {
            note = "\(held) was open when Echoelmusic stopped, so it does not open by itself. Choose it in your songs to open it."
        } else if listing == nil {
            note = "Could not read the song folder. Check it in Files and try again."
        } else if songs.isEmpty && listing?.hasSongPackages == true {
            note = "A song folder is missing its document or is still downloading. Check it in Files."
        }
    }

    private static func songName(_ file: String) -> String {
        (file as NSString).deletingPathExtension
    }

    /// Called when the app goes to the background: a launch that got this far counts as healthy
    /// once the song it opened has finished loading, the last thing that could still end it.
    func sceneLeft() {
        isInBackground = true
        importWait?.cancel()
        importWait = nil
        if let run = importRun {
            // The run stops at its next pause point, between two songs; until then it is under
            // way, and a system that suspends and ends the app there would count against the
            // song. Background time lets it get there (review 2026-10-21).
            beginImportBackgroundTime()
            run.cancel()
        }
        confirmLaunchOnceLoaded(inBackground: true)
    }

    /// A launch that leaves, or stops being active, counts as healthy once the song open then has
    /// loaded its media. Another song opened in the meantime has a decode of its own that can
    /// still end the app, so the wait follows the song that is open (review 2026-10-22). In the
    /// background the wait has background time: a suspended app stops decoding.
    private func confirmLaunchOnceLoaded(inBackground: Bool) {
        guard launch.isPending else { return }
        if inBackground { beginLaunchBackgroundTime() }
        launchLeave?.cancel()
        launchLeave = Task { [weak self] in
            while let song = self?.songsOpened {
                await self?.mediaLoaded(for: song)
                guard !Task.isCancelled else { return }
                if self?.songsOpened == song { break }
            }
            self?.confirmLaunch(leaving: true)
            self?.endLaunchBackgroundTime()
        }
    }

    /// Called when the app comes to the foreground. A launch confirmed by leaving did not start
    /// the import, and a run that paused on the way out has not finished: either starts once the
    /// app has stayed in front for the steady time, as on a fresh launch (review 2026-10-21). A run
    /// still on its way to its pause point arms the wait itself when it gets there.
    func sceneEntered() {
        isInBackground = false
        isInactive = false
        followMovedPackage()
        armImportWait()
    }

    /// Called when the app stops being active while it is still in front. A run of the import
    /// pauses here, between two songs, and goes on once the app is active again: in the app
    /// switcher a swipe ends the app with no move to the background first, and two such ends on
    /// the same song left a healthy song out (round 4 measurement). `fromActive` is false on the
    /// way into the app (a launch, a return from the background), which is no leave.
    func sceneInactive(fromActive: Bool) {
        isInactive = true
        importWait?.cancel()
        importWait = nil
        importRun?.cancel()
        // The same swipe ends a launch that never reached the background, so leaving the active
        // app confirms it too, on the same terms as a leave (review 2026-10-22).
        if fromActive { confirmLaunchOnceLoaded(inBackground: false) }
    }

    private func armImportWait() {
        guard isRestored, !isInBackground, !isInactive, !launch.isPending, importRun == nil,
              !importRanThisLaunch else { return }
        importWait?.cancel()
        importWait = Task { [weak self] in
            try? await Task.sleep(for: .seconds(LaunchRecord.steadySeconds))
            guard !Task.isCancelled else { return }
            self?.importEarlierSongs()
        }
    }

    private func beginImportBackgroundTime() {
        #if canImport(UIKit)
        guard importBackgroundTask == .invalid else { return }
        // The system calls the handler on the main thread and ends the app unless it ends the task
        // before returning, so it ends it in place rather than in a later task.
        importBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Earlier songs") { [weak self] in
            MainActor.assumeIsolated { self?.endImportBackgroundTime() }
        }
        #endif
    }

    private func endImportBackgroundTime() {
        #if canImport(UIKit)
        guard importBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(importBackgroundTask)
        importBackgroundTask = .invalid
        #endif
    }

    private func beginLaunchBackgroundTime() {
        #if canImport(UIKit)
        guard launchBackgroundTask == .invalid else { return }
        launchBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Launch check") { [weak self] in
            MainActor.assumeIsolated { self?.endLaunchBackgroundTime() }
        }
        #endif
    }

    private func endLaunchBackgroundTime() {
        #if canImport(UIKit)
        guard launchBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(launchBackgroundTask)
        launchBackgroundTask = .invalid
        #endif
    }

    private static let launchPendingKey = "studio.launch.pending"
    private static let launchOpeningKey = "studio.launch.opening"
    private static let launchHeldKey = "studio.launch.held"
    private static let launchDeathsKey = "studio.launch.deaths"

    /// Whether the previous launch died, and the song it was opening then, which is now held.
    private func beginLaunch() -> (died: Bool, suspect: String?) {
        let defaults = UserDefaults.standard
        launch = LaunchRecord(isPending: defaults.bool(forKey: Self.launchPendingKey),
                              deathsInARow: defaults.integer(forKey: Self.launchDeathsKey))
        quarantine = SongQuarantine(opening: defaults.string(forKey: Self.launchOpeningKey),
                                    held: defaults.stringArray(forKey: Self.launchHeldKey) ?? [])
        let previousDied = launch.begin()
        let suspect = quarantine.launchBegan(previousDied: previousDied)
        defaults.set(launch.deathsInARow, forKey: Self.launchDeathsKey)
        defaults.set(launch.isPending, forKey: Self.launchPendingKey)
        keepQuarantine()
        launchBegan = .now
        launchCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(LaunchRecord.steadySeconds))
            guard !Task.isCancelled else { return }
            self?.confirmLaunch(leaving: false)
        }
        return (previousDied, suspect)
    }

    private func keepQuarantine() {
        let defaults = UserDefaults.standard
        defaults.set(quarantine.opening, forKey: Self.launchOpeningKey)
        defaults.set(quarantine.held, forKey: Self.launchHeldKey)
    }

    /// Before a song is read while the launch is not confirmed: if the launch dies now, the next
    /// one knows which song it was. Nil for a new song.
    private func noteOpening(_ name: String?) {
        guard launch.isPending else { return }
        quarantine.willOpen(name)
        keepQuarantine()
    }

    /// A new song was just written under a held song's name — the held one was deleted, and
    /// `newURL` gave its name out again. The hold was for the song that crashed, not for the name.
    private func releaseHold(on url: URL) {
        guard quarantine.holds(url.lastPathComponent) else { return }
        quarantine.chosen(url.lastPathComponent)
        keepQuarantine()
    }

    private func confirmLaunch(leaving: Bool) {
        guard let began = launchBegan else { return }
        let elapsed = began.duration(to: .now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
        guard launch.confirm(after: seconds, leaving: leaving) else { return }
        UserDefaults.standard.set(false, forKey: Self.launchPendingKey)
        quarantine.launchConfirmed()
        keepQuarantine()
        launchCheck?.cancel()
        launchCheck = nil
        launchLeave?.cancel()
        launchLeave = nil
        endLaunchBackgroundTime()
        // Only in the foreground: a run started on the way to the background, or in it (the audio
        // background mode keeps a playing app alive past ten seconds), is suspended in the middle,
        // and one the system then ends would count against the song it was on. Otherwise it waits
        // for `sceneEntered` — or, when the app came back before the song finished loading and
        // `sceneEntered` found the launch still pending, it starts its own wait here.
        if !isInBackground {
            if leaving { armImportWait() } else { importEarlierSongs() }
        }
    }

    private static func isNewer(_ error: Error) -> Bool {
        (error as? ProjectCodec.DecodeError)?.isFromNewerBuild == true
    }

    /// The newer-build refusal as the musician reads it, naming what is missing when one name is.
    private static func newerLine(_ name: String, _ error: Error) -> String {
        let missing = (error as? ProjectCodec.DecodeError)?.missingName.map { " \($0)" } ?? ""
        return "\(name) was saved by a newer Echoelmusic.\(missing) Update the app to open it."
    }

    /// A song handed to the app — tapped in Files, sent by AirDrop, shared from another app. It
    /// joins the library first (`ProjectLibrary.adopt`; one already there opens in place), so the
    /// library stays the one place a song is saved. Arriving before `restore`, it waits for it.
    func openIncoming(_ url: URL) {
        guard url.isFileURL else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            // The song that came in may take the unwritten starter's name; the starter moves to
            // another before anything is written (`starterKeepsItsOwnPackage`).
            let local = try library.adopt(url)
            refresh()
            if isRestored { open(local) } else { pendingIncoming = local }
        } catch {
            log.error("incoming song refused — \(error.localizedDescription, privacy: .private)")
            let name = url.deletingPathExtension().lastPathComponent
            // As a song chosen from the library says it (`open(_:)`).
            lastError = Self.isNewer(error)
                ? Self.newerLine(name, error)
                : "Could not open \(name). It may be damaged or still downloading; try again, or choose it from the Files app."
        }
    }

    func newSong(_ starter: StarterProject) {
        startSong(writing: true, project: .starter(starter))
    }

    func startBossaNova(writing: Bool) -> Bool {
        guard let example = try? BossaNovaSession.project() else {
            lastError = "Could not prepare Bossa Nova."
            return false
        }
        guard startSong(writing: writing, project: example) else { return false }
        sessionStart = songsOpened
        return true
    }

    /// Save a reviewed portable take as a separate song before switching documents. A refusal
    /// to leave the current song keeps the new package in the user's library.
    func importEarlierTake(_ take: LegacySharedTake, canSwitch: @MainActor () -> Bool) async throws {
        guard canSwitch(), !packageIsBusy else {
            lastError = "Finish recording or saving before importing an earlier take. No new song was created."
            return
        }
        let source = songsOpened
        let destination = library
        let url = try await Task.detached(priority: .userInitiated) { try take.save(in: destination) }.value
        refresh()
        // The user can start a take or open another document while the copy is saved.
        // Leave the completed copy in the library without interrupting the new session.
        guard source == songsOpened, canSwitch(), !packageIsBusy else {
            lastError = "The earlier take was saved to the library. Your current song stayed open."
            return
        }
        _ = open(url)
    }

    /// A new song from a starter. `writing: false` keeps it off the disk until its first edit:
    /// the starter the launch opens in place of a song must not become the newest song over the
    /// user's — after a false alarm the next healthy launch would open it instead (R8).
    @discardableResult
    private func startSong(writing: Bool, project: Project = .starter()) -> Bool {
        guard mayLeaveSong(for: nil) else { return false }
        noteOpening(nil)
        store.open(project)
        didOpenProject?()
        fileName.opened(named: project.name)
        moveSettled()
        currentURL = library.newURL(for: project.name)
        mpeClips = []
        midi2Clips = []
        anotherSongOpened()
        savedProject = writing ? nil : project
        isUnwritten = !writing
        starterMadeFolder = false
        if !saveNow(), let url = currentURL {
            // Nothing is lost yet: the starter waits off the disk as at launch, and its first change
            // tries again. Left as a failed write it could never make way for another song, though
            // it held nothing to lose (review 2026-10-22).
            savedProject = project
            isUnwritten = true
            starterMadeFolder = FileManager.default.fileExists(atPath: url.path)
            saveError = nil
        }
        logOpenedSong(project)
        loadMedia(of: project)
        return true
    }

    /// A song opened: its length in the bars Arrange counts goes to the diagnostics log — a
    /// number, never the song's name.
    private func logOpenedSong(_ project: Project) {
        DiagnosticLog.app.note(DiagnosticReport.Event.songOpened, [("bars", Double(Arranging.songBars(of: project)))])
    }

    /// A song chosen by hand, or handed to the app. A held song opens again at launch from now on.
    @discardableResult
    func open(_ url: URL) -> Bool {
        do {
            let opened = try open(throwing: url)
            if quarantine.holds(opened.lastPathComponent) {
                quarantine.chosen(opened.lastPathComponent)
                keepQuarantine()
            }
            return true
        } catch is UnsavedSong {
            return false
        } catch {
            lastError = Self.isNewer(error)
                ? Self.newerLine(url.deletingPathExtension().lastPathComponent, error)
                : "Could not open \(url.deletingPathExtension().lastPathComponent). It may be damaged or still downloading; try again, or choose it from the Files app."
            return false
        }
    }

    /// Opens the song at `chosen` and returns where it was read: the open song chosen again is read
    /// where its package is after the save before it, which may just have moved it to its name
    /// (review 006 round 3).
    @discardableResult
    private func open(throwing chosen: URL) throws -> URL {
        let isOpenSong = !isUnwritten && !awaitsFirstWriteAtFreeName
            && currentURL?.standardizedFileURL.path == chosen.standardizedFileURL.path
        guard mayLeaveSong(for: chosen.deletingPathExtension().lastPathComponent) else { throw UnsavedSong() }
        let url = isOpenSong ? (currentURL ?? chosen) : chosen
        noteOpening(url.lastPathComponent)
        do {
            let found = try library.readRecovering(url)
            let project = found.project
            // The open song chosen again is read afresh and keeps its lines (review 2026-10-21). The
            // unwritten starter's URL is only a free name, and a song that arrived under it is another.
            let another = isUnwritten || awaitsFirstWriteAtFreeName
                || currentURL.map { $0.standardizedFileURL.path != url.standardizedFileURL.path } ?? true
            store.open(project)
            didOpenProject?()
            // The open song read again keeps a move it still owes: its document already carries
            // the new name, so taking that as the name it opened with would drop the move.
            if another {
                fileName.opened(named: project.name)
                moveSettled()
                // A package under a name in between was left by a change of case that did not
                // finish; no one chose that name, so the next write gives it the song's own.
                if ProjectLibrary.isBetweenStem(url.deletingPathExtension().lastPathComponent) { fileName.stranded() }
            }
            currentURL = url
            mpeClips = MPEPerformance.savedClips(in: project, package: url)
            midi2Clips = MPEPerformance.savedClips(in: project, package: url, format: .midi2)
            if another { anotherSongOpened() }
            packageIdentity = ProjectLibrary.identity(of: url)
            // Opening a fallback is not an edit. Leaving without changes must not rewrite
            // an unreadable primary. Oversized documents may be from a newer build.
            savedProject = project
            oversizeRecovery = found.oversizeRecovery
            isUnwritten = false
            starterMadeFolder = false
            // A move the open song still owes is still true; another song's went with `moveSettled`.
            // Parts a newer build saved are kept but play nothing; the musician hears so (FWD).
            let lines = [failedMoveLine, project.newerBuildNotice].compactMap { $0 }
            lastError = lines.isEmpty ? nil : lines.joined(separator: " ")
            if found.fromPrevious {
                let name = url.deletingPathExtension().lastPathComponent
                log.error("the document did not open — opened the copy one save back")
                let notice = found.oversizeRecovery == nil
                    ? "\(name) could not be read. Echoelmusic opened the previous save. The original stays in the song folder."
                    : "\(name) is too large to open. You are editing the previous save. Changes will be saved as a separate song."
                lastError = [failedMoveLine, notice, project.newerBuildNotice]
                    .compactMap { $0 }.joined(separator: " ")
            }
            logOpenedSong(project)
            loadMedia(of: project)
            recoverLostTakes(in: url, of: project, fromPrevious: found.fromPrevious)
            recoverLostMIDITakes(in: url)
            return url
        } catch {
            log.error("open failed — \(error.localizedDescription, privacy: .private)")
            throw error
        }
    }

    /// Takes the app ended on before the song named them (`TakeRecovery`): found when the song
    /// opens, read off the main thread, and put back on a new audio track through the door, as one
    /// Undo step, said in the status line (`restoreLostTakes`).
    private func recoverLostTakes(in package: URL, of project: Project, fromPrevious: Bool) {
        let song = songsOpened
        // Snapshot the date before another edit can rotate the save used for recovery.
        let source = fromPrevious ? ProjectLibrary.previousDocumentName : ProjectLibrary.documentName
        let saved = (try? package.appendingPathComponent(source).resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        // The names before anything else can be recorded or saved: from here on they are looked after.
        let folder = package.appendingPathComponent(MediaFile.directory, isDirectory: true)
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                                 options: [.skipsHiddenFiles])) ?? []
        let listed = urls.map { url in
            TakeRecovery.FolderFile(name: url.lastPathComponent,
                                    modified: (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                                        .contentModificationDate ?? .distantPast)
        }
        // A take being recorded or committed is in the folder for a moment before the song names it.
        let orphans = TakeRecovery.orphans(in: project, files: listed, documentModified: saved)
            .filter { !takesInFlight.ids.contains($0.id) }
        guard !orphans.isEmpty else { return }
        lostTakes = TakeRecovery.Found(orphans.map(\.path))
        Task { [weak self] in
            let takes = await Task.detached(priority: .utility) { () -> [TakeRecovery.Take] in
                orphans.compactMap { lost in
                    let probe = MediaFile(id: lost.id, name: TakeRecovery.takeName, path: lost.path, frameCount: 1, sampleRate: 1)
                    guard let url = probe.url(in: package), let header = try? AudioFileImport.header(of: url) else { return nil }
                    return TakeRecovery.Take(id: lost.id, path: lost.path, frameCount: header.frameCount, sampleRate: header.sampleRate)
                }
            }.value
            guard let self, self.songsOpened == song else { return }
            self.lostTakes.finished(takes)
            self.restoreLostTakes()
        }
    }

    /// MIDI takes the app ended on: read off the main thread, then put back like the audio ones.
    private func recoverLostMIDITakes(in package: URL) {
        let song = songsOpened
        let folder = package.appendingPathComponent(MediaFile.directory, isDirectory: true)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        let clips = names.compactMap(MIDITakeJournal.clip(ofFile:)).filter { $0 != runningMIDITake && !landedMIDITakes.contains($0) }
        guard !clips.isEmpty else { return }
        Task { [weak self] in
            let takes = await Task.detached(priority: .utility) {
                clips.compactMap { clip in
                    MIDITakeJournal.read(folder.appendingPathComponent(MIDITakeJournal.fileName(for: clip))).map { (clip: clip, take: $0) }
                }
            }.value
            guard let self, self.songsOpened == song else { return }
            self.lostMIDITakes = takes
            self.restoreLostTakes()
        }
    }

    private func restoreLostMIDITakes() {
        guard !lostMIDITakes.isEmpty, takesInFlight.isEmpty, runningMIDITake == nil else { return }
        let takes = lostMIDITakes
        lostMIDITakes = []
        var recovered = 0
        for (clip, take) in takes {
            let commands = take.commands(in: store.project, clip: clip)
            // Refused by the song, the file stays for the next opening.
            guard commands.isEmpty || perform(commands, title: "Recover MIDI Take") else { continue }
            landedMIDITakes.insert(clip)
            if !commands.isEmpty { recovered += 1 }
        }
        guard recovered > 0 else {
            // Held already: gone at once, unless a take that landed since waits for the song to be written.
            if store.project == savedProject { clearLandedMIDITakes() }
            return
        }
        DiagnosticLog.app.note("document: recovered takes", [("midi", Double(recovered))])
        let line = recovered == 1 ? "A MIDI take that was not saved in the song was found and put back."
            : "\(recovered) MIDI takes that were not saved in the song were found and put back."
        lastError = lastError.map { "\($0) \(line)" } ?? line
        writeTakeIfAway()
    }

    /// A MIDI take starts. Its copy goes into the song's Media folder; nil when none can be made, and
    /// the take then lives in memory as it always did.
    func beginMIDITake(_ clip: ClipID, head: MIDITakeJournal.Head) -> MIDITakeJournal.Writer? {
        runningMIDITake = clip
        guard oversizeRecovery == nil else { return nil }
        followMovedPackage()
        writeStarterForTake()
        guard let package = currentURL else { return nil }
        let folder = package.appendingPathComponent(MediaFile.directory, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if isUnwritten || awaitsFirstWriteAtFreeName { starterMadeFolder = true }
            return try MIDITakeJournal.Writer(url: folder.appendingPathComponent(MIDITakeJournal.fileName(for: clip)), head: head)
        } catch {
            midiTakeHasNoCopy()
            return nil
        }
    }

    func midiTakeHasNoCopy() {
        lastError = "This MIDI take is recording, but has no safety copy until you stop. Check the free space."
    }

    /// Notes of a loop pass too short to be one, beside full passes: in no file, so it is said.
    func midiNotesLeftOut(_ count: Int) {
        lastError = count == 1
            ? "One note was left out: its pass of the loop was shorter than a quarter bar."
            : "\(count) notes were left out: their pass of the loop was shorter than a quarter bar."
    }

    /// An edit took plugins out whose settings could not go into the song first.
    func pluginsLeft(losing names: [String]) {
        guard !names.isEmpty else { return }
        lastError = PluginSaveProblem.left(without: names)
    }

    enum MIDITakeOutcome { case onTheSong, nothingPlayed, notOnTheSong }

    /// The take is over. Its copy goes with the next written song, whether that still holds the take or
    /// an Undo let it go; one that never reached the song stays, and comes back at the next opening.
    func midiTakeEnded(_ clip: ClipID, _ outcome: MIDITakeOutcome) {
        if runningMIDITake == clip { runningMIDITake = nil }
        switch outcome {
        case .onTheSong:
            landedMIDITakes.insert(clip)
            if store.project == savedProject { clearLandedMIDITakes() }   // written already
        case .nothingPlayed: removeMIDITakeCopy(clip)
        case .notOnTheSong: break
        }
        restoreLostTakes()
    }

    private func clearLandedMIDITakes() {
        for clip in landedMIDITakes { removeMIDITakeCopy(clip) }
        landedMIDITakes = []
    }

    private func removeMIDITakeCopy(_ clip: ClipID) {
        guard let package = currentURL else { return }
        try? FileManager.default.removeItem(at: package.appendingPathComponent(MediaFile.directory)
            .appendingPathComponent(MIDITakeJournal.fileName(for: clip)))
    }

    /// The starter of a launch stays off the disk until its first edit, and a folder without a document
    /// is no song: a first take the app ended on was never looked for. Recording is that first edit.
    private func writeStarterForTake() {
        guard isUnwritten else { return }
        savedProject = nil
        saveNow()
    }

    /// Puts what `recoverLostTakes` read on the song, unless a take is on its way there: then as
    /// soon as that one has landed.
    private func restoreLostTakes() {
        restoreLostMIDITakes()
        let takes = lostTakes.ready(whileOthersLand: !takesInFlight.isEmpty)
        guard !takes.isEmpty else { return }
        guard let commands = TakeRecovery.commands(for: store.project, takes: takes) else {
            // The song names them all by now.
            lostTakes.restored()
            return
        }
        let standing = lastError
        let previousCount = store.project.media.count
        guard perform(commands, title: "Recover Takes") else { return }
        lostTakes.restored()
        takeIsNewerThanTheSong()
        let recovered = store.project.media.count - previousCount
        log.info("recovered \(recovered, privacy: .public) take(s)")
        DiagnosticLog.app.note("document: recovered takes", [("takes", Double(recovered))])
        let line = recovered == 1
            ? "A take that was not saved in the song was found and put on the track \(TakeRecovery.trackName)."
            : "\(recovered) takes that were not saved in the song were found and put on the track \(TakeRecovery.trackName)."
        lastError = standing.map { "\($0) \(line)" } ?? line
        loadMedia(of: store.project)
        writeTakeIfAway()
    }

    /// A take's or a bake's file is newer than the written song, and `TakeRecovery` goes by that date. An Undo
    /// before the next save leads back to what is written, so the next save writes all the same:
    /// otherwise the take that was let go would come back at the next opening.
    private func takeIsNewerThanTheSong() { savedProject = nil }

    /// The open song could not be written, so it did not make way for another.
    private struct UnsavedSong: Error {}

    /// Before another song replaces the open one, which is written first. When that fails it
    /// stays open: opening the next one went on regardless and dropped every change since the
    /// last write without a word (review 2026-10-22). Reopening the same song reads it from the
    /// disk, so it waits too. `next` is the song asked for, nil for a new one; the line names
    /// both, since a song that just arrived from Files would otherwise read as "this song".
    private func mayLeaveSong(for next: String?) -> Bool {
        let lost = beforeLeavingSong?() ?? []
        guard saveNow() else {
            if recoveryTask != nil || oversizeRecovery != nil { return false }
            let open = currentURL?.deletingPathExtension().lastPathComponent ?? "the open song"
            if next == open {
                saveError = "Could not save \(open). Your changes are still open."
            } else {
                saveError = "Could not save \(open), so \(next ?? "no new song") \(next == nil ? "was started" : "did not open"). \(open) stays open with your changes."
            }
            return false
        }
        guard leavingWithoutSettings.mayLeave(losing: lost, now: .now) else {
            lastError = PluginSaveProblem.staysOpen(for: lost)
            return false
        }
        return true
    }

    /// Called on every project change: writes after a short pause.
    func projectChanged() {
        pendingSave?.cancel()
        let now = ContinuousClock.now
        let oldest = firstUnsavedChange ?? now
        firstUnsavedChange = oldest
        if oldest.duration(to: now) >= Self.autosaveLongest {
            saveNow()
            return
        }
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: Self.autosaveDelay)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// The unwritten starter's name was free when it was picked, and a song may have arrived
    /// under it since: by AirDrop, or copied in with the Files app, which sees no clash while
    /// nothing is on disk. Before anything writes into the starter's package, the starter moves to
    /// a free name, instead of writing over that song's document (review 2026-10-21).
    /// A folder the starter did not make counts as taken too: a copy still under way has its
    /// folder before its document (review 2026-10-21).
    private func starterKeepsItsOwnPackage() {
        guard isUnwritten, let url = currentURL else { return }
        let fm = FileManager.default
        let taken = fm.fileExists(atPath: url.appendingPathComponent(ProjectLibrary.documentName).path)
            || (!starterMadeFolder && fm.fileExists(atPath: url.path))
        guard taken else { return }
        currentURL = library.newURL(for: store.project.name)
        starterMadeFolder = false
        log.info("the starter's name was taken meanwhile; it moves to another")
    }

    /// A recovered song owns no writable files until it has its own complete package.
    /// Keep saveNow synchronous and report an outstanding write while copying off the
    /// main actor. Leaving or reopening must wait, even if an Undo reverted the edit.
    private func ensureRecoveryCopy() -> Bool {
        guard let recovery = oversizeRecovery else { return true }
        guard recoveryTask == nil else { return false }
        guard followMovedPackage() == nil, let source = currentURL else {
            saveError = "Return the original song to the library to save your recovered changes."
            return false
        }
        let project = store.project, destination = library
        saveError = "Saving a separate song with all its files. Wait for the copy, then try again."
        #if canImport(UIKit)
        recoveryBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Save recovered song") { [weak self] in
            MainActor.assumeIsolated { self?.endRecoveryBackgroundTime() }
        }
        #endif
        recoveryTask = Task {
            defer { endRecoveryBackgroundTime() }
            do {
                let (copy, identity) = try await Task.detached(priority: .userInitiated) {
                    try destination.saveRecoveredCopy(project, from: source, after: recovery)
                }.value
                // Use the identity captured before publication. Files can replace a
                // path while this completion is waiting for the main actor.
                guard ProjectLibrary.identity(of: copy) == identity else { throw CocoaError(.fileWriteUnknown) }
                recoveryTask = nil
                oversizeRecovery = nil
                packageIdentity = identity
                fileName.opened(named: project.name)
                moveSettled()
                savedProject = project
                saveError = nil
                packageMoved(from: currentURL ?? source, to: copy)
                let name = copy.deletingPathExtension().lastPathComponent
                let notice = "Saved a separate song as \(name). The original is unchanged."
                lastError = [notice, project.newerBuildNotice].compactMap { $0 }.joined(separator: " ")
                // Edits can continue while the first snapshot is in flight.
                if store.project != project { saveNow() }
                let performances = recoveryPerformances
                recoveryPerformances.removeAll()
                for (original, clip) in performances where store.project.clip(clip) != nil {
                    keepMPEPerformance(original, clip: clip)
                }
            } catch {
                recoveryTask = nil
                log.error("recovery copy failed — \(error.localizedDescription, privacy: .private)")
                saveError = "Could not copy the whole song. Your changes are still open. Check free space and the original files, then try saving again."
            }
        }
        return false
    }

    private func endRecoveryBackgroundTime() {
        #if canImport(UIKit)
        guard recoveryBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(recoveryBackgroundTask)
        recoveryBackgroundTask = .invalid
        #endif
    }

    func recoverySettled() async {
        await recoveryTask?.value
    }

    /// Writes the open song now if it changed since the last write. False when it could not.
    @discardableResult
    func saveNow() -> Bool {
        pendingSave?.cancel()
        pendingSave = nil
        // A write that fails starts the wait again too, so a failing disk is tried every
        // `autosaveLongest`, not at every change.
        firstUnsavedChange = nil
        guard recoveryTask == nil else { return false }
        // Before the check below: a rename written while the package was busy still has to move
        // it, though nothing is left to write; and audio still at a free name moves in.
        followRenamedSong()
        settleLeftBehind()
        guard currentURL != nil, store.project != savedProject else {
            // Undo back to the written state leaves nothing unsaved.
            saveError = nil
            clearLandedMIDITakes()
            return true
        }
        if oversizeRecovery != nil { return ensureRecoveryCopy() }
        starterKeepsItsOwnPackage()
        let gone = followMovedPackage() ?? nameTakenFrom
        guard let url = currentURL else { return true }
        let project = store.project
        let isNew = !FileManager.default.fileExists(atPath: url.appendingPathComponent(ProjectLibrary.documentName).path)
        let folderWasThere = FileManager.default.fileExists(atPath: url.path)
        do {
            try library.write(project, to: url)
            keepTakesInFlightNewer(in: url)
            packageIdentity = ProjectLibrary.identity(of: url)
            if let gone {
                // Written again so the changes are kept; the line says what the package took along.
                lastError = project.media.isEmpty
                    ? "\(gone) was moved or deleted in the Files app, so Echoelmusic saved it again with your changes."
                    : "\(gone) was moved or deleted in the Files app with its audio files. Echoelmusic saved it again with your changes, without that audio."
                if nameTakenFrom != nil {
                    lastError = (lastError ?? "") + " Another song has that name now, so this one is \(url.deletingPathExtension().lastPathComponent)."
                }
                nameTakenFrom = nil
                formerIdentity = nil
            }
            savedProject = project
            isUnwritten = false
            clearLandedMIDITakes()
            // Only its own line: a write says nothing about an export or an import, and clearing
            // `lastError` here took "Exported without …" away two seconds after the export's own
            // plugin capture changed the song (review 2026-10-22).
            saveError = nil
            if isNew { releaseHold(on: url) }
            // If Files removed the package, its old identity prevented a move before
            // this write. Finish the requested rename now that this new folder is ours.
            if isNew, gone != nil { followRenamedSong() }
            refresh()
            return true
        } catch {
            log.error("save failed — \(error.localizedDescription, privacy: .private)")
            saveError = "Could not save. Your changes are still open."
            // The write makes the folder before it writes the document, so a failed first write
            // leaves the song's own folder there: the next try writes into it, instead of taking
            // it for another song's and leaving one empty package per try (fifth night review).
            if !folderWasThere, isUnwritten || awaitsFirstWriteAtFreeName,
               FileManager.default.fileExists(atPath: url.path) {
                starterMadeFolder = true
            }
            return false
        }
    }

    /// Renames the open song — one undo step, written at once — and its package takes the new
    /// name. The door checks the name: trimmed, not empty, not too long. An Undo or a Redo of the
    /// rename moves the package again with the next write.
    func renameSong(to name: String) {
        // The same name again would be an undo step that changes nothing.
        guard name.trimmingCharacters(in: .whitespacesAndNewlines) != store.project.name else { return }
        do {
            try store.perform([.renameProject(name: name)], title: "Rename Song")
        } catch {
            lastError = "Could not rename the song. Try again with another name."
            return
        }
        saveNow()
    }

    /// Something reads or writes into the package right now. Moving it under that work would lose
    /// what it writes, or leave it reading from a folder that is gone. The Rename door waits for
    /// it too, so a rename moves at once; only an Undo or a Redo of one can wait.
    var packageIsBusy: Bool { isImporting || isExporting || isLoadingMedia || !takesInFlight.isEmpty }

    /// The open song's name changed, so its package takes the new name — at once, or when the
    /// work on the package ends. A move that fails leaves the package where it is, says so once,
    /// and is tried again at the next write.
    private func followRenamedSong() {
        guard oversizeRecovery == nil else { return }
        let name = store.project.name
        // Nothing owed — the move went through, or an Undo took the name back.
        guard fileName.isDue(for: name) else {
            moveSettled()
            return
        }
        guard fileName.shouldMove(for: name, busy: packageIsBusy) else { return }
        // Files may have moved this package and put a different song at its old URL.
        // Resolve identity before rename, including a deferred rename after an import.
        followMovedPackage()
        guard let url = currentURL else { return }
        if let packageIdentity, ProjectLibrary.identity(of: url) != packageIdentity { return }
        if (isUnwritten || awaitsFirstWriteAtFreeName)
            && (!starterMadeFolder || !FileManager.default.fileExists(atPath: url.path)) {
            // Nothing on disk is the song's yet — the starter's, or a song waiting at a free name —
            // so there is nothing to move: it only takes another free name. A folder there that it
            // did not make is another song's, and is never renamed (fifth night review, 2026-10-23).
            fileName.followed(name)
            currentURL = library.newURL(for: name)
            starterMadeFolder = false
            return
        }
        do {
            let moved = try library.rename(url, to: name)
            fileName.followed(name)
            if moved != url { packageMoved(from: url, to: moved) }
            moveSettled()
        } catch let stranded as ProjectLibrary.RenameStranded {
            // A change of case failed half way and could not go back: the package is under the
            // name in between. The song follows it there, rather than the next write making a
            // second package, without the audio, under the old name. The next write tries again.
            // It follows no name there, so an Undo back to the old name still moves it home.
            fileName.stranded()
            packageMoved(from: url, to: stranded.url)
            moveFailed(stranded.underlying, fileNow: stranded.url)
        } catch {
            moveFailed(error, fileNow: url)
        }
    }

    /// The open, written song's package is no longer where the app left it: renamed or moved in
    /// the Files app while it was open, or deleted there. A rename inside the library is followed,
    /// so the next write lands in the package with the media instead of creating a second one
    /// under the old name with nothing but the document — which the next launch then opened as
    /// the newest song, its audio silent (audit 2026-10-23). Returns the song's old file name when
    /// the package is nowhere in the library, so the write that follows creates it again and says so.
    /// A package at the old path that is not the open song's — another song renamed to its name —
    /// is never written over: the open song is written again under a free name (review 2026-10-23).
    @discardableResult
    private func followMovedPackage() -> String? {
        guard !isUnwritten, let url = currentURL else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        if awaitsFirstWriteAtFreeName {
            // The song's own package back in the library, under whatever name — moved back in
            // Files: the song follows it and is written there with its audio again (fourth night
            // review, 2026-10-23: it was split off as a new song without its media). What a take
            // or an import wrote at the free name meanwhile goes along at once, where the song is
            // now; a file still being written moves when it lands (fifth and sixth night reviews).
            if let formerIdentity, let back = library.package(formerIdentity) {
                log.info("the open song's package came back into the library; it follows")
                packageIdentity = formerIdentity
                nameTakenFrom = nil
                self.formerIdentity = nil
                fileName = formerFileName
                let made = starterMadeFolder && back != url
                starterMadeFolder = false
                if back != url { packageMoved(from: url, to: back) }
                if made { gather(from: url) }
                return nil
            }
            // No identity of its own there yet: a document at the free name is another song's, and
            // so is a folder no take or import of this song made.
            let files = FileManager.default
            let arrived = files.fileExists(atPath: url.appendingPathComponent(ProjectLibrary.documentName).path)
                || (!starterMadeFolder && files.fileExists(atPath: url.path))
            guard arrived else { return nameTakenFrom }
            log.info("another song arrived at the open song's free name; it moves on to the next")
            starterMadeFolder = false
            packageMoved(from: url, to: library.newURL(for: nameTakenFrom ?? name))
            return nameTakenFrom
        }
        switch library.whereabouts(of: url, identity: packageIdentity) {
        case .inPlace:
            return nil
        case .renamed(let moved):
            log.info("the open song's package was renamed outside; it follows")
            packageMoved(from: url, to: moved)
            return nil
        case .nameTaken(let free):
            guard oversizeRecovery == nil else { return name }
            log.info("another song took the open song's name outside; it is written under a free one")
            packageMoved(from: url, to: free)
            // The song's own package is gone and the free name has never held it: the next write
            // is a first write. What happened is owed to the status line until a write says it,
            // whichever caller found it (second night review, 2026-10-23).
            formerIdentity = packageIdentity
            formerFileName = fileName
            packageIdentity = nil
            nameTakenFrom = name
            starterMadeFolder = false
            return name
        case .gone:
            return name
        }
    }

    /// Moves the audio a take or an import of the open song wrote into `folder` — the free name it
    /// waited at — into the package it writes to now, at once, so neither a song switch nor the
    /// app's end can leave it behind (sixth night review, 2026-10-23: deferred, it went missing,
    /// or into a package path that was stale by then). A take or an import still writing there is
    /// left to move its own file when it lands (`bring`, `settleLeftBehind`). A file that cannot
    /// move stays, and the line says where; the folder goes only when nothing is left in it.
    private func gather(from folder: URL) {
        guard let here = currentURL, folder != here else { return }
        let fm = FileManager.default
        // A document there is another song's that arrived since: nothing in it is touched.
        guard !fm.fileExists(atPath: folder.appendingPathComponent(ProjectLibrary.documentName).path) else { return }
        let media = folder.appendingPathComponent(MediaFile.directory)
        let names = (try? fm.contentsOfDirectory(atPath: media.path)) ?? []
        var writing = Set(takesInFlight.ids.map { "\($0)" })
        if let importingMedia { writing.insert("\(importingMedia)") }
        var stayed = 0
        // An import or a take still under way may write here though its file is not there yet —
        // the copy starts a hop later — so the folder waits for it to land instead of going while
        // the import is about to write into it (seventh night review, 2026-10-23).
        var waiting = importingMedia != nil || !takesInFlight.isEmpty
        for name in names {
            if writing.contains((name as NSString).deletingPathExtension) {
                waiting = true
                continue
            }
            let target = here.appendingPathComponent(MediaFile.directory).appendingPathComponent(name)
            if !bring(media.appendingPathComponent(name), to: target, into: here) { stayed += 1 }
        }
        if stayed > 0 {
            let line = "\(stayed == 1 ? "An audio file" : "\(stayed) audio files") of this song stayed in the folder \(folder.deletingPathExtension().lastPathComponent) in the Files app."
            lastError = lastError.map { "\($0) \(line)" } ?? line
            return
        }
        if waiting {
            leftBehind = folder
            return
        }
        // Only empty folders go: a remove of a folder that still holds anything would take it along.
        if (try? fm.contentsOfDirectory(atPath: media.path))?.isEmpty == true { try? fm.removeItem(at: media) }
        if (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? fm.removeItem(at: folder) }
    }

    /// A take or an import that wrote into `leftBehind` has landed: what is left there moves in,
    /// where the song is now, and the folder goes.
    private func settleLeftBehind() {
        guard let folder = leftBehind, !isImporting, takesInFlight.isEmpty else { return }
        leftBehind = nil
        followMovedPackage()
        gather(from: folder)
    }

    /// Moves the audio file at `source` to `target` in the package at `here`, unless it is there
    /// already. True when it is at `target` now. A package folder this makes for a song not yet
    /// written there is the song's own (`starterMadeFolder`).
    private func bring(_ source: URL, to target: URL, into here: URL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) { return true }
        guard source != target, fm.fileExists(atPath: source.path) else { return false }
        let makes = !fm.fileExists(atPath: here.path)
        do {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if makes, isUnwritten || awaitsFirstWriteAtFreeName { starterMadeFolder = true }
            try fm.moveItem(at: source, to: target)
            return true
        } catch {
            let failure = error as NSError
            log.error("media move failed — \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
            return false
        }
    }

    /// The open song's package is at `moved` now.
    private func packageMoved(from url: URL, to moved: URL) {
        currentURL = moved
        // A launch that dies now holds the song by the name it has now.
        if quarantine.opening == url.lastPathComponent { noteOpening(moved.lastPathComponent) }
        // The name may be a held song's that was deleted in Files; the hold was for that song.
        releaseHold(on: moved)
        refresh()
    }

    /// The package could not take the song's name; it is at `url` now, under the name it had or
    /// under the one in between a change of case.
    private func moveFailed(_ error: Error, fileNow url: URL) {
        // Domain and code only: the description spells both song names.
        let failure = error as NSError
        log.error("rename move failed — \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
        // One sentence, true in every state that gets here: after a rename, after an Undo back to
        // the old name, and for a song that opened from a name in between, where nobody renamed
        // anything (review 007 round 1). It names where the file is, so it changes only with that,
        // and says what lags behind, the file, so it never reads as a failed save (round 2).
        let file = url.deletingPathExtension().lastPathComponent
        let line = "Only the file lags behind: in the Files app the song is called \(file) for now, and Echoelmusic tries to rename the file when it next saves."
        // Said once; a later failure that left the file somewhere else says where it is now.
        guard line != failedMoveLine else { return }
        moveSettled()
        failedMoveLine = line
        // Beside, not over, what the work just finished said (an export's "Exported without …").
        lastError = lastError.map { "\($0) \(line)" } ?? line
    }

    /// Nothing is owed for the file name any more, so the line a failed move added is no longer
    /// true and goes; whatever else the status line says stays.
    private func moveSettled() {
        guard let line = failedMoveLine else { return }
        failedMoveLine = nil
        guard let shown = lastError, shown.contains(line) else { return }
        let rest = shown.replacingOccurrences(of: line, with: "").trimmingCharacters(in: .whitespaces)
        lastError = rest.isEmpty ? nil : rest
    }

    /// Keep a file that a share sheet already owns intact even if a later
    /// export of the same song fails, is cancelled, or produces silence.
    nonisolated private static func newShareDirectory() throws -> URL {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    /// Renders the open song to a 24-bit WAV in a temporary folder, off the main thread,
    /// and returns its URL for the share sheet. Plugins play from fresh copies loaded with the
    /// settings they have right now; one that cannot load is named in `lastError` and left out.
    /// When another song opens before the file is handed out, the export stops and says so.
    /// At `loudness` Off the file is written as the render hands it over, as it always was. With a
    /// target the render goes to a 32-bit float file beside it first — a mix past full scale is
    /// then lowered, not clipped — and is brought to the target from there (`MixLoudness`).
    ///
    /// With `headphoneSpatial`, the file is the Spatial Headphone Mix — the mix as Headphone Spatial
    /// monitoring plays it (`OfflineRender.render(headphoneSpatial:)`) — named apart from the stereo one.
    func exportWAV(plugins: PluginHost, loudness: ExportLoudness = .exportDefault,
                   headphoneSpatial: Bool = false) async -> URL? {
        guard !isExporting else { return nil }
        isExporting = true
        defer {
            isExporting = false
            followRenamedSong()
        }
        guard let directory = try? Self.newShareDirectory() else {
            lastExportIsNews = false
            lastError = "Could not prepare the WAV export. Check the free space and try again."
            return nil
        }
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: directory) } }
        switch await renderMix(plugins: plugins, loudness: loudness, headphoneSpatial: headphoneSpatial,
                               measuresSections: true, shareDirectory: directory) {
        case .rendered(let file, let report, let without, _):
            keep = true
            lastExportLoudness = report
            lastExportIsNews = true
            // A valid silent reference can be intentional. Keep the file and all
            // existing warnings, but tell the musician before they share it.
            if lastWAVIsSilent {
                let warning = "The exported WAV is silent. Check mute, solo, routing and media before sharing."
                lastError = [without, warning].compactMap { $0 }.joined(separator: " ")
            } else {
                lastError = without
            }
            return file
        case .silent(let why, _):
            lastExportIsNews = false
            lastError = why
            return nil
        case .failed(let message):
            // The loudness of an earlier export must not stand under this failure as its result.
            lastExportIsNews = false
            lastError = message
            return nil
        case .stopped:
            return nil
        }
    }

    /// The song, package and decoded-media generation used to make the mix. In a movie the
    /// tempo map, picture edits and Field must come from this same value, not the live editor.
    private struct MixSnapshot {
        let project: Project
        let package: URL?
        let identity: ProjectLibrary.PackageIdentity?
        let mediaRevision: Int
    }

    /// The app keeps the package busy while exporting. Refuse known media changes, including a
    /// package replaced at the same path in Files; a stable URL alone does not identify a song.
    private func filmMediaMatches(_ snapshot: MixSnapshot) -> Bool {
        guard currentURL == snapshot.package, mediaRevision == snapshot.mediaRevision,
              store.project.media == snapshot.project.media else { return false }
        if let package = snapshot.package, let identity = snapshot.identity {
            return ProjectLibrary.identity(of: package) == identity
        }
        return true
    }

    /// How the render of the mix ended — one value where `exportWAV` answered nil for every ending
    /// but one. The two movie exports render the mix first and read each nil as "the song has no
    /// sound": a render that failed went on to a film without sound, whose own success then cleared
    /// the failure's line, and the line naming what the mix was rendered without went the same way.
    private enum MixRender {
        /// The file, how loud it came out, and the line naming what it was rendered without (nil
        /// when it lacks nothing).
        case rendered(file: URL, report: MixLoudness.Report, without: String?, snapshot: MixSnapshot)
        /// The arrangement renders no sound; `why` is the line that says what is missing.
        case silent(why: String, snapshot: MixSnapshot)
        /// The render failed and no file is left; `message` is the line for the musician.
        case failed(message: String)
        /// Another song was opened meanwhile; `exportStopped` has said so.
        case stopped
    }

    /// The render behind `exportWAV`, for a caller that holds the export (`isExporting`). It writes
    /// the file and answers how that went; the status line and the loudness line are the caller's,
    /// because a movie export renders the mix on its way and that file is not its result.
    ///
    /// With `measuresSections` the finished file is read back once more for the loudness of each
    /// stretch between the song's markers; a failure there leaves the sections out and never the export.
    private func renderMix(plugins: PluginHost, loudness: ExportLoudness, headphoneSpatial: Bool,
                           measuresSections: Bool = false, approvedProject: Project? = nil,
                           forStereoMovie: Bool = false, shareDirectory: URL? = nil) async -> MixRender {
        let rate = 48_000.0
        defer { restoreLive(plugins, afterOfflineAt: rate) }
        let exportedSong = songsOpened
        let songName = openSongName
        // The song's audio files decode after it opens. A render before they arrive left its
        // sampler and audio parts silent, with no word about it (review 2026-10-19).
        await mediaLoaded(for: exportedSong)
        guard exportedSong == songsOpened else {
            _ = exportStopped(songName)
            return .stopped
        }
        let captured = plugins.store(into: store)
        if let approvedProject, !captured || store.project != approvedProject {
            return .failed(message: "The song or its plug-ins changed. Find clips again before rendering.")
        }
        // The song and its audio are taken together, with no wait between them: a song opened
        // while the plugins load must not lend this one its buffers (review 2026-10-22).
        let snapshot = MixSnapshot(project: store.project, package: currentURL, identity: packageIdentity,
                                   mediaRevision: mediaRevision)
        let project = snapshot.project
        let buffers = samples
        let unread = Self.unreadMedia(in: project, buffers: buffers, notLoaded: unfitMedia)
#if ECHOEL_MEDIA_ACCEPTANCE
        if forStereoMovie { didCaptureStereoMixForAcceptance?() }
#endif
        let offline = await plugins.offlineUnits(for: project, sampleRate: rate)
        let name = ProjectLibrary.safeFileName(for: headphoneSpatial ? "\(songName) (Headphone Spatial)" : songName)
        let folder = shareDirectory ?? FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        // Movie mixes are private scratch files, including the Field alpha export.
        let url = folder.appendingPathComponent(shareDirectory == nil ? UUID().uuidString : name)
            .appendingPathExtension("wav")
        // With a target, the render's own file sits beside the export until it is brought there.
        let renderFile = !loudness.changesMix ? url : folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        let depth: WAVFile.BitDepth = !loudness.changesMix ? .twentyFour : .float32
        // Block by block into the file: a long song never sits in memory whole.
        // Measured on the way, as the file receives it (BS.1770 / EBU R 128).
        let mixWork = Task.detached(priority: .userInitiated) { () -> Result<(report: MixLoudness.Report, frames: Int, sectionsFailed: Bool), Error> in
            Result {
                try Task.checkCancellation()
                // The finished file `url`, read back for the stretches between the markers.
                func finished(_ report: MixLoudness.Report, _ frames: Int) -> (report: MixLoudness.Report, frames: Int, sectionsFailed: Bool) {
                    guard measuresSections, frames > 0 else { return (report, frames, false) }
                    do {
                        var withSections = report
                        withSections.sections = try MixLoudness.sectionReadings(ofFileAt: url, project: project)
                        return (withSections, frames, false)
                    } catch {
                        return (report, frames, true)
                    }
                }
                // A song longer than one WAV file holds is refused before the first block, not
                // after hours of rendering: RIFF counts its size in 32 bits (review 2026-10-28, 2.3).
                guard OfflineRender.fixedFrameCount(project, sampleRate: rate, samples: buffers)
                        <= Int64(WAVFile.maximumFrames(depth)) else { throw WAVWriter.WriteError.tooLong }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let writer = try WAVWriter(url: renderFile, sampleRate: rate, bitDepth: depth)
                var meter = LoudnessMeter(sampleRate: rate)
                let frames: Int
                do {
                    frames = try OfflineRender.render(project, sampleRate: rate, samples: buffers, units: offline.units,
                                                 effects: offline.chains.mapValues { $0 as [any HostedProcessor] },
                                                 masterEffects: offline.masterChain,
                                                 headphoneSpatial: headphoneSpatial) { left, right, count in
                        try Task.checkCancellation()
                        try writer.append(left: left, right: right, count: count)
                        meter.process(left: left, right: right, count: count)
                    }.frameCount
                    guard offline.renderFailures == 0 else { throw PluginRenderFailed() }
                    // The song's markers ride along as cue points (PRO-W1).
                    try writer.finish(cues: WAVFile.cues(for: project, sampleRate: rate))
                } catch {
                    try? FileManager.default.removeItem(at: renderFile)
                    throw error
                }
                let measured = LoudnessNormalizer.Measurement(meter)
                guard loudness.changesMix else {
                    return finished(MixLoudness.Report(measured).includingChanges(from: writer), frames)
                }
                defer { try? FileManager.default.removeItem(at: renderFile) }
                guard frames > 0 else { return finished(MixLoudness.Report(measured), 0) }
                let report = try MixLoudness.write(renderFile, measured: measured, loudness: loudness, to: url,
                                                   cues: WAVFile.cues(for: project, sampleRate: rate))
                return finished(report.includingChanges(from: writer), frames)
            }
        }
        let result = await withTaskCancellationHandler { await mixWork.value } onCancel: { mixWork.cancel() }
        if Task.isCancelled {
            if case .success = result { try? FileManager.default.removeItem(at: url) }
            return .stopped
        }
        // The file is the earlier song's; shared from the next one's screen it would pass for that
        // one, and its loudness and missing plugins are not that song's news.
        guard exportedSong == songsOpened else {
            if case .success = result { try? FileManager.default.removeItem(at: url) }
            _ = exportStopped(songName)
            return .stopped
        }
        switch result {
        case .success(let rendered) where rendered.frames == 0:
            try? FileManager.default.removeItem(at: url)
            return .silent(why: Self.nothingToExport(audio: unread), snapshot: snapshot)
        case .success(let rendered):
            if rendered.sectionsFailed { log.error("section loudness could not be read from the exported file") }
            return .rendered(file: url, report: rendered.report,
                             without: Self.exportedWithout(plugins: offline.missing, audio: unread), snapshot: snapshot)
        case .failure(let error):
            log.error("export failed — \(error.localizedDescription, privacy: .private)")
            // The float file a target renders to holds three hours where the 24-bit file holds four.
            let tooLong = !loudness.changesMix
                ? "The song is longer than a WAV file can hold (about four hours at 24-bit, 48 kHz). Shorten the arrangement and export again."
                : "The song is too long to bring to a loudness (about three hours at 48 kHz). Set WAV Loudness to Off, or shorten the arrangement, and export again."
            let message: String = error is PluginRenderFailed
                ? "A plugin stopped rendering during the export, so the file would have had gaps. Nothing was saved."
                : error as? WAVWriter.WriteError == .tooLong
                ? tooLong
                : "Could not export the song. Try again; if it fails again, share the diagnostics from About Echoelmusic."
            return .failed(message: message)
        }
    }

    /// What a film export makes of its mix: the file — nil for a song without sound, whose film
    /// goes without — and the line naming what the mix was rendered without. Nil when there is no
    /// film to make: the render failed, which is said here, or another song was opened.
    private func filmMix(_ mixed: MixRender) -> (file: URL?, without: String?, snapshot: MixSnapshot)? {
        switch mixed {
        case .rendered(let file, _, let without, let snapshot):
            return (file: file, without: without, snapshot: snapshot)
        case .silent(_, let snapshot):
            return (file: nil, without: nil, snapshot: snapshot)
        case .failed(let message):
            // The loudness of an earlier export must not stand under this failure as its result.
            lastExportIsNews = false
            lastError = message
            return nil
        case .stopped:
            return nil
        }
    }

    /// Renders each stem of the open song (`OfflineRender.stems`) to a 24-bit WAV in one folder
    /// named after the song, every file at the mix's length so they line up at bar 1 in any DAW,
    /// with the song's MIDI file beside them when the arrangement plays a note. Returns the folder
    /// for the share sheet. The stems leave out the master's inserts: they add up to the mix
    /// before those. Each render loads its plugins afresh, so no stem starts with a tail an
    /// earlier render left in an effect. Each stem renders first into a 32-bit float file of its
    /// own, measured on the way; then all are written through ONE gain, the loudest stem's true
    /// peak brought down to −1 dBTP (`ExportLoudness.stemGain`): no stem is clipped in its file,
    /// none is raised, and their balance is unchanged: they still add up to the mix before the
    /// master's inserts, lowered as a whole.
    /// The REAPER option adds a native project to its own folder, referencing these same WAVs.
    func exportStems(plugins: PluginHost, forREAPER: Bool = false) async -> URL? {
        guard !isExporting else { return nil }
        isExporting = true
        defer {
            isExporting = false
            exportProgress = nil
            followRenamedSong()
        }
        let rate = 48_000.0
        defer { restoreLive(plugins, afterOfflineAt: rate) }
        let exportedSong = songsOpened
        let songName = openSongName
        await mediaLoaded(for: exportedSong)
        guard exportedSong == songsOpened else { return exportStopped(songName) }
        plugins.store(into: store)
        let project = store.project
        let buffers = samples
        let unread = Self.unreadMedia(in: project, buffers: buffers, notLoaded: unfitMedia)
        let stems = OfflineRender.stems(of: project, samples: buffers)
        guard !stems.isEmpty else {
            lastExportIsNews = false
            lastError = unread.isEmpty
                ? "No track that plays is heard in the mix: unmute one to export its stem."
                : Self.nothingToExport(audio: unread)
            return nil
        }
        // A stem left by an earlier export of a track that is gone must not ride along.
        let name = ProjectLibrary.safeFileName(for: songName)
        guard let directory = try? Self.newShareDirectory() else {
            lastExportIsNews = false
            lastError = "Could not prepare the stem export. Check the free space and try again."
            return nil
        }
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: directory) } }
        let folder = directory.appendingPathComponent(name + (forREAPER ? " REAPER" : " Stems"), isDirectory: true)
        // The float files the stems render to first, until the set's one gain is known.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
            .appendingPathComponent("Stems " + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        exportProgress = "Measuring the song…"
        let measuring = await plugins.stemUnits(for: project, sampleRate: rate, samples: buffers)
        guard exportedSong == songsOpened else { return exportStopped(songName) }
        // The mix's length as the stems sum to it: without the master's inserts.
        let measured: Result<Int, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                // Refused before the measuring render, not after it and the first stem: no float file
                // a stem renders to first holds a song past `WAVFile.maximumFrames(.float32)`, about
                // three hours (review 2026-10-28, 2.3).
                let limit = WAVFile.maximumFrames(.float32)
                guard OfflineRender.fixedFrameCount(project, sampleRate: rate, samples: buffers) <= Int64(limit) else {
                    throw WAVWriter.WriteError.tooLong
                }
                let files = FileManager.default
                try files.createDirectory(at: folder, withIntermediateDirectories: false)
                try files.createDirectory(at: scratch, withIntermediateDirectories: true)
                let length = OfflineRender.render(project, sampleRate: rate, samples: buffers, units: measuring.units,
                                                  effects: measuring.chains.mapValues { $0 as [any HostedProcessor] }, masterEffects: measuring.preMaster) { _, _, _ in }
                    .frameCount
                // The ring-out can carry the mix past the limit where the song alone fit.
                guard length <= limit else { throw WAVWriter.WriteError.tooLong }
                return length
            }
        }.value
        var outcome = measured.map { _ in () }
        // A plugin that loads for one render and not the next is missing from some stems: named.
        var missing = measuring.missing
        if case .success(0) = measured, exportedSong == songsOpened {
            try? FileManager.default.removeItem(at: folder)
            lastExportIsNews = false
            lastError = Self.nothingToExport(audio: unread)
            return nil
        }
        // The one gain the set took, dB; 0 where no stem passed the ceiling.
        var loweredBy = 0.0
        if case .success(let length) = measured {
            var rendered: [(source: URL, file: URL)] = []
            var truePeaks: [Double] = []
            for (index, stem) in stems.enumerated() {
                exportProgress = "Exporting stem \(index + 1) of \(stems.count)…"
                let offline = await plugins.stemUnits(for: project, sampleRate: rate, samples: buffers)
                guard exportedSong == songsOpened else { break }
                for plugin in offline.missing where !missing.contains(plugin) { missing.append(plugin) }
                let source = scratch.appendingPathComponent("\(index)").appendingPathExtension("wav")
                let result: Result<Double, Error> = await Task.detached(priority: .userInitiated) {
                    Result {
                        try Self.renderStem(project, isolating: stem.track, frameCount: length, sampleRate: rate,
                                            samples: buffers, offline: offline, to: source)
                    }
                }.value
                outcome = result.map { _ in () }
                guard case .success(let measuredPeak) = result else { break }
                truePeaks.append(measuredPeak)
                rendered.append((source: source, file: folder.appendingPathComponent(stem.name).appendingPathExtension("wav")))
            }
            if case .success = outcome, exportedSong == songsOpened {
                let gain = ExportLoudness.stemGain(truePeaks: truePeaks)
                // One stem per task: a song closed while the set is written stops it after the stem
                // in hand, not after the last one.
                for (index, part) in rendered.enumerated() {
                    exportProgress = "Writing stem \(index + 1) of \(rendered.count)…"
                    outcome = await Task.detached(priority: .userInitiated) {
                        Result {
                            // Every stem carries the song's markers as cue points, so they line up in any DAW (PRO-W1).
                            let cues = WAVFile.cues(for: project, sampleRate: rate)
                            try MixLoudness.write(part.source, gain: gain, to: part.file, cues: cues)
                            // Done with: the device never holds the whole set twice over.
                            try? FileManager.default.removeItem(at: part.source)
                        }
                    }.value
                    guard case .success = outcome, exportedSong == songsOpened else { break }
                }
                // Only a whole set took the gain; a song closed on the way leaves it at 0.
                if case .success = outcome, exportedSong == songsOpened { loweredBy = gain }
            }
            if case .success = outcome, exportedSong == songsOpened, forREAPER {
                let files = zip(stems, rendered).map { (track: $0.0.track, fileName: $0.1.file.lastPathComponent) }
                let file = folder.appendingPathComponent(name).appendingPathExtension("rpp")
                outcome = await Task.detached(priority: .userInitiated) {
                    Result {
                        let text = REAPERStemProject.text(for: project, stemFiles: files, frameCount: length, sampleRate: Int(rate))
                        try Data(text.utf8).write(to: file, options: .atomic)
                    }
                }.value
            }
            if case .success = outcome, exportedSong == songsOpened, project.arrangementHasEvents {
                let file = folder.appendingPathComponent(name).appendingPathExtension("mid")
                outcome = Result { try MIDIFile.data(for: project).write(to: file, options: .atomic) }
            }
        }
        // Half a set of stems is no export: what was written goes, whatever stopped it.
        guard !Task.isCancelled else { return nil }
        guard exportedSong == songsOpened, case .success = outcome else {
            guard exportedSong == songsOpened else { return exportStopped(songName) }
            if case .failure(let error) = outcome {
                log.error("stem export failed — \(error.localizedDescription, privacy: .private)")
                lastExportIsNews = false
                lastError = error is PluginRenderFailed
                    ? "A plugin stopped rendering during the export, so the stems would have had gaps. Nothing was saved."
                    : error as? WAVWriter.WriteError == .tooLong
                    ? "The song is too long to export as stems (about three hours at 48 kHz). Shorten the arrangement and export again."
                    : "Could not export the stems. Check the free space and try again; if it fails again, share the diagnostics from About Echoelmusic."
            }
            return nil
        }
        // A set of stems has no one loudness: the line under the transport spoke of an earlier
        // file, and "Last export" would now name the wrong one.
        lastExportLoudness = nil
        lastExportIsNews = false
        var notes = [Self.exportedWithout(plugins: missing, audio: unread)].compactMap { $0 }
        if project.masterInserts.contains(where: { !$0.isBypassed }) {
            notes.append("The stems leave out the master effects: together they are the mix before those.")
        }
        if loweredBy < 0 {
            // Under 0.05 dB one decimal would read "0.0 dB", a lowering that reads as none.
            let amount = -loweredBy < 0.05 ? "less than " + NumberText.string(0.1, decimals: 1, unit: "dB")
                : NumberText.string(-loweredBy, decimals: 1, unit: "dB")
            notes.append("All stems were lowered together by " + amount
                         + " so none peaks above −1 dBTP; their balance is unchanged.")
        }
        if let missing = MIDIFile.leftOut(of: project) { notes.append(missing) }
        lastError = notes.isEmpty ? nil : notes.joined(separator: " ")
        keep = true
        return folder
    }

    enum ImmersiveFormat: String, CaseIterable, Sendable {
        case adm = "ADM", iamf = "IAMF"
        var menuTitle: String { self == .adm ? "Export ADM BWF (immersive)…" : "Export IAMF (first-order scene)…" }
    }

    /// One frozen project supplies the object stems, the picture and the optional Field.
    /// No share is possible before both outputs have been checked.
    private struct ImmersiveFilm: Sendable {
        let options: VideoExport.Options
        let look: FieldLookChoice
        let pass: FieldLayerPass?
    }

    private func immersiveWork<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let work = Task.detached(priority: .userInitiated, operation: operation)
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    func exportImmersive(_ format: ImmersiveFormat, plugins: PluginHost,
                         rotation: FirstOrderRotation = .identity) async -> URL? {
        await renderImmersive(format, plugins: plugins, rotation: rotation, film: nil)
    }

    private func renderImmersive(_ format: ImmersiveFormat, plugins: PluginHost,
                                 rotation: FirstOrderRotation, film: ImmersiveFilm?) async -> URL? {
        guard !isExporting, !Task.isCancelled else { return nil }
        isExporting = true
        lastExportIsNews = false
        defer {
            isExporting = false
            exportProgress = nil
            followRenamedSong()
        }
        let rate = 48_000.0
        defer { restoreLive(plugins, afterOfflineAt: rate) }
        let exportedSong = songsOpened
        let songName = openSongName
        await mediaLoaded(for: exportedSong)
        guard exportedSong == songsOpened else { return exportStopped(songName) }
        guard !Task.isCancelled else { return nil }
        plugins.store(into: store)
        let project = store.project
        let buffers = samples
        let unread = Self.unreadMedia(in: project, buffers: buffers, notLoaded: unfitMedia)
        guard let plan = ADMExport.plan(for: project, samples: buffers) else {
            lastError = unread.isEmpty
                ? "No track that plays is heard in the mix: unmute one to export it."
                : Self.nothingToExport(audio: unread)
            return nil
        }
        let segments = film == nil ? [] : VideoPlan.program(of: project)
        var videoFiles: [MediaID: URL] = [:]
        var grading: [RegionID: ColorGrade] = [:]
        if film != nil {
            guard unread.isEmpty else {
                lastError = "Some sounds could not be loaded. Restore them before exporting the immersive film."
                return nil
            }
            guard !segments.isEmpty else {
                lastError = VideoExport.ExportError.noPicture.errorDescription
                return nil
            }
            for segment in segments {
                guard let media = project.mediaFile(segment.media), let file = mediaURL(media) else {
                    lastError = VideoExport.ExportError.unreadablePicture.errorDescription
                    return nil
                }
                videoFiles[segment.media] = file
            }
            for track in project.tracks where track.kind == .video {
                for region in track.regions { grading[region.id] = region.grade }
            }
        }
        let sources = videoFiles, grades = grading
        let name = ProjectLibrary.safeFileName(for: "\(songName) (\(format.rawValue))")
        let exports = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        let delivery = exports.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let ext = film != nil ? "mp4" : (format == .adm ? "wav" : "iamf")
        let url = delivery.appendingPathComponent(name).appendingPathExtension(ext)
        let scratch = exports.appendingPathComponent(format.rawValue + " " + UUID().uuidString, isDirectory: true)
        var finished = false
        defer {
            try? FileManager.default.removeItem(at: scratch)
            if !finished { try? FileManager.default.removeItem(at: delivery) }
        }
        do {
            exportProgress = "Measuring the song…"
            let measuring = await plugins.stemUnits(for: project, sampleRate: rate, samples: buffers)
            guard exportedSong == songsOpened else { return exportStopped(songName) }
            let measured = try await immersiveWork {
                try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                let render = try OfflineRender.render(project, sampleRate: rate, samples: buffers, units: measuring.units,
                                                      effects: measuring.chains.mapValues { $0 as [any HostedProcessor] },
                                                      masterEffects: measuring.preMaster) { _, _, _ in
                    try Task.checkCancellation()
                }
                guard measuring.renderFailures == 0 else { throw PluginRenderFailed() }
                return render.frameCount
            }
            guard measured > 0 else { lastError = Self.nothingToExport(audio: unread); return nil }
            let length: Int
            let pictureCount: Int
            if film != nil {
                let end = VideoPlan.programEnd(of: project)
                guard let frames = Int(exactly: (end * Double(FieldExport.framesPerSecond)).rounded(.up)) else {
                    throw IAMFMovie.Failure.timing
                }
                let aligned = try IAMFMovie.plan(audioSamples: measured, pictureFrames: frames, fps: FieldExport.framesPerSecond)
                length = aligned.audioSamples
                pictureCount = aligned.pictureFrames
            } else {
                length = measured
                pictureCount = 0
            }
            var missing = measuring.missing
            let files = plan.parts.indices.map { scratch.appendingPathComponent("part-\($0).f32") }
            for (index, part) in plan.parts.enumerated() {
                try Task.checkCancellation()
                guard exportedSong == songsOpened else { return exportStopped(songName) }
                exportProgress = "Rendering \(index + 1) of \(plan.parts.count)…"
                let offline = await plugins.stemUnits(for: project, sampleRate: rate, samples: buffers)
                guard exportedSong == songsOpened else { return exportStopped(songName) }
                for plugin in offline.missing where !missing.contains(plugin) { missing.append(plugin) }
                if film != nil, !missing.isEmpty {
                    throw VideoExport.ExportError.failed("A required plug-in is missing. Restore it and try again.")
                }
                let file = files[index]
                try await immersiveWork {
                    try ADMExport.renderPart(part, of: plan, frameCount: measured, sampleRate: rate, samples: buffers,
                                             units: offline.units,
                                             effects: offline.chains.mapValues { $0 as [any HostedProcessor] },
                                             preMaster: offline.preMaster, to: file)
                    guard offline.renderFailures == 0 else { throw PluginRenderFailed() }
                    // Do not play synth tails past the measured end merely to fill a video frame.
                    if length > measured {
                        let handle = try FileHandle(forWritingTo: file)
                        defer { try? handle.close() }
                        guard try handle.seekToEnd() == UInt64(measured) * 8 else { throw IAMFExport.ExportError.incompleteStem }
                        try handle.truncate(atOffset: UInt64(length) * 8)
                    }
                }
            }
            guard exportedSong == songsOpened else { return exportStopped(songName) }
            exportProgress = film == nil ? "Writing the \(format.rawValue) file…" : "Rendering spatial audio and picture…"
            let sceneGain: Float = try await immersiveWork {
                try FileManager.default.createDirectory(at: delivery, withIntermediateDirectories: true)
                if format == .adm {
                    let layout = ADMExport.layout(plan, title: songName, frameCount: length, sampleRate: rate)
                    try ADMExport.assemble(plan, layout: layout, partFiles: files, frameCount: length, to: url)
                    return 1
                }
                guard let film else {
                    return try IAMFExport.assemble(plan, title: songName, partFiles: files, frameCount: length,
                                                   rotation: rotation, to: url)
                }
                let audio = scratch.appendingPathComponent("scene.iamf")
                let picture = scratch.appendingPathComponent("picture.mp4")
                var levels = film.pass.map { _ in FieldExport.Peaks(sampleRate: rate, partials: !film.look.listening.isEmpty) }
                let gain = try IAMFExport.assemble(plan, title: songName, partFiles: files, frameCount: length,
                                                   rotation: rotation, to: audio) { left, right in
                    levels?.add(left: left, right: right, count: left.count)
                }
                let overlay = film.pass.map {
                    VideoExport.FieldOverPicture(pass: $0, project: project, fromSeconds: 0,
                                                 peaks: levels?.finished ?? [], look: film.look,
                                                 partials: levels?.finishedPartials ?? [])
                }
                try await VideoExport.write(segments: segments, files: sources, grades: grades, mix: nil,
                                            duration: Double(length) / rate, options: film.options, field: overlay,
                                            immersiveFrames: pictureCount, to: picture)
                try Task.checkCancellation()
                try IAMFMovie.write(picture: picture, iamf: audio, to: url)
                return gain
            }
            try Task.checkCancellation()
            guard exportedSong == songsOpened else { return exportStopped(songName) }
            lastExportLoudness = nil
            var notes = [Self.exportedWithout(plugins: missing, audio: unread), ADMExport.leftOut(of: plan)].compactMap { $0 }
            if project.masterInserts.contains(where: { !$0.isBypassed }) {
                notes.append("The \(format.rawValue) file contains the mix before the master effects.")
            }
            if sceneGain < 1 {
                let decibels = String(format: "%.1f", -20 * Foundation.log10(Double(sceneGain)))
                notes.append("The four scene channels were lowered together by \(decibels) dB to prevent clipping.")
            }
            lastError = notes.isEmpty ? nil : notes.joined(separator: " ")
            finished = true
            return url
        } catch {
            if Task.isCancelled || error is CancellationError { return nil }
            if exportedSong != songsOpened { return exportStopped(songName) }
            log.error("Immersive export failed — \(error.localizedDescription, privacy: .private)")
            lastError = error is PluginRenderFailed
                ? "A plug-in stopped rendering. Nothing was saved."
                : (error as? LocalizedError)?.errorDescription ?? "Could not export the \(format.rawValue) file. Check the free space and try again."
            return nil
        }
    }

    /// What the Mix Analysis measured: the mix as the master's effects receive it, each stem's
    /// octave bands, and where two stems share their strongest octave.
    struct MixReport: Sendable {
        let mix: MixAnalysis
        let stemNames: [String]
        let hints: [MaskingHint]
        /// Plugins that could not load; the analysis was made without them.
        let missing: [String]
        /// Which song it measured (`songsOpened`), so a result never lands on another song.
        let song: Int
    }

    /// Measures the open song offline (`MixAnalyzer`): the mix WITHOUT the master's effects — a
    /// suggestion replaces them — and every stem on its own, at the mix's length. Nothing is
    /// written to disk. Nil when another song opened meanwhile, an export runs, or nothing plays.
    func analyzeMix(plugins: PluginHost) async -> MixReport? {
        guard !isExporting else { return nil }
        isExporting = true
        defer {
            isExporting = false
            exportProgress = nil
        }
        // At the rate the live units play at: nothing is written, and a plugin that keeps one sample
        // rate for all its instances would otherwise take the measurement's rate for the live unit
        // too (founder 03.12.2026: chords slid down when the analysis ran).
        // Below 44.1 kHz (a headset in call mode) the top bands would fold onto one frequency, so
        // the analysis keeps 48 kHz there and the live units load again afterwards (`restoreLive`).
        let live = plugins.liveSampleRate ?? 48_000.0
        let rate = live >= 44_100 ? live : 48_000.0
        defer { restoreLive(plugins, afterOfflineAt: rate) }
        let song = songsOpened
        await mediaLoaded(for: song)
        guard song == songsOpened else { return nil }
        plugins.store(into: store)
        let project = store.project
        let buffers = samples
        let stems = OfflineRender.stems(of: project, samples: buffers)
        guard !stems.isEmpty else { return nil }
        exportProgress = "Measuring the mix…"
        let mixUnits = await plugins.offlineUnits(for: project, sampleRate: rate)
        guard song == songsOpened else { return nil }
        let measured: (analysis: MixAnalysis, frames: Int) = await Task.detached(priority: .userInitiated) {
            var analyzer = MixAnalyzer(sampleRate: rate)
            let frames = OfflineRender.render(project, sampleRate: rate, samples: buffers, units: mixUnits.units,
                                              effects: mixUnits.chains.mapValues { $0 as [any HostedProcessor] }) { left, right, count in
                analyzer.process(left: left, right: right, count: count)
            }.frameCount
            return (analyzer.analysis, frames)
        }.value
        guard song == songsOpened, measured.frames > 0 else { return nil }
        var missing = mixUnits.missing
        var levels: [[Double]] = []
        for (index, stem) in stems.enumerated() {
            exportProgress = "Measuring stem \(index + 1) of \(stems.count)…"
            let offline = await plugins.offlineUnits(for: project, sampleRate: rate)
            guard song == songsOpened else { return nil }
            for plugin in offline.missing where !missing.contains(plugin) { missing.append(plugin) }
            let frames = measured.frames
            let bands: [Double] = await Task.detached(priority: .userInitiated) {
                var analyzer = MixAnalyzer(sampleRate: rate, bandsOnly: true)
                _ = OfflineRender.render(project, sampleRate: rate, samples: buffers, units: offline.units,
                                         effects: offline.chains.mapValues { $0 as [any HostedProcessor] },
                                         isolating: stem.track, frameCount: frames) { left, right, count in
                    analyzer.process(left: left, right: right, count: count)
                }
                return analyzer.analysis.bandLevels
            }.value
            levels.append(bands)
        }
        guard song == songsOpened else { return nil }
        return MixReport(mix: measured.analysis, stemNames: stems.map { project.track($0.track)?.name ?? $0.name },
                         hints: MaskingHint.find(stems: levels), missing: missing, song: song)
    }

    /// After an export's fresh units: the live plugins of other makers back at the live rate
    /// (`PluginHost.restoreLiveUnits`), their settings stored in the song first, since they load
    /// with them. Nothing happens when the export made no units or ran at the live rate, or when the
    /// settings could not be stored: a unit loaded without them would lose what the musician set.
    /// For the same reason a single unit whose settings could not be read stays as it is.
    private func restoreLive(_ plugins: PluginHost, afterOfflineAt rate: Double) {
        defer { plugins.offlineUnitsDone() }
        guard plugins.madeOfflineUnits, let live = plugins.liveSampleRate, live != rate else { return }
        guard plugins.store(into: store) else { return }
        plugins.restoreLiveUnits(afterOfflineAt: rate, project: store.project)
    }

    /// Puts `suggestion` on the master in place of its effects, as ONE undo step — only on the
    /// song it was measured on. False when the song changed or the store refused it.
    @discardableResult
    func apply(_ suggestion: MasterSuggestion, measuredOn song: Int) -> Bool {
        guard song == songsOpened else {
            lastError = "The suggestion was measured on another song. Analyse this one first."
            return false
        }
        do {
            try store.perform(suggestion.commands(for: store.project), title: MasterSuggestion.actionTitle)
            return true
        } catch {
            lastError = "Could not apply the master suggestion: \(error.localizedDescription)"
            return false
        }
    }

    /// One stem into `url` as 32-bit float, block by block, at `frameCount` frames, measured on the
    /// way; returns its true peak in dBTP (`LoudnessMeter.silent` for silence). Off the main thread;
    /// a file that fails half-written is left for the caller, which removes its folder.
    private nonisolated static func renderStem(_ project: Project, isolating track: TrackID, frameCount: Int,
                                               sampleRate: Double, samples: [MediaID: SampleBuffer],
                                               offline: OfflineUnits, to url: URL) throws -> Double {
        let writer = try WAVWriter(url: url, sampleRate: sampleRate, bitDepth: .float32)
        var meter = LoudnessMeter(sampleRate: sampleRate)
        _ = try OfflineRender.render(project, sampleRate: sampleRate, samples: samples, units: offline.units,
                                     effects: offline.chains.mapValues { $0 as [any HostedProcessor] },
                                     masterEffects: offline.preMaster, isolating: track, frameCount: frameCount) { left, right, count in
            try writer.append(left: left, right: right, count: count)
            meter.process(left: left, right: right, count: count)
        }
        guard offline.renderFailures == 0 else { throw PluginRenderFailed() }
        try writer.finish()
        return meter.truePeak
    }

    /// What a song's open decoded: the buffers, the files past the budget or the free memory, and
    /// the channels each file's header says a decode keeps.
    private struct LoadedMedia: Sendable {
        let decoded: [MediaID: SampleBuffer]
        let unfit: [MediaFile]
        let short: [MediaFile]
        let channels: [MediaID: Int]
    }

    /// A finished take, decoded — or, when the free memory could not take it, its length and rate
    /// from the file's header, so it joins the song unloaded.
    private enum TakeAudio: Sendable {
        case decoded(SampleBuffer)
        case unloaded(frameCount: Int, sampleRate: Double)
    }

    /// The audio files an export renders as silence, by name, and why.
    private struct UnheardAudio {
        /// Missing from the song package or not decodable.
        var missing: [String] = []
        /// Left out by the song's memory plan on this device.
        var unfit: [String] = []
        /// Not loaded because the memory was not free when the song opened.
        var noFreeMemory: [String] = []
        var isEmpty: Bool { missing.isEmpty && unfit.isEmpty && noFreeMemory.isEmpty }
    }

    /// Why a file is left out when the song holds more audio than the device keeps.
    private static let overBudget = "The song holds more audio than Echoelmusic can keep in memory on this device."
    /// Why a file is left out when the memory was not free to load it.
    private static let noFreeMemory = "There was not enough free memory; Echoelmusic tries again the next time the song opens."

    /// The audio files the arrangement plays that did not decode, by name: they render as
    /// silence, and the export says which and why. Only what it plays — a region, a placed audio
    /// clip, a sampler's sample; a file left in the song by a deleted region, or played only in
    /// the session, is not in the file (review 2026-10-22).
    private static func unreadMedia(in project: Project, buffers: [MediaID: SampleBuffer],
                                    notLoaded: [MediaID: NotLoaded]) -> UnheardAudio {
        // A video track's regions are pictures: no buffer is ever made for them.
        let played = Set(project.tracks.filter { $0.kind != .video }.flatMap { track -> [MediaID] in
            let placed = Set(track.placements.map(\.clip))
            var media = track.regions.map(\.media)
            media += track.clips.filter { placed.contains($0.id) }.compactMap { $0.audio?.media }
            if track.instrument.device == .sampler, let sample = track.instrument.sample { media.append(sample) }
            if let table = track.instrument.heardWavetable { media.append(table) }
            media += track.inserts.filter { !$0.isBypassed }.compactMap(ConvolutionInsert.media(of:))
            return media
        })
        var unheard = UnheardAudio()
        let missingResponses = OfflineRender.unavailableImpulseResponses(in: project, samples: buffers)
        for file in project.media where played.contains(file.id) && (buffers[file.id] == nil || missingResponses.contains(file.id)) {
            switch notLoaded[file.id] {
            case .overBudget: unheard.unfit.append(file.name)
            case .noFreeMemory: unheard.noFreeMemory.append(file.name)
            case nil: unheard.missing.append(file.name)
            }
        }
        return unheard
    }

    /// The line naming what an export was made without, or nil when it lacks nothing.
    private static func exportedWithout(plugins missing: [String], audio unread: UnheardAudio) -> String? {
        var without: [String] = []
        if !missing.isEmpty {
            without.append("Exported without \(missing.joined(separator: ", ")): not available on this device.")
        }
        if !unread.missing.isEmpty {
            without.append("Exported without \(files(unread.missing, kind: "audio ")): missing or unreadable in the song.")
        }
        if !unread.unfit.isEmpty {
            without.append("Exported without \(files(unread.unfit, kind: "audio ")), not loaded: \(overBudget)")
        }
        if !unread.noFreeMemory.isEmpty {
            without.append("Exported without \(files(unread.noFreeMemory, kind: "audio ")), not loaded: \(noFreeMemory)")
        }
        return without.isEmpty ? nil : without.joined(separator: " ")
    }

    /// The render came out empty, so there is no file: an audio file that did not decode or did
    /// not fit, or a region that starts past the end of its file. An empty WAV is no export
    /// (review 2026-10-22).
    private static func nothingToExport(audio unread: UnheardAudio) -> String {
        var why: [String] = []
        if !unread.missing.isEmpty {
            let verb = unread.missing.count == 1 ? "is" : "are"
            why.append("\(files(unread.missing, kind: "audio ")) \(verb) missing or unreadable in the song.")
        }
        if !unread.unfit.isEmpty {
            let verb = unread.unfit.count == 1 ? "is" : "are"
            why.append("\(files(unread.unfit, kind: "audio ")) \(verb) not loaded. \(overBudget)")
        }
        if !unread.noFreeMemory.isEmpty {
            let verb = unread.noFreeMemory.count == 1 ? "is" : "are"
            why.append("\(files(unread.noFreeMemory, kind: "audio ")) \(verb) not loaded. \(noFreeMemory)")
        }
        return why.isEmpty
            ? "Nothing to export: what the arrangement holds renders no sound."
            : "Nothing to export: " + why.joined(separator: " ")
    }

    /// "the audio file “A”", or up to three names and how many more.
    private static func files(_ names: [String], kind: String = "") -> String {
        let shown = names.prefix(3).map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ")
        let more = names.count > 3 ? " and \(names.count - 3) more" : ""
        return "the \(kind)\(names.count == 1 ? "file" : "files") \(shown)\(more)"
    }

    /// Returns once the open song's audio files are decoded, also when reopening it started
    /// another load meanwhile — or at once when another song opened, whose audio the export
    /// would only wait for to throw away.
    private func mediaLoaded(for song: Int) async {
        while let load = mediaLoad, songsOpened == song {
            await load.value
            if mediaLoad == load { return }
        }
    }

    /// What a hand-over wrote: the file or folder, the names of media it did not find, and
    /// anything else it left out as whole sentences.
    private struct HandOver: Sendable {
        let url: URL
        var missing: [String] = []
        var leftOut: [String] = []
    }

    /// Writes a file for another program off the main thread, in a share folder of its own, and
    /// returns it for the share sheet. What it lacks goes on the status line. When another song
    /// opens before it is done, it stops and says so.
    /// `write` asks `Task.checkCancellation()` between its steps.
    private func handOver(_ kind: String, refusal: (Error) -> String?,
                          write: @escaping @Sendable (URL) throws -> HandOver) async -> URL? {
        guard !isExporting else { return nil }
        isExporting = true
        defer { isExporting = false }
        let exportedSong = songsOpened, songName = openSongName
        let working = Task.detached(priority: .userInitiated) { () -> Result<(HandOver, URL), Error> in
            Result {
                let folder = try Self.newShareDirectory()
                do {
                    return (try write(folder), folder)
                } catch {
                    try? FileManager.default.removeItem(at: folder)
                    throw error
                }
            }
        }
        stopHandOver = { working.cancel() }
        let result = await working.value
        stopHandOver = nil
        switch result {
        case let .success((made, folder)):
            guard exportedSong == songsOpened else {
                try? FileManager.default.removeItem(at: folder)
                return exportStopped(songName)
            }
            let missing = made.missing.isEmpty ? [] : ["Exported without \(Self.files(made.missing)): missing in the song."]
            let notes = missing + made.leftOut
            lastError = notes.isEmpty ? nil : notes.joined(separator: " ")
            return made.url
        case .failure(let error):
            guard exportedSong == songsOpened else { return exportStopped(songName) }
            log.error("\(kind, privacy: .public) export failed — \(error.localizedDescription, privacy: .private)")
            lastError = refusal(error) ?? "Could not export the \(kind). Try again."
            return nil
        }
    }

    private func exportStopped(_ song: String) -> URL? {
        log.info("export stopped — another song was opened")
        lastExportIsNews = false
        lastError = "The export of \(song) stopped: you opened or started another song."
        return nil
    }

    /// Play started a fresh status line: the last message and the launch note go, and the last
    /// export's loudness is no longer news. A write no longer clears the message (review
    /// 2026-10-22), so this is where an outcome the user has moved past goes.
    func playStarted() {
        lastError = nil
        launchNote = nil
        earlierSongsNote = nil
        lastExportIsNews = false
    }

    /// The musician read the warning about earlier songs and hides it.
    func hideEarlierSongsWarning() {
        importLaunchWarning = nil
        importLeftOut = 0
        importUnsaved = []
    }

    /// Another song is open: the loudness line and the launch note spoke of the one before it.
    private func anotherSongOpened() {
        songsOpened &+= 1
        lostTakes = TakeRecovery.Found()
        lostMIDITakes = []
        landedMIDITakes = []
        stopHandOver?()
        oversizeRecovery = nil
        recoveryPerformances.removeAll()
        sessionStart = nil
        packageIdentity = nil
        nameTakenFrom = nil
        formerIdentity = nil
        leftBehind = nil
        launchNote = nil
        earlierSongsNote = nil
        lastExportLoudness = nil
        lastExportIsNews = false
    }

    /// The open song as the status lines and the exported files name it: by its file name. Every
    /// new song is called "New Song" inside, so the project's own name says nothing about which
    /// one (review 2026-10-22); two exports of two songs would both arrive as "New Song.wav".
    private var openSongName: String {
        currentURL?.deletingPathExtension().lastPathComponent ?? store.project.name
    }

    /// The open song's title on screen (`ProjectLibrary.title`).
    var songTitle: String {
        ProjectLibrary.title(name: store.project.name, stem: currentURL?.deletingPathExtension().lastPathComponent)
    }

    /// Writes a clean copy of the open song as a package in a temporary folder and returns it for
    /// the share sheet: the song as it stands, with the plugins' settings as they are now, and the
    /// audio files it uses — not a take being recorded or a file it let go. A file it uses that is
    /// gone is named; the copy goes without it.
    func shareSong(plugins: PluginHost, recordedBodyData: RecordedBodySharing = .omit) async -> URL? {
        guard !isExporting else { return nil }
        isExporting = true
        exportProgress = "Preparing the song…"
        defer {
            isExporting = false
            exportProgress = nil
            followRenamedSong()
        }
        let sharedSong = songsOpened
        let songName = openSongName
        plugins.store(into: store)
        let project = store.project
        followMovedPackage()
        let package = currentURL
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
            .appendingPathComponent(ProjectLibrary.safeFileName(for: songName))
            .appendingPathExtension(ProjectLibrary.fileExtension)
        let result: Result<[String], Error> = await Task.detached(priority: .userInitiated) {
            Result { try ProjectLibrary.shareableCopy(of: project, mediaIn: package, at: target,
                                                       recordedBodyData: recordedBodyData) }
        }.value
        guard sharedSong == songsOpened else {
            // The copy of the earlier song is shared with nobody; it does not stay behind.
            if case .success = result { try? FileManager.default.removeItem(at: target) }
            return exportStopped(songName)
        }
        switch result {
        case .success(let missing):
            lastExportIsNews = false
            lastError = missing.isEmpty ? nil : "Shared without \(Self.files(missing, kind: "audio ")): missing from the song."
            return target
        case .failure(let error):
            log.error("share copy failed — \(error.localizedDescription, privacy: .private)")
            lastExportIsNews = false
            lastError = "Could not prepare \(songName) for sharing. Try again."
            return nil
        }
    }

    func keepMPEPerformance(_ original: LiveRouter.OriginalRecordings, clip: ClipID) {
        if oversizeRecovery != nil {
            recoveryPerformances.append((original, clip))
            _ = ensureRecoveryCopy()
            return
        }
        for format in MPEPerformance.Format.allCases {
            do {
                let data = switch format {
                case .midi1: try original.midi1.file(from: 0, until: original.frames, sampleRate: 48_000)
                case .midi2: try original.midi2.file(until: original.frames)
                }
                guard let data else { continue }
                guard saveNow(), let package = currentURL else { throw CocoaError(.fileWriteUnknown) }
                try MPEPerformance.save(data, for: clip, in: package, format: format)
                if format == .midi1 { mpeClips.insert(clip) } else { midi2Clips.insert(clip) }
            } catch {
                lastError = "Recorded the editable notes. Could not save the original MIDI performance."
            }
        }
    }

    func saveMPEVariation(_ edit: MPEPointEdit, voice: Int, point: Int, value: Int, track: TrackID,
                          source: Clip, sourceSong: Int) async throws {
        // A recovery copy changes the URL while this editor still owns the same song.
        // The variation writer checks the exact clip and MIDI bytes again in that copy.
        guard sourceSong == songsOpened else { throw MPEPointEdit.SaveError.changed }
        if !ensureRecoveryCopy() { await recoverySettled() }
        guard sourceSong == songsOpened, oversizeRecovery == nil, saveNow(),
              let package = currentURL, let packageIdentity,
              ProjectLibrary.identity(of: package) == packageIdentity else {
            throw MPEPointEdit.SaveError.changed
        }
        let id = try edit.saveVariation(voiceID: voice, pointID: point, value: value, track: track, source: source,
                                        in: package, store: store)
        mpeClips.insert(id)
        if !saveNow() {
            lastError = "The MPE variation is in the open song. Save the song again to keep the change."
        }
    }

    func originalMPEFile(_ clip: ClipID, format: MPEPerformance.Format = .midi1) -> URL? {
        guard store.project.tracks.contains(where: { $0.clips.contains { $0.id == clip } }),
              let package = currentURL, let url = MPEPerformance.url(for: clip, in: package, format: format),
              FileManager.default.fileExists(atPath: url.path) else {
            lastError = "The original MPE performance is missing from this song."
            return nil
        }
        return url
    }

    func exportOriginalMPE(_ clip: Clip, format: MPEPerformance.Format = .midi1) -> URL? {
        guard let source = originalMPEFile(clip.id, format: format) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        let name = ProjectLibrary.safeFileName(for: openSongName + " " + clip.name + (format == .midi2 ? " MIDI 2" : " MPE"))
        let target = folder.appendingPathComponent(name).appendingPathExtension(format.rawValue)
        do {
            let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard let size, size <= MPEPerformance.maximumBytes else { throw CocoaError(.fileReadTooLarge) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(contentsOf: source).write(to: target, options: .atomic)
            lastError = nil
            return target
        } catch {
            lastError = "Could not export the original MPE performance."
            return nil
        }
    }

    /// Writes the open song's notes as a Standard MIDI File in a temporary folder and returns its
    /// URL for the share sheet. Small and quick, so it runs here.
    func exportMIDI() -> URL? {
        let project = store.project
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        let url = folder.appendingPathComponent(ProjectLibrary.safeFileName(for: openSongName)).appendingPathExtension("mid")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try MIDIFile.data(for: project).write(to: url, options: .atomic)
            lastError = MIDIFile.leftOut(of: project)
            return url
        } catch {
            log.error("MIDI export failed — \(error.localizedDescription, privacy: .private)")
            lastError = "Could not export the MIDI file. Try again."
            return nil
        }
    }

    /// What the score leaves the app as.
    enum ScoreFormat: CaseIterable {
        case pdf, musicXML4, musicXML3

        var title: String {
            switch self {
            case .pdf: "PDF"
            case .musicXML4: "MusicXML 4.0"
            case .musicXML3: "MusicXML 3.0, for older programs"
            }
        }
    }

    /// Writes the full score, or one part, as a PDF or MusicXML file in a folder of its own and
    /// returns it for the share sheet. What a MusicXML file cannot hold is said on the status line.
    func exportScore(_ format: ScoreFormat, part: TrackID?, finest: Score.Finest) async -> URL? {
        let songName = openSongName
        var project = store.project
        project.name = songName
        let song = project
        let name = ProjectLibrary.safeFileName(for: [songName, part.flatMap { song.track($0)?.name }].compactMap { $0 }.joined(separator: " "))
        let paper: ScorePages.Layout = Locale.current.measurementSystem == .us ? .letter : .a4
        return await handOver("score", refusal: { error in
            switch error as? Score.Failure {
            case .noInstrument: "There is no instrument track to write as a score."
            case .tooLong: "This song is too long for a score. Shorten the arrangement or export one part."
            case nil: nil
            }
        }, write: { folder in
            let checkpoint = { try Task.checkCancellation() }
            let score = try Score(song, track: part, finest: finest, checkpoint: checkpoint)
            let url = folder.appendingPathComponent(name).appendingPathExtension(format == .pdf ? "pdf" : "musicxml")
            let simplified = [score.simplified].compactMap { $0 }
            if format == .pdf {
                try ScoreInk.writePDF(ScorePages(score, of: song, layout: paper, checkpoint: checkpoint), title: songName, to: url, checkpoint: checkpoint)
                return HandOver(url: url, leftOut: simplified + score.missing)
            }
            let version: MusicXMLExport.Version = format == .musicXML3 ? .v3 : .v4
            try MusicXMLExport.data(for: score, of: song, version: version, checkpoint: checkpoint).write(to: url, options: .atomic)
            return HandOver(url: url, leftOut: simplified + MusicXMLExport.leftOut(of: score, in: song, version: version))
        })
    }

    /// The text formats subtitles leave the app in (SUBS).
    enum SubtitleFormat {
        case srt, webVTT

        var fileExtension: String { self == .srt ? "srt" : "vtt" }
    }

    /// Writes the open song's subtitles as an SRT or WebVTT file (`Subtitles`) in a temporary
    /// folder and returns its URL for the share sheet. The same song always gives the same bytes.
    func exportSubtitles(_ format: SubtitleFormat) -> URL? {
        let project = store.project
        let text = format == .srt ? Subtitles.srt(for: project) : Subtitles.vtt(for: project)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        let url = folder.appendingPathComponent(ProjectLibrary.safeFileName(for: openSongName))
            .appendingPathExtension(format.fileExtension)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .atomic)
            lastError = nil
            return url
        } catch {
            log.error("subtitle export failed — \(error.localizedDescription, privacy: .private)")
            lastError = "Could not export the subtitles. Try again."
            return nil
        }
    }

    /// The arrangement as a CMX 3600 edit decision list for DaVinci Resolve and any editor
    /// (`EDLExport`, PRO-W1): a folder named after the song with the `.edl` and a copy of every audio
    /// and video file a region plays, each under its name in the song, so the editor relinks the
    /// clips by name. Returns the folder for the share sheet. Nothing in the song changes.
    func exportEDL(rate: EDLExport.FrameRate) async -> URL? {
        let project = store.project
        let songName = openSongName
        let name = ProjectLibrary.safeFileName(for: songName)
        let used = Set(project.tracks.flatMap { $0.regions.map(\.media) })
        // Each file a region plays, under its own name in the song, once; a second file of the same
        // name gets a number.
        var copies: [(source: URL?, name: String, title: String, id: MediaID)] = []
        var taken = Set<String>()
        for file in project.media where used.contains(file.id) {
            let source = mediaURL(file)
            let ext = URL(fileURLWithPath: file.path).pathExtension
            let stem = ProjectLibrary.safeFileName(for: file.name)
            var candidate = ext.isEmpty ? stem : "\(stem).\(ext)"
            var number = 2
            while taken.contains(candidate.lowercased()) {
                candidate = ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
                number += 1
            }
            taken.insert(candidate.lowercased())
            copies.append((source, candidate, file.name, file.id))
        }
        let fileNames = Dictionary(uniqueKeysWithValues: copies.map { ($0.id, $0.name) })
        let text = EDLExport.text(for: project, title: songName, rate: rate, fileNames: fileNames)
        let media = copies
        return await handOver("edit decision list", refusal: { _ in nil }, write: { share in
            let files = FileManager.default
            let folder = share.appendingPathComponent(name + " EDL", isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: folder.appendingPathComponent(name).appendingPathExtension("edl"), options: .atomic)
            var made = HandOver(url: folder)
            let unnumbered = EDLExport.leftOut(for: project, rate: rate)
            if unnumbered > 0 {
                made.leftOut.append("An EDL holds 999 cuts, this song has \(unnumbered) more. Export for Resolve (OTIO) holds them all.")
            }
            for copy in media {
                try Task.checkCancellation()
                if let source = copy.source, files.fileExists(atPath: source.path) {
                    try files.copyItem(at: source, to: folder.appendingPathComponent(copy.name))
                } else {
                    made.missing.append(copy.title)
                }
            }
            return made
        })
    }

    /// The arrangement as an OpenTimelineIO bundle for DaVinci Resolve (`OTIOExport`, PRO-W2):
    /// `<song>.otioz` with the timeline and a copy of every file a region plays under `media/`.
    /// A bundle past 4 GiB, which a classic ZIP cannot hold, becomes a folder of the same parts
    /// (`<song>.otio` beside `media/`) — Resolve reads that too. Returns the bundle or folder for
    /// the share sheet. Nothing in the song changes.
    func exportOTIO(rate: OTIOExport.FrameRate) async -> URL? {
        let project = store.project
        let songName = openSongName
        let name = ProjectLibrary.safeFileName(for: songName)
        let names = ExportMedia.names(for: project, using: ExportMedia.arrangementMedia(of: project),
                                      folder: OTIOExport.bundleMediaFolder)
        let json = OTIOExport.json(for: project, title: songName, rate: rate, mediaURLs: names)
        let media: [(source: URL?, name: String, title: String)] = project.media.compactMap { file in
            names[file.id].map { (mediaURL(file), $0, file.name) }
        }
        return await handOver("timeline for Resolve", refusal: { _ in nil }, write: { share in
            let files = FileManager.default
            var present: [(source: URL, name: String)] = []
            var made = HandOver(url: share.appendingPathComponent(name).appendingPathExtension("otioz"))
            for item in media {
                if let source = item.source, files.fileExists(atPath: source.path) {
                    present.append((source, item.name))
                } else {
                    made.missing.append(item.title)
                }
            }
            var parts = [
                ExportBundleWriter.Part(name: OTIOExport.bundleVersionFile, source: .data(Data(OTIOExport.bundleVersion.utf8))),
                ExportBundleWriter.Part(name: OTIOExport.bundleContentFile, source: .data(Data(json.utf8))),
            ]
            parts += present.map { ExportBundleWriter.Part(name: $0.name, source: .file($0.source)) }
            do {
                try ExportBundleWriter.write(parts, to: made.url)
                return made
            } catch ZipArchive.Failure.tooLarge {
                let folder = share.appendingPathComponent(name + " OTIO", isDirectory: true)
                try files.createDirectory(at: folder.appendingPathComponent(OTIOExport.bundleMediaFolder, isDirectory: true),
                                          withIntermediateDirectories: true)
                try Data(json.utf8).write(to: folder.appendingPathComponent(name).appendingPathExtension("otio"), options: .atomic)
                for item in present {
                    try Task.checkCancellation()
                    try files.copyItem(at: item.source, to: folder.appendingPathComponent(item.name))
                }
                return HandOver(url: folder, missing: made.missing)
            }
        })
    }

    /// The Field alone as a movie with transparency, `shape`'s size, for compositing in Resolve or
    /// Final Cut (`FieldAlphaExport`, PRO-W2): ProRes 4444 with alpha, or HEVC with alpha where the
    /// device has no ProRes encoder, from the song's start for as long as the video export runs. The
    /// mix is rendered first only to move the Field, as the video export does; the movie has no
    /// sound. Returns the movie for the share sheet. Nothing in the song changes.
    func exportFieldAlpha(plugins: PluginHost, shape: VideoExportPlan.Shape) async -> URL? {
        guard !isExporting else { return nil }
        let width = shape.width, height = shape.height
        guard let pass = FieldLayerPass.make() else {
            lastError = FieldAlphaExport.ExportError.noFieldLayer.errorDescription
            return nil
        }
        let candidates = FieldAlphaExport.codecs(width: width, height: height)
        guard !candidates.isEmpty else {
            lastError = FieldAlphaExport.ExportError.noEncoder.errorDescription
            return nil
        }
        let exportedSong = songsOpened
        let songName = openSongName
        // One export from the mix to the film: the slot is held across both.
        let screenID = StudioIdleTimer.beginPictureExport()
        defer { StudioIdleTimer.update(nil, for: screenID) }
        isExporting = true
        defer {
            isExporting = false
            exportProgress = nil
            followRenamedSong()
        }
        let mixRender = await renderMix(plugins: plugins, loudness: .off, headphoneSpatial: false)
        guard let sound = filmMix(mixRender) else { return nil }
        let mix = sound.file
        defer { if let mix { try? FileManager.default.removeItem(at: mix) } }
        exportProgress = "Drawing the Field…"
        let project = store.project
        let look = FieldLookChoice.onThisDevice
        let mixSeconds = mix.flatMap { try? AVAudioFile(forReading: $0) }.map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
        let duration = VideoExportPlan.longFormSeconds(mixSeconds: mixSeconds, of: project)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        let url = folder.appendingPathComponent(ProjectLibrary.safeFileName(for: songName) + " Field").appendingPathExtension("mov")
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) { () async -> Result<Void, Error> in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let prepared = try mix.flatMap {
                    try VideoExport.preparedMix($0, from: 0, to: duration, loudness: .off,
                                                partials: !look.listening.isEmpty,
                                                into: folder.appendingPathComponent("Mix", isDirectory: true))
                }
                defer { if let prepared { try? FileManager.default.removeItem(at: prepared.url) } }
                let count = Int((duration * Double(FieldExport.framesPerSecond)).rounded(.up)) + 1
                let film = FieldExport.film(FieldExport.frames(of: project, fromSeconds: 0, count: count,
                                                               levels: FieldExport.levels(peaks: prepared?.peaks ?? [])),
                                            look: look, partials: prepared?.partials ?? [])
                // ProRes first; a device whose writer takes the settings and then refuses the frames
                // gets the HEVC movie instead.
                var lastFailure: Error = FieldAlphaExport.ExportError.noEncoder
                for codec in candidates {
                    do {
                        try await FieldAlphaExport.write(film: film, pass: pass, codec: codec, width: width,
                                                         height: height, to: url)
                        return .success(())
                    } catch FieldAlphaExport.ExportError.stopped {
                        throw FieldAlphaExport.ExportError.stopped
                    } catch {
                        lastFailure = error
                    }
                }
                throw lastFailure
            } catch {
                return .failure(error)
            }
        }.value
        guard exportedSong == songsOpened else {
            if case .success = result { try? FileManager.default.removeItem(at: url) }
            return exportStopped(songName)
        }
        switch result {
        case .success:
            // The film has no sound, so no loudness is its result; what the mix that moves the
            // Field was rendered without is said.
            lastExportIsNews = false
            lastError = sound.without
            return url
        case .failure(let error):
            log.error("field alpha export failed — \(error.localizedDescription, privacy: .private)")
            lastExportIsNews = false
            lastError = (error as? LocalizedError)?.errorDescription ?? "Could not export the Field video. Try again."
            return nil
        }
    }

    /// The song as a DAWproject for Bitwig, Studio One, Cubase and other DAWs (`DAWprojectExport`,
    /// PRO-W2): `<song>.dawproject` with `project.xml`, `metadata.xml` and a copy of every audio file
    /// the arrangement plays under `audio/`. Returns it for the share sheet. Nothing in the song changes.
    func exportDAWproject() async -> URL? {
        let project = store.project
        let songName = openSongName
        let name = ProjectLibrary.safeFileName(for: songName)
        let used = ExportMedia.arrangementMedia(of: project)
            .filter { id in project.mediaFile(id)?.kind == .audio }
        let paths = ExportMedia.names(for: project, using: used, folder: DAWprojectExport.mediaFolder)
        let media: [(id: MediaID, source: URL?, name: String, title: String)] = project.media.compactMap { file in
            paths[file.id].map { (file.id, mediaURL(file), $0, file.name) }
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return await handOver("DAWproject", refusal: { error in
            (error as? ZipArchive.Failure) == .tooLarge
                ? "The song's audio is larger than 4 GB, more than a DAWproject can hold. Export stems instead." : nil
        }, write: { share in
            var made = HandOver(url: share.appendingPathComponent(name).appendingPathExtension("dawproject"))
            var present: [(id: MediaID, source: URL, name: String)] = []
            // The format names each file's channel count; read from the file, stereo if it cannot say.
            var channels: [MediaID: Int] = [:]
            for item in media {
                guard let source = item.source, FileManager.default.fileExists(atPath: source.path) else {
                    made.missing.append(item.title)
                    continue
                }
                present.append((item.id, source, item.name))
                if let file = try? AVAudioFile(forReading: source) { channels[item.id] = Int(file.fileFormat.channelCount) }
            }
            let presentPaths = Dictionary(uniqueKeysWithValues: present.map { ($0.id, $0.name) })
            let xml = DAWprojectExport.projectXML(for: project, mediaPaths: presentPaths, channels: channels, version: version)
            var parts = [
                ExportBundleWriter.Part(name: DAWprojectExport.projectFile, source: .data(Data(xml.utf8))),
                ExportBundleWriter.Part(name: DAWprojectExport.metadataFile,
                                        source: .data(Data(DAWprojectExport.metadataXML(title: songName).utf8))),
            ]
            parts += present.map { ExportBundleWriter.Part(name: $0.name, source: .file($0.source)) }
            try ExportBundleWriter.write(parts, to: made.url)
            return made
        })
    }

    /// Reads a Standard MIDI File (a copy the picker handed over) and adds its tracks to the song
    /// as instrument tracks — one undo step. A file the reader refuses says why on the status line.
    func importMIDI(_ source: URL) {
        let name = source.deletingPathExtension().lastPathComponent
        do {
            let size = (try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= MIDIFileImport.maximumBytes else { throw MIDIFileImport.ReadError.tooLarge }
            let content = try MIDIFileImport.read(try Data(contentsOf: source))
            let commands = try MIDIFileImport.commands(for: content, fileName: name, in: store.project)
            try store.perform(commands, title: "Import \(name)")
            lastError = content.notice
        } catch let refusal as MIDIFileImport.ReadError {
            lastError = refusal.explanation
        } catch {
            log.error("MIDI import failed — \(String(describing: error), privacy: .public)")
            lastError = "Could not import the MIDI file. Check that it is a Standard MIDI File (.mid) and try again."
        }
    }

    /// Copies an audio file into the song and makes it `track`'s sample, switching the track
    /// to the sampler — one undo step. `rootKey`, when given (the media browser's measured note,
    /// chosen by the musician), becomes the sampler's root in the same step.
    func importAudio(_ source: URL, onto track: TrackID, rootKey: Int? = nil,
                     expecting target: MediaBrowser.SampleTarget? = nil) async {
        func stillSelected() -> Bool {
            guard let target else { return true }
            return target.track == track && target.matches(store.project, generation: store.documentGeneration)
        }
        guard stillSelected() else {
            lastError = "The sampler changed. Choose the file again."
            return
        }
        guard let imported = await importMedia(source, placing: { file, _ in
            guard stillSelected() else { return nil }
            return [.addMedia(file), .setInstrumentDevice(track, .sampler), .setInstrumentSample(track, file.id)]
                + MediaBrowser.rootCommands(rootKey, on: track)
        }) else { return }
        perform(imported.commands, title: "Import \(imported.file.name)")
        dropBufferUnlessHeld(imported.file.id)
    }

    /// The IR is copied into the portable package and placed on the track in one undo step.
    func importConvolution(_ source: URL, onto track: TrackID, replacing expected: Insert? = nil) async {
        let insert = InsertID()
        guard let imported = await importMedia(source, impulse: true, placing: { file, _ in
            if let expected {
                guard let command = ConvolutionInsert.replacement(for: expected, on: track, with: file,
                                                                  in: store.project) else { return nil }
                return [.addMedia(file), command]
            }
            return ConvolutionInsert.commands(file: file, on: track, id: insert)
        }) else { return }
        perform(imported.commands, title: expected == nil ? "Import Convolution IR" : "Replace Convolution IR")
        dropBufferUnlessHeld(imported.file.id)
    }

    /// Copies an audio file into the song and cuts the synth's wavetable from it — the track's
    /// synth on its Wavetable engine — one undo step.
    func importWavetable(_ source: URL, onto track: TrackID) async {
        guard let imported = await importMedia(source, placing: { file, _ in
            [.addMedia(file), .setInstrumentDevice(track, .synth),
             .setInstrumentWavetable(track, WavetableSource(media: file.id, frames: WavetableSource.frames(for: file))),
             .setInstrumentParameter(track, key: SynthParameter.engine.key.rawValue, value: Double(WavetableSource.engineIndex))]
        }) else { return }
        perform(imported.commands, title: "Import \(imported.file.name)")
        dropBufferUnlessHeld(imported.file.id)
    }

    /// Copies an audio file into the song and places all of it on an audio track at `start` —
    /// one undo step. The loop's tempo — heard (W-1, `TempoDetector`), with the octave and short
    /// loops settled by a tempo its name states (`TempoHint`, "jungle 132") — becomes the region's
    /// native tempo in the same step, and the region follows the song's tempo at once, its pitch
    /// unchanged (Michael, 10085: a 132 loop in a 120 song ran out of time until warp was found).
    /// A file with neither a steady pulse nor a tempo in its name keeps none and plays as imported.
    func importAudio(_ source: URL, placingOn track: TrackID, at start: Tick) async {
        let beats = TempoAnalysis.beatsPerBar(at: start, in: store.project)
        guard let imported = await importMedia(source, hearingTempoIn: beats, placing: { file, heard in
            let region = RegionID()
            var commands: [Command] = [.addMedia(file), .placeAudio(track: track, id: region, media: file.id, start: start)]
            if let bpm = AudioRegion.nativeBPM(heard: TempoHint.resolve(name: file.name, heard: heard?.bpm)) {
                commands.append(.setRegionWarp(track: track, region, nativeBPM: bpm, followsTempo: true))
            }
            return commands
        }) else { return }
        perform(imported.commands, title: "Import \(imported.file.name)")
        dropBufferUnlessHeld(imported.file.id)
    }

    /// Copies an audio file into the song as a session clip of an audio track, in a scene's slot —
    /// one undo step. Its tempo is heard as a placed file's is (`TempoDetector`, settled by a tempo
    /// its name states, `TempoHint`): with one, the clip follows the song's tempo from it and loops
    /// over the whole bars the file spans at it, so a 132 loop in a 120 song stays a loop of its
    /// bars. A file with neither plays at its own speed, looping over the nearest whole number of
    /// bars at the song's tempo.
    func importAudioClip(_ source: URL, onto track: TrackID, scene: SceneID) async {
        let beats = TempoAnalysis.beatsPerBar(at: 0, in: store.project)
        guard let imported = await importMedia(source, hearingTempoIn: beats, placing: { file, heard in
            let project = store.project
            let native = AudioRegion.nativeBPM(heard: TempoHint.resolve(name: file.name, heard: heard?.bpm))
            let length = Arranging.loopLength(seconds: Double(file.frameCount) / file.sampleRate, bpm: native ?? project.tempo,
                                              signature: project.timeSignature)
            let clip = ClipID()
            return [.addMedia(file),
                    .createAudioClip(track: track, id: clip, name: file.name, length: length,
                                     audio: ClipAudio(media: file.id, length: file.frameCount, nativeBPM: native,
                                                      followsTempo: native == nil ? nil : true)),
                    .setSlot(track: track, scene: scene, clip: clip)]
        }) else { return }
        perform(imported.commands, title: "Import \(imported.file.name)")
        dropBufferUnlessHeld(imported.file.id)
    }

    // MARK: - Video (wave W7)

    /// Copies a video into the song and places all of it at `start` on `track`, or on a new video
    /// track when `track` is not one — one undo step. The video is measured, never decoded.
    func importVideo(_ source: URL, onto track: TrackID?, at start: Tick, for generation: Int? = nil) async {
        _ = await importVideoFile(source, placement: (track, start), for: generation)
    }

    /// Adds the source to the song's media bin. A placement is optional so a storyboard can
    /// reuse different portions of the same take without also playing the complete original.
    /// `generation`: the `documentGeneration` of the song the video was chosen or filmed for; nothing
    /// goes into a song opened since.
    func importVideoFile(_ source: URL, placement: (track: TrackID?, start: Tick)?, for generation: Int? = nil) async -> MediaFile? {
        guard generation == nil || generation == store.documentGeneration else { return nil }
        starterKeepsItsOwnPackage()
        if isImporting {
            lastError = "Another file is still importing. Try again when it is in."
            return nil
        }
        followMovedPackage()
        guard currentURL != nil else { return nil }
        let song = songsOpened, id = MediaID()
        let fm = FileManager.default
        let staging: URL
        do {
            staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                 appropriateFor: fm.temporaryDirectory, create: true)
        } catch {
            lastError = "Could not make temporary space for the video import."
            return nil
        }
        // This directory belongs to this import, even if the song or its package changes.
        defer { try? fm.removeItem(at: staging) }
        isImporting = true
        importingMedia = id
        defer {
            isImporting = false
            importingMedia = nil
            followRenamedSong()
            settleLeftBehind()
        }
        let result: Result<MediaFile, Error> = await Task.detached(priority: .userInitiated) { () async -> Result<MediaFile, Error> in
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            do {
                return .success(try await VideoFileImport.importFile(source, into: staging, id: id))
            } catch {
                return .failure(error)
            }
        }.value
        guard songsOpened == song else { return nil }
        if case .success = result, !ensureRecoveryCopy() {
            await recoverySettled()
            guard songsOpened == song, oversizeRecovery == nil else { return nil }
        }
        starterKeepsItsOwnPackage()
        followMovedPackage()
        guard let here = currentURL else { return nil }
        switch result {
        case .success(let file):
            guard let copy = file.url(in: here), let staged = file.url(in: staging) else {
                lastError = "Could not locate the imported video in the song."
                return nil
            }
            do {
                let createsPackage = !fm.fileExists(atPath: here.path)
                try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                if createsPackage, isUnwritten || awaitsFirstWriteAtFreeName { starterMadeFolder = true }
                // moveItem refuses an existing destination; only a file we moved is later rolled back.
                try fm.moveItem(at: staged, to: copy)
            } catch {
                lastError = "Could not add the imported video to the song. " + error.localizedDescription
                return nil
            }
            let title = "Import \(file.name)"
            let added: Bool
            if let placement {
                added = placeVideo(file, onto: placement.track, at: placement.start, title: title)
            } else {
                added = perform([.addMedia(file)], title: title)
            }
            guard added else {
                try? FileManager.default.removeItem(at: copy)
                return nil
            }
            return file
        case .failure(let error):
            log.error("video import failed — \(error.localizedDescription, privacy: .private)")
            lastError = (error as? LocalizedError)?.errorDescription ?? "Could not import the video. Try again, or choose another file."
            return nil
        }
    }

    /// Lays a finished camera take on `track` (or a new video track) at `start`, the tick its first
    /// frame was heard — one undo step. A take is never deleted: one that cannot be read stays in
    /// the Media folder and the line says so. True only when the take is on the song now; the
    /// camera page says nothing else.
    func commitVideoTake(_ url: URL, target: TakeTarget, onto track: TrackID?, at start: Tick) async -> Bool {
        // A film that ended by itself, on a full disk, is said here for the first time.
        capturesEnded([target])
        defer {
            takeLanded(target.id)
            followRenamedSong()
        }
        followMovedPackage()
        let song = songsOpened
        var source = url
        if let here = currentURL,
           let there = MediaFile(id: target.id, name: "Take", path: target.path, frameCount: 1, sampleRate: 1).url(in: here),
           bring(url, to: there, into: here) {
            source = there
        }
        let path = target.path
        let id = target.id
        let read = source
        let result: Result<MediaFile, Error> = await Task.detached(priority: .userInitiated) { () async -> Result<MediaFile, Error> in
            do {
                return .success(try await VideoFileImport.describe(read, id: id, name: "Take", path: path))
            } catch {
                return .failure(error)
            }
        }.value
        guard songsOpened == song else { return false }
        switch result {
        case .success(var file):
            // Numbered now: an audio take that ended with this one can have landed meanwhile.
            file.name = store.project.nextTakeName()
            return placeVideo(file, onto: track, at: start, title: "Record Video Take")
        case .failure(let error):
            log.error("video take unreadable — \(error.localizedDescription, privacy: .private)")
            say("The take could not be read; its file stays in the song's Media folder.")
            return false
        }
    }

    /// The commands that add a video file and place it, making a video track when needed. True
    /// when the song took them.
    @discardableResult
    private func placeVideo(_ file: MediaFile, onto track: TrackID?, at start: Tick, title: String) -> Bool {
        var commands: [Command] = []
        let target: TrackID
        if let track, store.project.track(track)?.kind == .video {
            target = track
        } else {
            target = TrackID()
            commands.append(.addTrack(id: target, name: store.project.nextVideoTrackName(), kind: .video, index: nil))
        }
        commands.append(.addMedia(file))
        commands.append(.placeVideo(track: target, id: RegionID(), media: file.id,
                                    start: Swift.min(Swift.max(0, start), MusicalTime.maximumTick)))
        return perform(commands, title: title)
    }

    /// Where a song file is now, for a player that reads it.
    func mediaURL(_ file: MediaFile) -> URL? {
        currentURL.flatMap { file.url(in: $0) }
    }

    /// One export lease and one plug-in render per campaign. Versions can be compared even
    /// when a synthesizer has random modulation. Deliver each file only after independent decoding.
    func exportBeatReels(_ campaign: ReelCampaign, generation: Int, plugins: PluginHost,
                         accept: (Int, URL) throws -> Void) async throws {
        let project = campaign.source
        let opened = songsOpened
        func checkSong() throws {
            try Task.checkCancellation()
            guard opened == songsOpened, generation == store.documentGeneration, project == store.project
            else { throw BeatReelRenderer.Failure.changed }
        }
        try checkSong()
        guard !packageIsBusy else { throw BeatReelRenderer.Failure.changed }
        guard let pass = FieldLayerPass.make() else { throw VideoExport.ExportError.noFieldLayer }
        let screenID = StudioIdleTimer.beginPictureExport()
        defer { StudioIdleTimer.update(nil, for: screenID) }
        isExporting = true
        defer {
            isExporting = false
            exportProgress = nil
            followRenamedSong()
        }
        let mixed = await renderMix(plugins: plugins, loudness: .off, headphoneSpatial: false,
                                    approvedProject: project, forStereoMovie: true)
        guard let sound = filmMix(mixed), let mix = sound.file else {
            throw BeatReelRenderer.Failure.mix(lastError)
        }
        defer { try? FileManager.default.removeItem(at: mix) }
        try checkSong()
        guard sound.without == nil else { throw BeatReelRenderer.Failure.mix(sound.without) }
        guard filmMediaMatches(sound.snapshot) else { throw BeatReelRenderer.Failure.changed }
        let package = sound.snapshot.package
        let preparation = Task.detached(priority: .userInitiated) {
            try BeatReelRenderer(campaign: campaign, package: package, mix: mix, pass: pass)
        }
        let renderer = try await withTaskCancellationHandler { try await preparation.value }
            onCancel: { preparation.cancel() }
        defer { renderer.discardMix() }
        for (index, version) in campaign.versions.enumerated() {
            try checkSong()
            guard filmMediaMatches(sound.snapshot) else { throw BeatReelRenderer.Failure.changed }
            exportProgress = "Rendering and checking reel \(version.label) · \(index + 1) of \(campaign.versions.count)"
            let job = Task.detached(priority: .userInitiated) { try await renderer.movie(version) }
            let url = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
            do {
                try checkSong()
                guard filmMediaMatches(sound.snapshot) else { throw BeatReelRenderer.Failure.changed }
                try accept(index, url)
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }
    }

    /// Renders the song (or `options.range` of it) as an MP4 in a temporary folder: the mix,
    /// brought to `options.loudness`, under what the video tracks show in the chosen frame. Returns
    /// its URL for the share sheet. Nothing in the song changes; the export writes one new file.
    func exportVideo(plugins: PluginHost, options: VideoExport.Options,
                     approvedProject: Project? = nil) async -> URL? {
        guard !isExporting, !Task.isCancelled else { return nil }
        let reviewing = approvedProject != nil
        let changed = "The song changed. Find clips again to review the current arrangement."
        guard options.layerReel == nil || reviewing, !options.headphoneSpatial || options.layerReel != nil else {
            lastError = changed
            return nil
        }
        if let approvedProject {
            guard approvedProject == store.project, let range = options.range,
                  range.lowerBound >= 0, range.upperBound <= MusicalTime.maximumTick,
                  range.upperBound > range.lowerBound, !options.immersive, options.codec == .h264,
                  MusicClipPlan.Brief.shapes.contains(options.shape) else { lastError = changed; return nil }
            if options.layerReel != nil {
                let meter = approvedProject.meterMap
                guard options.shape == .vertical, options.fieldLayer.isVisible,
                      meter.isBarLine(range.lowerBound), meter.isBarLine(range.upperBound),
                      meter.bar(at: range.upperBound) - meter.bar(at: range.lowerBound) == 8 else {
                    lastError = LayerReelPlan.Failure.range.localizedDescription
                    return nil
                }
            }
            let span = VideoExportPlan.seconds(of: range, in: approvedProject)
            guard (0...MusicClipTiming.maximumSeconds).contains(span.to - span.from) else {
                lastError = "Choose a clip up to two minutes long."
                return nil
            }
        }
        // Freeze the look before the first suspension and reject an unaccepted composite.
        let look = options.reelLook?.choice(material: .current) ?? FieldLookChoice.onThisDevice
        guard !options.fieldLayer.isVisible || look.allowsVideoOverlay else {
            lastError = "Colour Clouds is a standalone look. Choose another look or turn Field Layer off before exporting video."
            return nil
        }
        // The Field Layer's GPU pass (W15) first: a device that cannot draw it says so before the
        // mix is rendered, never after.
        var fieldPass: FieldLayerPass?
        if options.fieldLayer.isVisible {
            guard let pass = FieldLayerPass.make() else {
                lastError = VideoExport.ExportError.noFieldLayer.errorDescription
                return nil
            }
            fieldPass = pass
        }
        let screenID = StudioIdleTimer.beginPictureExport()
        defer { StudioIdleTimer.update(nil, for: screenID) }
        if options.immersive {
            guard options.range == nil, options.codec == .h264, options.shape != .spherical,
                  options.loudness == .off,
                  (-180...180).contains(options.rollDegrees), (-90...90).contains(options.pitchDegrees),
                  (-180...180).contains(options.yawDegrees) else {
                lastError = "Choose a flat H.264 frame and the entire song without loudness processing for IAMF."
                return nil
            }
            let rotation = FirstOrderRotation(yawDegrees: Float(options.yawDegrees),
                                              pitchDegrees: Float(options.pitchDegrees),
                                              rollDegrees: Float(options.rollDegrees))
            return await renderImmersive(.iamf, plugins: plugins, rotation: rotation,
                                         film: ImmersiveFilm(options: options, look: look, pass: fieldPass))
        }
        let layerPass = fieldPass
        let exportedSong = songsOpened
        let songName = openSongName
        // One export from the mix to the film: the slot is held across both.
        isExporting = true
        defer {
            isExporting = false
            exportProgress = nil
            followRenamedSong()
        }
        let mixRender = await renderMix(plugins: plugins, loudness: reviewing ? .off : .exportDefault,
                                        headphoneSpatial: options.headphoneSpatial, approvedProject: approvedProject,
                                        forStereoMovie: true)
        guard let sound = filmMix(mixRender) else { return nil }
        let mix = sound.file
        defer { if let mix { try? FileManager.default.removeItem(at: mix) } }
        if let approvedProject {
            guard store.project == approvedProject else { lastError = changed; return nil }
            guard mix != nil, sound.without == nil else {
                lastError = sound.without ?? "Music Clips needs a song mix. Add audio to the arrangement first."
                return nil
            }
        }
        let mediaChanged = "The song’s media changed during export. Export the video again."
        guard filmMediaMatches(sound.snapshot) else {
            lastExportIsNews = false
            lastError = mediaChanged
            return nil
        }
        exportProgress = "Writing the video…"
        let project = sound.snapshot.project
        let mixSeconds = mix.flatMap { try? AVAudioFile(forReading: $0) }.map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
        let span: (from: Double, to: Double)
        if let range = options.range {
            span = VideoExportPlan.seconds(of: range, in: project)
        } else {
            span = (0, VideoExportPlan.longFormSeconds(mixSeconds: mixSeconds, of: project))
        }
        if reviewing && mixSeconds + 1 / 48_000.0 < span.to {
            lastError = "The mix ends before the selected clip. Choose earlier bars or extend the arrangement."
            return nil
        }
        var files: [MediaID: URL] = [:]
        if let package = sound.snapshot.package {
            for file in project.media where file.kind == .video {
                if let url = file.url(in: package) { files[file.id] = url }
            }
        }
        let sources = files
        // Each part's colour correction (COLOR), drawn as the video window shows it.
        var grading: [RegionID: ColorGrade] = [:]
        for track in project.tracks where track.kind == .video {
            for region in track.regions { if let grade = region.grade { grading[region.id] = grade } }
        }
        let grades = grading
        // The look was frozen before rendering the mix, so a change meanwhile cannot affect it.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        let movieName = reviewing ? "Clip-" + UUID().uuidString : ProjectLibrary.safeFileName(for: songName)
        let url = folder.appendingPathComponent(movieName).appendingPathExtension("mp4")
        // Render beside the destination. A cancelled or failed attempt must leave an earlier film intact.
        let pending = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
        defer { try? FileManager.default.removeItem(at: pending) }
        let videoWork = Task.detached(priority: .userInitiated) { () async -> Result<MixLoudness.Report?, Error> in
            do {
                try Task.checkCancellation()
                let segments = options.layerReel == .field ? [] : try VideoExportPlan.program(
                    of: project, from: span.from, to: span.to, checkpoint: Task.checkCancellation)
                let prepared = try mix.flatMap {
                    // The mix is analysed for partials only when the Field layer draws a look that listens.
                    try VideoExport.preparedMix($0, from: span.from, to: span.to, loudness: options.loudness,
                                                partials: layerPass != nil && !look.listening.isEmpty,
                                                into: folder.appendingPathComponent("Mix", isDirectory: true))
                }
                defer { if let prepared { try? FileManager.default.removeItem(at: prepared.url) } }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                // The Field over the picture comes from the song and the mix alone (FieldExport).
                let field = layerPass.map {
                    VideoExport.FieldOverPicture(pass: $0, project: project, fromSeconds: span.from,
                                                 peaks: prepared?.peaks ?? [], look: look,
                                                 partials: prepared?.partials ?? [])
                }
                try await VideoExport.write(segments: segments, files: sources, grades: grades, mix: prepared?.url,
                                            duration: span.to - span.from, options: options, field: field,
                                            requireCompletePicture: reviewing, to: pending)
                if reviewing {
                    try await MusicClipCheck.verify(pending, shape: options.shape, seconds: span.to - span.from,
                                                    requireAudio: true)
                }
                return .success(prepared?.loudness)
            } catch {
                return .failure(error)
            }
        }
        let rendered = await withTaskCancellationHandler { await videoWork.value } onCancel: { videoWork.cancel() }
        guard !Task.isCancelled else { return nil }
        guard exportedSong == songsOpened else { return exportStopped(songName) }
        if let approvedProject, store.project != approvedProject { lastError = changed; return nil }
        guard filmMediaMatches(sound.snapshot) else {
            lastExportIsNews = false
            lastError = mediaChanged
            return nil
        }
        let result = rendered.flatMap { report in
            Result { () throws -> MixLoudness.Report? in
                let manager = FileManager.default
                if manager.fileExists(atPath: url.path) {
                    _ = try manager.replaceItemAt(url, withItemAt: pending)
                } else {
                    try manager.moveItem(at: pending, to: url)
                }
                return report
            }
        }
        switch result {
        case .success(let loudness):
            if let loudness {
                lastExportLoudness = loudness
                lastExportIsNews = true
            } else {
                // A film without sound has no loudness, and an earlier export's is not its result.
                lastExportIsNews = false
            }
            // What the mix was rendered without, the film is without too.
            lastError = sound.without
            return url
        case .failure(let error):
            log.error("video export failed — \(error.localizedDescription, privacy: .private)")
            lastExportIsNews = false
            lastError = (error as? LocalizedError)?.errorDescription ?? "Could not export the video. Try again; if it fails again, share the diagnostics from About Echoelmusic."
            return nil
        }
    }

    /// Copies and decodes a file off the main thread and keeps its buffer, returning the file and
    /// the commands `placing` makes of it, for one undo step. Nil, with `lastError` set, when it
    /// cannot be read, when placing it would leave something the song plays silent at the next
    /// open — or when another song was opened meanwhile. With `hearingTempoIn` (quarter notes in a
    /// bar), the decoded file is also listened to for its tempo off the main thread, and `placing`
    /// gets what was heard (nil: no steady pulse, or not asked).
    private func importMedia(_ source: URL, impulse: Bool = false, hearingTempoIn beatsPerBar: Double? = nil,
                             placing: (MediaFile, DetectedTempo?) -> [Command]?) async
        -> (file: MediaFile, commands: [Command])? {
        starterKeepsItsOwnPackage()
        if isImporting {
            // A second file picked while the first decodes: said, not dropped without a word.
            lastError = "Another file is still importing. Try again when it is in."
            return nil
        }
        followMovedPackage()
        let song = songsOpened
        if !ensureRecoveryCopy() { await recoverySettled() }
        guard songsOpened == song, oversizeRecovery == nil, !isImporting, let package = currentURL else { return nil }
        if isUnwritten || awaitsFirstWriteAtFreeName { starterMadeFolder = true }   // the import below makes it
        let id = MediaID()
        isImporting = true
        importingMedia = id
        defer {
            isImporting = false
            importingMedia = nil
            followRenamedSong()
            settleLeftBehind()
        }
        let (result, heard) = await Task.detached(priority: .userInitiated) {
            () -> (Result<AudioFileImport.Imported, Error>, DetectedTempo?) in
            // A file picked outside the app is readable only inside this scope.
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let decoded = Result { try AudioFileImport.importFile(source, into: package, id: id, impulse: impulse) }
            guard let beatsPerBar, let imported = try? decoded.get() else { return (decoded, nil) }
            return (decoded, TempoDetector.detect(imported.buffer, beatsPerBar: beatsPerBar))
        }.value
        // Another song opened meanwhile drops the import; the same song followed to a new name in
        // Files keeps it — its copy moved with the package (second night review, 2026-10-23). A
        // rename during the decode is followed here, before the copy is looked for: with Files
        // beside Echoel nothing else follows it, and the copy is at the new name (fourth night review).
        guard songsOpened == song else { return nil }
        followMovedPackage()
        guard let here = currentURL else { return nil }
        switch result {
        case .success(let imported):
            // Kept only when its copy is in the package the song writes to now. A package renamed
            // in Files took the copy along; a copy left at the old path — the song sent to a free
            // name, or back to its own package — is this import's alone, even inside another song's
            // package, and moves to where the song writes now, or the song would play it this
            // session and miss it at the next open (third and fifth night reviews, 2026-10-23).
            guard let copy = imported.file.url(in: here), let left = imported.file.url(in: package),
                  bring(left, to: copy, into: here) else {
                if let stray = imported.file.url(in: package) { try? FileManager.default.removeItem(at: stray) }
                lastError = "The song was moved or deleted in the Files app while the file was importing. Import it again."
                return nil
            }
            // A file that does not fit in memory beside the song's audio is not added: the next
            // open would leave it, or audio the song plays, silent (R9). Judged with the file
            // placed — appended alone it would rank behind every file nothing plays any more
            // (second night review, 2026-10-23). A command that fails here fails in `perform` too.
            guard let commands = placing(imported.file, heard) else {
                try? FileManager.default.removeItem(at: copy)
                lastError = "The destination changed during import. Choose it again."
                return nil
            }
            var grown = store.project
            for command in commands { try? command.apply(to: &grown) }
            var channels = mediaChannels
            channels[imported.file.id] = imported.channels
            if !grown.newlySilencedMedia(budget: AudioFileImport.songBudgetBytes, comparedTo: store.project,
                                         channels: channels).isEmpty {
                try? FileManager.default.removeItem(at: copy)
                lastError = "This file does not fit: the song already holds as much audio as Echoelmusic can keep in memory on this device."
                return nil
            }
            samples[imported.file.id] = imported.buffer
            mediaChannels[imported.file.id] = imported.channels
            mediaRevision += 1
            return (file: imported.file, commands: commands)
        case .failure(let error):
            log.error("import failed — \(error.localizedDescription, privacy: .private)")
            lastError = (error as? LocalizedError)?.errorDescription ?? "Could not import the file. Try again, or choose another file."
            return nil
        }
    }

    /// Bake Effects (W8): one audio region played through its track's inserts, rendered offline
    /// into a new file in the song's Media folder (`RegionBake`). The baked region goes onto a new
    /// audio track right below, with the same fader and pan and no inserts — on its own track the
    /// effects would play a second time over what is baked in — and the original region leaves its
    /// track. One undo step brings it all back; the original file stays in the song either way.
    /// Nothing live reaches the bake: the render uses the song's own state, never the body.
    func bakeEffects(region regionID: RegionID, on trackID: TrackID, plugins: PluginHost) async {
        guard !isExporting else { return }
        guard let track = store.project.track(trackID), let region = track.regions.first(where: { $0.id == regionID }),
              let file = store.project.mediaFile(region.media) else { return }
        guard track.inserts.contains(where: { !$0.isBypassed }) else {
            lastError = "\(track.name) has no effect to bake."
            return
        }
        if let issue = RegionBake.placementIssue(in: store.project, track: trackID, region: regionID) {
            lastError = issue
            return
        }
        guard !RegionBake.hearsAnotherTrack(store.project, track: trackID) else {
            lastError = "Nothing was baked: an effect on \(track.name) has a key input from another track, and a bake cannot hear it."
            return
        }
        isExporting = true
        exportProgress = "Baking effects…"
        defer {
            isExporting = false
            exportProgress = nil
            followRenamedSong()
        }
        let song = songsOpened
        let beforeLoading = store.project
        await mediaLoaded(for: song)
        guard song == songsOpened else { return }
        guard beforeLoading == store.project else {
            lastError = "The song changed while loading. Please start Bake Effects again."
            return
        }
        // The bake takes the region off its track, so it must have what the effects play now.
        func effectsAreKept() -> Bool {
            let slots = store.project.track(trackID).map { $0.inserts.filter { !$0.isBypassed }.map { PluginHost.Slot.insert($0.id) } } ?? []
            let lost = plugins.unsaved(slots, in: store)
            guard let name = lost.first else { return true }
            lastError = "Nothing was baked: \(name)'s current settings could not be read, and the bake would sound different."
            return false
        }
        plugins.store(into: store)
        guard effectsAreKept() else { return }
        let project = store.project
        let buffers = samples
        guard buffers[region.media] != nil else {
            lastError = "\(file.name) is not loaded, so there is nothing to bake."
            return
        }
        guard let cut = RegionBake.project(project, track: trackID, region: regionID) else { return }
        if let missing = OfflineRender.unavailableImpulseResponses(in: cut, samples: buffers).first {
            lastError = "Nothing was baked: " + (cut.mediaFile(missing)?.name ?? "an audio file") + " is unavailable."
            return
        }
        let rate = file.sampleRate
        defer { restoreLive(plugins, afterOfflineAt: rate) }
        let offline = await plugins.offlineUnits(for: cut, sampleRate: rate)
        guard offline.missing.isEmpty else {
            lastError = "Nothing was baked: \(offline.missing.joined(separator: ", ")) could not load."
            return
        }
        guard song == songsOpened, effectsAreKept() else { return }
        guard store.project == project else {
            lastError = "The song changed before rendering. Please start Bake Effects again."
            return
        }
        guard let target = newTakeTarget(fileExtension: "wav") else { return }
        let url = target.url
        let result: Result<(count: Int, channels: Int, buffer: SampleBuffer?), Error> = await Task.detached(priority: .userInitiated) {
            Result {
                let chain = offline.chains[trackID].map { $0 as [any HostedProcessor] } ?? []
                guard let baked = RegionBake.render(project, track: trackID, region: regionID, sampleRate: rate,
                                                    samples: buffers, effects: chain), baked.frameCount > 0 else {
                    throw CancellationError()
                }
                guard offline.renderFailures == 0 else { throw PluginRenderFailed() }
                // Stereo when the inserts or the file made the two sides differ, else one channel (W17),
                // in 32-bit float, so a peak past full scale opens again as it is (W17b).
                try RegionBake.write(baked, to: url, sampleRate: rate)
                let buffer = baked.right == nil
                    ? SampleBuffer(samples: baked.left, sampleRate: rate)
                    : SampleBuffer(left: baked.left, right: baked.right ?? baked.left, sampleRate: rate)
                return (baked.frameCount, baked.channelCount, buffer)
            }
        }.value
        guard song == songsOpened, case .success(let baked) = result else {
            try? FileManager.default.removeItem(at: url)
            takeAbandoned(target)
            if song == songsOpened, case .failure(let error) = result {
                log.error("bake failed — \(String(describing: error), privacy: .public)")
                lastError = error is PluginRenderFailed
                    ? "A plugin stopped rendering during the bake. Nothing was changed."
                    : "Could not bake the effects. Nothing was changed."
            }
            return
        }
        // The offline render yielded to the editor. Only replace the region if the project still
        // matches the rendered snapshot, with a knob turned in a plugin meanwhile taken in first.
        let kept = effectsAreKept()
        guard kept, project == store.project else {
            try? FileManager.default.removeItem(at: url)
            takeAbandoned(target)
            if kept { lastError = "The song changed during rendering. Your edit was kept. Please start Bake Effects again." }
            return
        }
        defer { takeLanded(target.id) }
        mediaChannels[target.id] = baked.channels
        if let buffer = baked.buffer {
            samples[target.id] = buffer
            mediaRevision += 1
        }
        let baker = TrackID()
        let index = store.project.tracks.firstIndex { $0.id == trackID }.map { $0 + 1 }
        let media = MediaFile(id: target.id, name: "\(file.name) (baked)", path: target.path,
                              frameCount: baked.count, sampleRate: rate)
        let commands: [Command] = [
            .addTrack(id: baker, name: store.project.uniqueTrackName(Names.derived(track.name, suffix: "Baked")),
                      kind: .audio, index: index),
        ] + RegionBake.placement(of: track, on: baker) + [
            .addMedia(media),
            .placeAudio(track: baker, id: RegionID(), media: media.id, start: region.start),
            .removeRegion(track: trackID, regionID),
        ]
        do {
            try store.perform(commands, title: "Bake Effects")
            takeIsNewerThanTheSong()
            lastError = nil
        } catch {
            log.error("bake rejected — \(String(describing: error), privacy: .public)")
            lastError = "Could not place the baked region. Its file stays in the song's Media folder."
        }
        dropBufferUnlessHeld(target.id)
    }

    /// Pitch & Texture (W3): the region's stretch of its ORIGINAL file — the file it was baked from
    /// when it is baked already — through pitch correction toward the song's key, a granular
    /// texture or both (`PitchTextureBake`), rendered off the main thread into a new file in the
    /// song's Media folder; then one command (`bakeRegion`) records the file and points the region
    /// at it. The original stays in the song, so Revert and Undo bring it back. Returns true when
    /// the region plays the bake. `cancellation` stops the render; nothing changes then.
    func bakePitchTexture(region regionID: RegionID, on trackID: TrackID, pitch: RegionBaking.PitchCorrection?,
                          texture: RegionBaking.GrainTexture?, cancellation: BakeCancellation) async -> Bool {
        guard !isExporting, pitch != nil || texture != nil else { return false }
        guard let track = store.project.track(trackID), let region = track.regions.first(where: { $0.id == regionID }),
              let source = store.project.mediaFile(region.original.media), source.kind == .audio else { return false }
        isExporting = true
        exportProgress = "Baking pitch and texture…"
        defer {
            isExporting = false
            exportProgress = nil
            followRenamedSong()
        }
        let song = songsOpened
        let start = region.original.offset, length = region.length
        let bake = RegionBaking(source: source.id, sourceOffset: start, pitchCorrection: pitch, texture: texture)
        guard let buffer = await originalBuffer(source), song == songsOpened else {
            if song == songsOpened { lastError = "\(source.name) could not be read, so there is nothing to bake." }
            return false
        }
        guard let target = newTakeTarget(fileExtension: "wav") else { return false }
        let context = store.project.context, rate = source.sampleRate, url = target.url
        let result: Result<(count: Int, channels: Int, buffer: SampleBuffer?), Error> = await Task.detached(priority: .userInitiated) {
            Result {
                guard let stretch = PitchTextureBake.excerpt(of: buffer, offset: start, length: length),
                      let baked = PitchTextureBake.render(stretch, sampleRate: rate, bake: bake, context: context,
                                                          isCancelled: { cancellation.isCancelled }) else {
                    throw CancellationError()
                }
                try PitchTextureBake.write(baked, to: url, sampleRate: rate)
                let played = baked.right.map { SampleBuffer(left: baked.left, right: $0, sampleRate: rate) }
                    ?? SampleBuffer(samples: baked.left, sampleRate: rate)
                return (baked.frameCount, baked.right == nil ? 1 : 2, played)
            }
        }.value
        // Stopped while the finished sound was written: Stop says nothing changes, so nothing does.
        guard song == songsOpened, !cancellation.isCancelled, case .success(let baked) = result else {
            try? FileManager.default.removeItem(at: url)
            takeAbandoned(target)
            if song == songsOpened, case .failure(let error) = result, !(error is CancellationError) {
                log.error("pitch and texture bake failed — \(String(describing: error), privacy: .public)")
                lastError = "Could not bake the region. Nothing was changed."
            }
            return false
        }
        defer { takeLanded(target.id) }
        mediaChannels[target.id] = baked.channels
        if let played = baked.buffer {
            samples[target.id] = played
            mediaRevision += 1
        }
        let file = MediaFile(id: target.id, name: Names.derived(source.name, suffix: "(baked)"), path: target.path,
                             frameCount: baked.count, sampleRate: rate)
        do {
            try store.perform(.bakeRegion(track: trackID, regionID, media: file, bake: bake))
            takeIsNewerThanTheSong()
            lastError = nil
        } catch {
            log.error("pitch and texture bake rejected — \(String(describing: error), privacy: .public)")
            lastError = "Could not place the baked region. Its file stays in the song's Media folder."
            dropBufferUnlessHeld(target.id)
            return false
        }
        return true
    }

    /// The first `PitchTextureBake.previewSeconds` of what `bakePitchTexture` would make, in memory,
    /// for the page's Preview; nil when cancelled or unreadable. Nothing in the song changes.
    func pitchTexturePreview(region regionID: RegionID, on trackID: TrackID, pitch: RegionBaking.PitchCorrection?,
                             texture: RegionBaking.GrainTexture?, cancellation: BakeCancellation) async -> SampleBuffer? {
        guard pitch != nil || texture != nil, let track = store.project.track(trackID),
              let region = track.regions.first(where: { $0.id == regionID }),
              let source = store.project.mediaFile(region.original.media), source.kind == .audio,
              let buffer = await originalBuffer(source) else { return nil }
        let start = region.original.offset, rate = source.sampleRate, context = store.project.context
        let length = Swift.min(region.length, Int(PitchTextureBake.previewSeconds * rate))
        let bake = RegionBaking(source: source.id, sourceOffset: start, pitchCorrection: pitch, texture: texture)
        return await Task.detached(priority: .userInitiated) { () -> SampleBuffer? in
            guard let stretch = PitchTextureBake.excerpt(of: buffer, offset: start, length: length),
                  let baked = PitchTextureBake.render(stretch, sampleRate: rate, bake: bake, context: context,
                                                      isCancelled: { cancellation.isCancelled }) else { return nil }
            return baked.right.map { SampleBuffer(left: baked.left, right: $0, sampleRate: rate) }
                ?? SampleBuffer(samples: baked.left, sampleRate: rate)
        }.value
    }

    /// Revert: the baked region plays its original again, at the same stretch — one undo step. The
    /// original is decoded first when the song does not hold it in memory, so it sounds at once.
    func revertBake(region regionID: RegionID, on trackID: TrackID) async {
        guard let region = store.project.track(trackID)?.regions.first(where: { $0.id == regionID }), region.bake != nil,
              let source = store.project.mediaFile(region.original.media) else { return }
        let song = songsOpened
        if samples[source.id] == nil, let buffer = await originalBuffer(source), song == songsOpened {
            samples[source.id] = buffer
            mediaRevision += 1
        }
        guard song == songsOpened else { return }
        do {
            try store.perform(.revertRegionBake(track: trackID, regionID))
            lastError = nil
        } catch {
            log.error("revert rejected — \(String(describing: error), privacy: .public)")
            lastError = "The original file no longer holds this region, so it cannot be reverted."
        }
    }

    /// `file` as the song holds it in memory, or decoded from the package off the main thread.
    private func originalBuffer(_ file: MediaFile) async -> SampleBuffer? {
        if let held = samples[file.id] { return held }
        guard let url = mediaURL(file) else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> SampleBuffer? in
            try? AudioFileImport.decode(url, maximumSeconds: .infinity, maximumFrames: .max)
        }.value
    }

    /// Where the next take is written: a fresh file in the open song's Media folder.
    struct TakeTarget: Sendable {
        let id: MediaID
        let path: String
        let url: URL
    }

    /// `fileExtension` names what is written: `caf` for audio, `mov` for a video take (W7).
    func newTakeTarget(fileExtension: String = "caf") -> TakeTarget? {
        starterKeepsItsOwnPackage()
        // A package renamed in Files while both apps stay in front is followed here too, or the
        // take would make the old name again beside it (review 2026-10-23).
        followMovedPackage()
        guard ensureRecoveryCopy() else { return nil }
        writeStarterForTake()
        guard let package = currentURL else { return nil }
        let id = MediaID()
        let path = "\(MediaFile.directory)/\(id).\(fileExtension)"
        guard let url = MediaFile(id: id, name: "Take", path: path, frameCount: 1, sampleRate: 1).url(in: package) else {
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            lastError = "Could not prepare the song's Media folder. Try again."
            return nil
        }
        if isUnwritten || awaitsFirstWriteAtFreeName { starterMadeFolder = true }
        takesInFlight.began(id)
        store.takeBegan(id)
        return TakeTarget(id: id, path: path, url: url)
    }

    /// The capture of these takes is over, whoever ended it; their files close, are read and land.
    /// Said before the engine or the camera lets go, for that was all that kept an app awake which
    /// has left the screen: a film ends just then, because iOS takes the camera away, and it lands
    /// seconds later. Suspended before that, and ended while suspended, the app lost it: no later
    /// start looks for a film the song does not name.
    func capturesEnded(_ targets: [TakeTarget]) {
        for target in targets { takesInFlight.captureEnded(target.id) }
        if takesInFlight.needTime { beginLandingBackgroundTime() }
    }

    private func beginLandingBackgroundTime() {
        #if canImport(UIKit)
        guard landingBackgroundTask == .invalid else { return }
        landingBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Take landing") { [weak self] in
            MainActor.assumeIsolated { self?.endLandingBackgroundTime() }
        }
        #endif
    }

    private func endLandingBackgroundTime() {
        #if canImport(UIKit)
        guard landingBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(landingBackgroundTask)
        landingBackgroundTask = .invalid
        #endif
    }

    /// A take has just come onto the song. In front, the pause after an edit writes it; away from
    /// there the app can be suspended or swiped away before that pause ends, so it is written now.
    func writeTakeIfAway() {
        if isInBackground || isInactive { saveNow() }
    }

    /// The song has just been written without the takes still on their way: they stay newer than it,
    /// or the next start would not look for them (`TakeRecovery.orphans`) if the app ends before
    /// they are on the song.
    private func keepTakesInFlightNewer(in package: URL) {
        for path in takesInFlight.ids.map({ "\(MediaFile.directory)/\($0).caf" }) + lostTakes.paths {
            let file = package.appendingPathComponent(path)
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        }
    }

    /// The take `newTakeTarget` made room for at `target` did not come to be: it could not
    /// start, or ended with nothing. Another take in flight keeps the package busy.
    func takeAbandoned(_ target: TakeTarget) {
        takeLanded(target.id)
        followRenamedSong()
    }

    /// A cancelled count-in was never on the timeline. Both closed CAF headers can go.
    func discardEmptyTake(_ target: TakeTarget) {
        if let file = try? AVAudioFile(forReading: target.url), file.length == 0 {
            try? FileManager.default.removeItem(at: target.url)
        }
        takeAbandoned(target)
    }

    /// Returns once no take is being recorded into the open song or committed to it. Another
    /// song must not replace this one before: the take would land on a song that does not hold
    /// its track, and its file would stay behind in this one's Media folder (audit 2026-10-23).
    func takesSettled() async {
        while !takesInFlight.isEmpty {
            await withCheckedContinuation { takeWaiters.append($0) }
        }
    }

    private func takeLanded(_ id: MediaID) {
        takesInFlight.landed(id, line: lastError)
        store.takeEnded(id)
        writeTakeIfAway()
        if !takesInFlight.needTime { endLandingBackgroundTime() }
        guard takesInFlight.isEmpty else { return }
        restoreLostTakes()
        settleLeftBehind()
        let waiting = takeWaiters
        takeWaiters = []
        for waiter in waiting { waiter.resume() }
    }

    struct RecordingLane {
        let track: TrackID
        let file: TakeTarget
    }

    private struct ReadTake {
        let frames: Int
        let rate: Double
        let buffer: SampleBuffer?
        let source: URL
        let strandedIn: String?
    }

    private func readTake(_ target: TakeTarget, song: Int) async -> ReadTake? {
        // The take is read where its package is now: renamed in Files since the take began, the
        // package took the file along (second night review, 2026-10-23). Recording changes
        // nothing in the song, so no save has followed the rename yet; follow it here, as
        // `newTakeTarget` does (third night review). A package that did not take it — the song
        // sent to a free name, or back to its own package, while the take ran — gets it moved in;
        // a take that cannot move is read where it was written (fifth night review).
        followMovedPackage()
        var source = target.url
        // A take that could not move in plays now, and the line says where it is: the next open
        // looks for it in the package (sixth night review, 2026-10-23).
        var strandedIn: String?
        if let here = currentURL,
           let there = MediaFile(id: target.id, name: "Take", path: target.path, frameCount: 1, sampleRate: 1).url(in: here) {
            if bring(target.url, to: there, into: here) {
                source = there
            } else if there != target.url {
                strandedIn = target.url.deletingLastPathComponent().deletingLastPathComponent()
                    .deletingPathExtension().lastPathComponent
            }
        }
        // A take the free memory cannot load now is still the musician's recording: it joins the
        // song at its recorded length, silent until the next open loads it. Dropped here, its file
        // stayed in the package with nothing pointing to it (seventh night review, 2026-10-23).
        // `[source]` copies the URL into the task. Capturing the `var` itself is a data-race
        // error under Xcode 27 (region isolation, F40 probe on 2026-12-03).
        let result: Result<TakeAudio, Error> = await Task.detached(priority: .userInitiated) { [source] () -> Result<TakeAudio, Error> in
            Result { () throws -> TakeAudio in
                do {
                    return TakeAudio.decoded(try AudioFileImport.decode(source))
                } catch AudioFileImport.ImportError.noMemory {
                    let header = try AudioFileImport.header(of: source)
                    return TakeAudio.unloaded(frameCount: header.frameCount, sampleRate: header.sampleRate)
                }
            }
        }.value
        // Another song opened meanwhile drops the take; the same song followed keeps it.
        guard songsOpened == song else { return nil }
        let buffer: SampleBuffer?
        let frameCount: Int
        let sampleRate: Double
        switch result {
        case .success(.decoded(let decoded)):
            buffer = decoded
            frameCount = decoded.frameCount
            sampleRate = decoded.sampleRate
        case .success(.unloaded(let count, let rate)):
            buffer = nil
            frameCount = count
            sampleRate = rate
        case .failure(let error):
            log.error("take unreadable — \(error.localizedDescription, privacy: .private)")
            say((error as? LocalizedError)?.errorDescription ?? "The take could not be read. Record it again.")
            return nil
        }
        return ReadTake(frames: frameCount, rate: sampleRate, buffer: buffer, source: source, strandedIn: strandedIn)
    }

    /// Only a replacement destination adds a track in this transaction.
    private static func recoveredRecordingNotices(_ commands: [Command]) -> [String] {
        TakeRecovery.replacementTrackNames(in: commands).map { name in
            "The original recording track is gone. Find the take on \(name)."
        }
    }

    /// Both targets remain in flight until a single history entry owns both media files. A failed
    /// read never installs half a performance; the original CAFs stay available for recovery.
    func commitRecording(_ take: RecordedTake, lanes: [RecordingLane]) async {
        guard let first = lanes.first else { return }
        if lanes.count == 1 {
            await commitTake(take, target: first.file, onto: first.track, tempoMap: take.tempoMap)
            return
        }
        defer {
            for lane in lanes { takeLanded(lane.file.id) }
            followRenamedSong()
        }
        guard lanes.count == 2 else {
            say("The recording has more than two stereo pairs. Its files remain in the song's Media folder.")
            return
        }
        let song = songsOpened
        var reads: [ReadTake] = []
        for lane in lanes {
            guard let read = await readTake(lane.file, song: song) else { return }
            reads.append(read)
        }
        let before = store.project
        let shared = Swift.min(reads[0].frames, reads[1].frames)
        guard take.isCutShort || reads[0].frames == reads[1].frames, reads[0].rate == reads[1].rate else {
            say("The two recorded files have different lengths or rates. Both files remain in the song's Media folder.")
            return
        }
        let time = TimeConversion(tempoMap: take.tempoMap, sampleRate: take.sampleRate)
        let passes = LoopRecording.audioPasses(frameCount: shared, startSample: take.startSample,
                                              startPlayed: take.startPlayed, latency: take.latency, wraps: take.wraps,
                                              loop: take.loop, time: time, meter: before.meterMap)
        guard !passes.isEmpty else { return }
        var files: [MediaFile] = []
        for (lane, read) in zip(lanes, reads) {
            let name = Names.after("Take", taken: before.media.map(\.name) + files.map(\.name))
            let file = MediaFile(id: lane.file.id, name: name, path: lane.file.path,
                                 frameCount: read.frames, sampleRate: read.rate)
            files.append(file)
        }
        let sources = zip(lanes, files).map { (track: $0.0.track, media: $0.1) }
        let commands = LoopRecording.audioCommands(passes, tracks: sources, in: before)
        for (file, read) in zip(files, reads) {
            if let buffer = read.buffer { samples[file.id] = buffer }
            mediaChannels[file.id] = 2
        }
        let committed = perform(commands, title: "Record Two Tracks")
        if committed { takeIsNewerThanTheSong() }
        mediaRevision += 1
        guard committed else {
            for file in files {
                dropBufferUnlessHeld(file.id)
                mediaChannels.removeValue(forKey: file.id)
            }
            return
        }
        let silenced = store.project.newlySilencedMedia(budget: AudioFileImport.songBudgetBytes, comparedTo: before,
                                                        channels: mediaChannels)
        var notices = Self.recoveredRecordingNotices(commands)
        for (file, read) in zip(files, reads) {
            if let folder = read.strandedIn {
                notices.append("\(file.name) is in the folder \(folder) in Files; it could not be moved into the song.")
            } else if read.buffer == nil {
                let over = silenced.contains { $0.id == file.id }
                unfitMedia[file.id] = over ? .overBudget : .noFreeMemory
                notices.append("\(file.name) is in the song but not loaded, so silent.")
            }
        }
        if !silenced.isEmpty {
            notices.append("The next time the song opens, its memory budget leaves \(Self.files(silenced.map(\.name), kind: "audio ")) silent.")
        }
        if !notices.isEmpty { say(notices.joined(separator: " ")) }
    }

    /// Turns a finished take into a region on `track`, lined up with the beat it was played to —
    /// one undo step. The take is decoded off the main thread like an imported file.
    /// `tempoMap` is the one the take was heard against — an external clock's while following one.
    func commitTake(_ take: RecordedTake, target: TakeTarget, onto track: TrackID, tempoMap: TempoMap) async {
        defer {
            takeLanded(target.id)
            followRenamedSong()
        }
        guard let read = await readTake(target, song: songsOpened) else { return }
        let frameCount = read.frames, sampleRate = read.rate, source = read.source
        let buffer = read.buffer, strandedIn = read.strandedIn
        let time = TimeConversion(tempoMap: tempoMap, sampleRate: take.sampleRate)
        // One region, as every take was — or, when the song looped while it recorded, one region
        // per pass of the loop, all cut from this one file at their own offsets (Loop record).
        let passes = LoopRecording.audioPasses(frameCount: frameCount, startSample: take.startSample,
                                               startPlayed: take.startPlayed, latency: take.latency,
                                               wraps: take.wraps, loop: take.loop, time: time,
                                               meter: store.project.meterMap)
        guard !passes.isEmpty else {
            try? FileManager.default.removeItem(at: source)
            return
        }
        if let buffer { samples[target.id] = buffer }
        // What the writer wrote — one input, or a pair (`TakeWriter`) — as an import counts it
        // from the file's header, loaded or not.
        mediaChannels[target.id] = take.channels
        mediaRevision += 1
        let file = MediaFile(id: target.id, name: store.project.nextTakeName(), path: target.path,
                             frameCount: frameCount, sampleRate: sampleRate)
        // A take over earlier audio joins it as a lane of a take folder and sounds over its span
        // (Recovery 4); what was there stays, to be comped. Over nothing it stays a plain region.
        // Every pass of a loop folds the same way, oldest first, so the newest sounds — and the
        // whole loop record is ONE undo step, as a take always was: one Record, one Stop, one
        // file; an undo per pass would leave the file in the song after the last pass went.
        let commands = LoopRecording.audioCommands(passes, tracks: [(track: track, media: file)], in: store.project)
        // A take is never refused, but one that takes the song past its memory budget is said, by
        // the files the song plays that the next open would leave silent (R9) — which, not how
        // many: a take can push one out while a leftover drops back in (second night review).
        let before = store.project
        perform(commands, title: passes.count > 1 ? "Loop Record" : "Record Take")
        let committed = store.project.media.contains { $0.id == file.id }
        if committed { takeIsNewerThanTheSong() }
        dropBufferUnlessHeld(file.id)
        if committed, let notice = Self.recoveredRecordingNotices(commands).first {
            lastError = lastError.map { "\($0) \(notice)" } ?? notice
        }
        if let strandedIn {
            let line = "The take could not be moved into the song and stays in the folder \(strandedIn) in the Files app; it is missing the next time the song opens."
            lastError = lastError.map { "\($0) \(line)" } ?? line
        }
        let silenced = store.project.newlySilencedMedia(budget: AudioFileImport.songBudgetBytes, comparedTo: before,
                                                        channels: mediaChannels)
        if buffer == nil, committed {
            // Silent now is always said; the retry only where the next open makes one. A take past
            // the budget is skipped by the next open's plan and named so in an export; a stranded
            // one is missing there, as its own line says. Never for a take the song refused (eighth
            // and ninth night reviews, 2026-10-23).
            let pastBudget = silenced.contains { $0.id == file.id }
            if strandedIn == nil { unfitMedia[target.id] = pastBudget ? .overBudget : .noFreeMemory }
            let retry = strandedIn == nil && !pastBudget ? " \(Self.noFreeMemory)" : ""
            let line = "\(file.name) is in the song but not loaded, so silent.\(retry)"
            lastError = lastError.map { "\($0) \(line)" } ?? line
        }
        if !silenced.isEmpty {
            let line = "The song now holds more audio than Echoelmusic can keep in memory on this device; the next time it opens, \(Self.files(silenced.map(\.name), kind: "audio ")) \(silenced.count == 1 ? "stays" : "stay") silent."
            lastError = lastError.map { "\($0) \(line)" } ?? line
        }
    }

    /// A file the song refused — its track deleted while the file was read — keeps no buffer:
    /// nothing plays it, and no memory budget counts it. Kept, it stayed until the next open
    /// (ninth night review, 2026-10-23).
    private func dropBufferUnlessHeld(_ id: MediaID) {
        guard !store.project.media.contains(where: { $0.id == id }) else { return }
        guard samples.removeValue(forKey: id) != nil else { return }
        mediaRevision += 1
    }

    /// An edit from a view: done, or — when the song refuses it — said in the status strip, which
    /// VoiceOver also hears, instead of snapping back in silence (audit 2026-11-19). The line goes
    /// with the next edit the song takes. True when it was done.
    @discardableResult
    func attempt(_ command: Command) -> Bool {
        attempting { try store.perform(command) }
    }

    /// The commands as one undo step titled `title`, as `attempt(_:)`.
    @discardableResult
    func attempt(_ commands: [Command], title: String) -> Bool {
        attempting { try store.perform(commands, title: title) }
    }

    /// What a view's plan had nothing to offer for, said as a refusal of the song is (`attempt`):
    /// in the status strip, which VoiceOver also hears, and gone with the next edit the song
    /// takes. `clause` is what follows "Not done:" — a clause of its own, without a full stop
    /// ("the cut does not fall inside this part").
    func refuse(because clause: String) {
        _ = attempting { throw CommandError.invalidValue(parameter: "plan", reason: clause) }
    }

    func editMapping(_ selection: ModulationRouteSelection, _ edit: (inout ModulationRoute) -> Void) {
        _ = attempting { try selection.edit(in: store, edit) }
    }

    func removeMapping(_ selection: ModulationRouteSelection) {
        _ = attempting { try selection.remove(from: store) }
    }

    private func attempting(_ edit: () throws -> Void) -> Bool {
        do {
            try edit()
            if let shown = shownRefusal, lastError == shown { lastError = nil }
            shownRefusal = nil
            return true
        } catch {
            let line = (error as? CommandError)?.sentence ?? "Not done: that does not fit here."
            // The log gets the kind of refusal in fixed words, never this sentence: its clause can
            // quote a value the musician typed.
            DiagnosticLog.app.note(DiagnosticReport.Event.editRefused, because: CommandError.logReason(for: error))
            lastError = line
            shownRefusal = line
            refusals += 1
            return false
        }
    }

    /// True when the song took the commands.
    @discardableResult
    private func perform(_ commands: [Command], title: String) -> Bool {
        do {
            try store.perform(commands, title: title)
            lastError = takesInFlight.staying(of: lastError)
            return true
        } catch {
            log.error("import rejected — \(String(describing: error), privacy: .public)")
            say("Could not add the file to the song. Try again.")
            return false
        }
    }

    /// A line of a take or an import in the status strip, behind what a take said that landed just
    /// before it.
    private func say(_ line: String) {
        lastError = [takesInFlight.staying(of: lastError), line].compactMap { $0 }.joined(separator: " ")
    }

    /// Decodes the audio files of the song just opened, off the main thread, as many as fit in
    /// `AudioFileImport.songBudgetBytes` — what the song plays first (`Project.mediaLoadPlan`).
    /// The rest stay silent and the status line names them. The previous song's buffers are
    /// dropped at once; the engine's snapshot keeps any it still plays.
    private func loadMedia(of project: Project) {
        mediaLoad?.cancel()
        // An export waits for this; a song without media leaves nothing to wait for.
        mediaLoad = nil
        isLoadingMedia = false
        samples = [:]
        unfitMedia = [:]
        mediaChannels = [:]
        mediaRevision += 1
        guard let package = currentURL, !project.media.isEmpty else { return }
        let files = project.media
        let budget = AudioFileImport.songBudgetBytes
        let song = songsOpened
        // Only what the song plays is named as silent; a leftover nothing plays is not loaded and
        // not said, as the export says it (second night review, 2026-10-23).
        let audible = Set(project.audibleMedia)
        isLoadingMedia = true
        mediaLoad = Task { [weak self] in
            // Another song opening cancels this, and the decode stops after the file it is on: a
            // song switch must not wait for the last song's audio (review 2026-10-22).
            let work = Task.detached(priority: .userInitiated) { () -> LoadedMedia in
                // The song stores no channel count: each file's header says what a decode keeps, and
                // the plan counts a stereo file as two channels (W17) — read before the plan is made,
                // so no memory is spent on a plan that does not hold.
                var channels: [MediaID: Int] = [:]
                for file in files where file.kind == .audio {
                    if Task.isCancelled { break }
                    guard let url = file.url(in: package), let header = try? AudioFileImport.header(of: url) else { continue }
                    channels[file.id] = header.channels
                }
                let plan = project.mediaLoadPlan(budget: budget, channels: channels)
                var decoded: [MediaID: SampleBuffer] = [:]
                var unfit = plan.skipped
                var short: [MediaFile] = []
                var used = 0
                for file in plan.load {
                    if Task.isCancelled { break }
                    guard let url = file.url(in: package) else { continue }
                    // The plan trusts the length the song states; the read is limited to the room
                    // left, so a file longer than stated is refused before it is decoded and the
                    // budget holds for a song from anywhere. The room is checked against the file's
                    // header, because the buffer is allocated at that size before it is filled: a
                    // file whose header promises more than it holds (a truncated recording) can be
                    // refused here near the budget though the plan, which counts what it plays, let
                    // it in — and is then named as not loaded, never silent without a word (sixth
                    // night review, 2026-10-23: known, rare, and safer than allocating past the budget).
                    // The room is in values: a stereo frame takes two.
                    let room = Swift.max(0, budget - used) / Project.decodedBytesPerFrame
                    let buffer: SampleBuffer
                    do {
                        buffer = try AudioFileImport.decode(url, maximumSeconds: .infinity, maximumFrames: .max,
                                                            maximumValues: room)
                    } catch AudioFileImport.ImportError.tooLong {
                        // Past the room: named as not loaded, the song too large.
                        unfit.append(file)
                        continue
                    } catch AudioFileImport.ImportError.noMemory {
                        // Past the memory free right now: named as not loaded, for that reason.
                        short.append(file)
                        continue
                    } catch {
                        continue
                    }
                    // What the buffer holds — what it plays, unless its block could not shrink
                    // (fourth and fifth night reviews, 2026-10-23), both sides of a stereo one.
                    used += buffer.heldBytes
                    decoded[file.id] = buffer
                }
                return LoadedMedia(decoded: decoded, unfit: unfit, short: short, channels: channels)
            }
            let loaded = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            // Not cancelled, this is still the song's load: another song's load cancels it first.
            guard let self, !Task.isCancelled else { return }
            self.isLoadingMedia = false
            // The same song followed to a new name in Files keeps what was decoded.
            guard self.songsOpened == song else { return }
            let missing = files.filter { $0.kind == .audio }.count - loaded.decoded.count - loaded.unfit.count - loaded.short.count
            if missing > 0 { self.log.error("media: \(missing, privacy: .public) file(s) missing or unreadable") }
            if !loaded.unfit.isEmpty {
                self.log.error("media: \(loaded.unfit.count, privacy: .public) file(s) past the song's memory budget")
            }
            if !loaded.short.isEmpty {
                self.log.error("media: \(loaded.short.count, privacy: .public) file(s) refused for want of free memory")
            }
            // Beside, not over, what the open said (a move the song still owes).
            for (left, why) in [(loaded.unfit, DocumentController.overBudget), (loaded.short, DocumentController.noFreeMemory)] {
                let silent = left.filter { audible.contains($0.id) }
                guard !silent.isEmpty else { continue }
                let line = "Not loaded, so silent: \(DocumentController.files(silent.map(\.name), kind: "audio ")). \(why)"
                self.lastError = self.lastError.map { "\($0) \(line)" } ?? line
            }
            var notLoaded: [MediaID: NotLoaded] = [:]
            for file in loaded.unfit { notLoaded[file.id] = .overBudget }
            for file in loaded.short { notLoaded[file.id] = .noFreeMemory }
            // Merged, not replaced: a take committed while this load ran keeps its mark (eighth
            // night review, 2026-10-23), as `samples` keeps its buffer below.
            self.unfitMedia.merge(notLoaded) { _, loaded in loaded }
            self.samples.merge(loaded.decoded) { current, _ in current }
            // An import or a take during the load already said its own.
            self.mediaChannels.merge(loaded.channels) { current, _ in current }
            self.mediaRevision += 1
            self.followRenamedSong()
        }
    }

    func refresh() {
        songs = (try? library.list()) ?? []
    }

    // MARK: - Songs of the earlier app

    /// Once per install, when a launch that can read them is confirmed healthy in the foreground:
    /// the songs the earlier Echoelmusic app left in its App Group container and in Application
    /// Support — the one it had open and every one in its library — become songs here. Its files
    /// are only read, never changed or removed, and a song deleted here does not come back.
    private func importEarlierSongs() {
        guard isRestored, !isInBackground, !isInactive, importRun == nil, !importRanThisLaunch,
              !UserDefaults.standard.bool(forKey: Self.importedKey) else { return }
        importWait?.cancel()
        importWait = nil
        let destination = library
        let logger = log
        importRun = Task { [weak self] in
            // Off the main thread: reading and converting a long library must not hold it, or the
            // system ends the app in the middle (review 2026-10-21).
            let work = Task.detached(priority: .utility) {
                DocumentController.runImport(into: destination, log: logger)
            }
            let run = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self else { return }
            self.importRun = nil
            self.endImportBackgroundTime()
            self.refresh()
            for url in run.written { self.releaseHold(on: url) }
            self.earlierSongsWritten += run.written.count
            if !run.written.isEmpty {
                self.earlierSongsNote = self.earlierSongsWritten == 1
                    ? "One song from the earlier Echoelmusic is now in your songs."
                    : "\(self.earlierSongsWritten) songs from the earlier Echoelmusic are now in your songs."
            }
            self.importLeftOut += run.unreadable
            if run.paused {
                // It may not have reached the songs an earlier run could not save: theirs stand.
                for name in run.failed where !self.importUnsaved.contains(name) { self.importUnsaved.append(name) }
            } else {
                // It went through every place: what it could not save is what is left unsaved.
                self.importUnsaved = run.failed
            }
            self.importRetriesOnReturn = run.paused
            if run.paused {
                // Back in front before the run reached its pause point: `sceneEntered` found it
                // still under way, so the wait is armed here.
                self.armImportWait()
            } else {
                self.importRanThisLaunch = true
            }
        }
    }

    /// One run: brings over the songs not written yet and returns where they went. Every step is
    /// kept the moment it happens (`EarlierSongImport` decides), so a run the app ends in the
    /// middle loses nothing already brought over and the next launch knows which song it was on.
    nonisolated private static func runImport(into library: ProjectLibrary, log: Logger) -> EarlierImportRun {
        let defaults = UserDefaults.standard
        var state = loadImport(defaults)
        var run = EarlierImportRun()
        let began = state.runBegan()
        keep(state, defaults)
        guard began else {
            run.finished = state.isFinished
            return run
        }
        // Every place the earlier app wrote to, each song once by its key, read but not converted:
        // a song is converted only once it is marked as under way, so one that ends the app while
        // it converts is the one left out (review 2026-10-22).
        let earlier = earlierPlaces(defaults: defaults)
        var keys: [String] = []
        if Task.isCancelled {
            run.paused = true
        } else {
            state.passOver(earlier.broughtBefore)
            keys = state.found(earlier.keys, sawEverything: earlier.sawEverything)
        }
        keep(state, defaults)
        var written: [URL] = []
        var failed: [String] = []
        var unreadable = 0
        for key in keys {
            // Leaving the foreground pauses the run here, between two songs: a run suspended with a
            // song under way, then ended by the system, would count against that song.
            if Task.isCancelled {
                run.paused = true
                break
            }
            state.willBring(key)
            keep(state, defaults)
            if let project = earlier.project(key) {
                do {
                    written.append(try bring(project, key: key, into: library, defaults))
                    state.brought(key, .written)
                } catch {
                    failed.append(project.name)
                    log.error("import of an earlier song failed — \(error.localizedDescription, privacy: .private)")
                    state.brought(key, .failed)
                }
            } else {
                unreadable += 1
                state.brought(key, .unreadable)
            }
            keep(state, defaults)
            // Only now, with the mark kept, is the package no longer the song under way.
            clearReservation(defaults)
        }
        if run.paused { state.runPaused() } else { state.runEnded() }
        keep(state, defaults)
        log.info("imported \(written.count, privacy: .public) song(s) from the earlier app, \(failed.count, privacy: .public) failed, \(unreadable, privacy: .public) unreadable\(run.paused ? ", paused" : "", privacy: .public)")
        run.written = written
        run.failed = failed
        run.unreadable = unreadable
        run.finished = state.isFinished
        return run
    }

    /// Writes one song into a package of its own. The package and the song's key are noted while
    /// the package is still empty, and stay noted until the run has kept the song's mark: an app
    /// ended in between leaves a package the next launch can tell apart — written, so the song is
    /// marked instead of brought again as "Name 2" (round 4 measurement), or not, so it goes.
    nonisolated private static func bring(_ project: Project, key: String, into library: ProjectLibrary,
                                          _ defaults: UserDefaults) throws -> URL {
        let url = try reservePackage(for: project.name, in: library)
        defaults.set(url.lastPathComponent, forKey: importReservedKey)
        defaults.set(key, forKey: importReservedSongKey)
        do {
            try library.write(project, to: url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            clearReservation(defaults)
            throw error
        }
        return url
    }

    nonisolated private static func clearReservation(_ defaults: UserDefaults) {
        defaults.removeObject(forKey: importReservedKey)
        defaults.removeObject(forKey: importReservedSongKey)
    }

    /// At launch, before the run that was under way is judged: the package it had made for the
    /// song under way when the app ended. Holding the song's document, the song came over and is
    /// marked so — it is neither brought again nor called left out. Without one it is removed,
    /// since only the import made it. `ProjectLibrary.write` replaces the document atomically, so
    /// one that is there is whole.
    nonisolated private static func settleReservedPackage(_ state: inout EarlierSongImport, in library: ProjectLibrary,
                                                          _ defaults: UserDefaults) {
        guard let name = defaults.string(forKey: importReservedKey) else { return }
        let key = defaults.string(forKey: importReservedSongKey)
        clearReservation(defaults)
        guard !name.contains("/"), (name as NSString).pathExtension == ProjectLibrary.fileExtension else { return }
        let url = library.directory.appendingPathComponent(name, isDirectory: true)
        if FileManager.default.fileExists(atPath: url.appendingPathComponent(ProjectLibrary.documentName).path) {
            if let key { state.brought(key, .written) }
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// A free package for an imported song, made here and now. Made at once, not only named: the
    /// open song may be the starter, which takes its own name only on its first save — it then
    /// sees this folder and moves, instead of the two writing into one package. Not closed: a song
    /// started by hand picks its free name on the main thread and creates its folder an instant
    /// later, so a song of the same name brought over in that instant could pick the same one
    /// (review 2026-10-21; kept, since it needs both the same name and the same microseconds).
    nonisolated private static func reservePackage(for name: String, in library: ProjectLibrary) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: library.directory, withIntermediateDirectories: true)
        var url = library.newURL(for: name)
        for _ in 0..<100 {
            do {
                try fm.createDirectory(at: url, withIntermediateDirectories: false)
                return url
            } catch {
                guard fm.fileExists(atPath: url.path) else { throw error }
                url = library.newURL(for: name)
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    nonisolated private static func loadImport(_ defaults: UserDefaults) -> EarlierSongImport {
        EarlierSongImport(isFinished: defaults.bool(forKey: importedKey),
                          done: defaults.stringArray(forKey: importedSongsKey) ?? [],
                          attempts: defaults.integer(forKey: importAttemptsKey),
                          isRunning: defaults.bool(forKey: importRunningKey),
                          current: defaults.string(forKey: importCurrentKey),
                          suspect: defaults.string(forKey: importSuspectKey))
    }

    nonisolated private static func keep(_ state: EarlierSongImport, _ defaults: UserDefaults) {
        defaults.set(state.isFinished, forKey: importedKey)
        defaults.set(state.done.sorted(), forKey: importedSongsKey)
        defaults.set(state.attempts, forKey: importAttemptsKey)
        for (value, key) in [(state.current, importCurrentKey), (state.suspect, importSuspectKey)] {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        defaults.set(state.isRunning, forKey: importRunningKey)
    }

    /// `.v2` since 2026-10-19: builds 10004–10006 ran without the App Group, found nothing and
    /// still marked the import done under the old name, so a device that ran them would never
    /// import once the group is back. The new name lets every such device look once more.
    /// `.v3` since 2026-12-27: builds up to 10107 left out every take saved without a song and brought
    /// others over empty. Each device looks once more, and what it has already stays as it is and
    /// does not come again.
    nonisolated private static let importedKey = "studio.importedEarlierSongs.v3"
    /// Set where a build up to 10107 finished the import. It forgot which songs it brought over, so
    /// they are read from the files again (`LegacySong.Songs.hadThisKeyBefore`).
    nonisolated private static let importedBeforeKey = "studio.importedEarlierSongs.v2"
    /// The songs brought over or left out, by key. Rows of the earlier app's files were kept
    /// under another name until 2026-10-22; no build that shipped wrote either.
    nonisolated private static let importedSongsKey = "studio.importedEarlierSongKeys"
    nonisolated private static let importAttemptsKey = "studio.earlierSongImportAttempts"
    nonisolated private static let importRunningKey = "studio.earlierSongImportRunning"
    /// The song being brought over right now, by key.
    nonisolated private static let importCurrentKey = "studio.earlierSongImportCurrent"
    /// The song a run ended on once already: ending on it again leaves it out.
    nonisolated private static let importSuspectKey = "studio.earlierSongImportSuspect"
    /// The package made for the song under way, until the run has kept that song's mark.
    nonisolated private static let importReservedKey = "studio.earlierSongImportReserved"
    /// The key of the song that package is for.
    nonisolated private static let importReservedSongKey = "studio.earlierSongImportReservedSong"

    /// At every launch, before anything runs: when a run of the import was under way as the app
    /// last ended — a crash, or swiped away — what becomes of it, for the status line.
    private func earlierImportLaunchBegan() -> String? {
        let defaults = UserDefaults.standard
        var state = Self.loadImport(defaults)
        Self.settleReservedPackage(&state, in: library, defaults)
        let interruption = state.launchBegan()
        Self.keep(state, defaults)
        guard let interruption else { return nil }
        switch interruption {
        case .resumes:
            // Swiped away, or ended by the system: it simply goes on, and the status line says so
            // when songs arrive.
            log.info("a run of the import of earlier songs was interrupted — it goes on")
            return nil
        case .leftOut:
            log.error("the import of earlier songs ended twice on the same song — leaving it out")
            return "Echoelmusic ended twice while bringing the same earlier song over, so that song is left out; the others come over as usual."
        case .givenUp:
            log.error("the import of earlier songs ended \(EarlierSongImport.attemptLimit, privacy: .public) runs in a row — not running it again")
            return "Bringing your earlier songs over did not finish after several tries, so Echoelmusic stops trying. Any it brought over are in your songs."
        }
    }

    /// The import only ever reads the earlier app's files; a song left out here is still there.
    nonisolated private static let earlierFilesKept = "The earlier app's files are not changed."

    /// The earlier app's songs in every place it wrote to — its App Group container, and
    /// Application Support, where it wrote while the container was unavailable — each once, by
    /// key. Both are read: songs saved in either are the user's, and a song in both comes over
    /// once (review 2026-10-22).
    nonisolated private static func earlierPlaces(defaults: UserDefaults) -> EarlierPlaces {
        let fm = FileManager.default
        let container = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.com.echoelmusic")
        var places = EarlierPlaces(sawEverything: container != nil)
        let finishedBefore = defaults.bool(forKey: importedBeforeKey)
        for base in [container, fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first].compactMap({ $0 }) {
            let read = earlierSongs(in: base, defaults: defaults)
            if !read.complete { places.sawEverything = false }
            guard let songs = read.songs else { continue }
            for index in 0..<songs.count {
                guard let key = songs.key(at: index), places.at[key] == nil else { continue }
                places.keys.append(key)
                places.at[key] = (songs, index)
                if finishedBefore, songs.hadThisKeyBefore(at: index) { places.broughtBefore.append(key) }
            }
        }
        return places
    }

    /// The open song (`Timeline/timeline.json` + `Clips/clips.json`) and the library
    /// (`Echoel/projects.json.json`, the earlier store appended `.json` to a name ending in it),
    /// read but not converted; nil when this base holds neither. `complete` is false when a file
    /// is there and could not be read: that is not a missing file, and the import must not finish
    /// on it (review 2026-10-22).
    nonisolated private static func earlierSongs(in base: URL, defaults: UserDefaults) -> (songs: LegacySong.Songs?, complete: Bool) {
        var complete = true
        var unreadable: Set<String> = []
        func read(_ path: String) -> Data? {
            let url = base.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            guard let data = try? Data(contentsOf: url) else {
                complete = false
                unreadable.insert(path)
                return nil
            }
            return data
        }
        let clipsPath = "Clips/clips.json"
        let clipsFile = read(clipsPath)
        // The open song's notes are in the clips file. While it is there and cannot be read, the
        // open song waits: converted without them it would come over as an empty shell, and again,
        // whole, under another key once the file reads (review 2026-10-22).
        let timeline = unreadable.contains(clipsPath) ? nil : read("Timeline/timeline.json")
        let library = read("Echoel/projects.json.json")
        guard timeline != nil || library != nil else { return (nil, complete) }
        let clips = clipsFile ?? Data("[]".utf8)
        // The earlier app kept no song tempo; its locked tempo is the one the song was made at. Key,
        // scale, concert pitch and tone system were settings of the app as well.
        let tempo = defaults.bool(forKey: "studio.lockBPM") ? defaults.double(forKey: "studio.lockedBPM") : Tempo.defaultBPM
        let tonality = LegacySong.Tonality(keyRoot: defaults.object(forKey: "echoel.keyRoot") as? Int,
                                           scale: defaults.string(forKey: "echoel.keyScale"),
                                           concertPitch: defaults.object(forKey: "echoel.a4Hz") as? Double,
                                           toneSystem: defaults.string(forKey: "toneSystemID"))
        return (LegacySong.Songs(timeline: timeline, clips: clips, tempo: tempo > 0 ? tempo : Tempo.defaultBPM, tonality: tonality,
                                 library: library.map(LegacySong.libraryRows) ?? LegacySong.libraryRows(Data())), complete)
    }
}

/// The earlier app's songs found by one run, read but not converted.
private struct EarlierPlaces {
    /// Every song's key, in the order of the places and the files, each once.
    var keys: [String] = []
    /// Where each key's song is.
    var at: [String: (songs: LegacySong.Songs, index: Int)] = [:]
    /// The keys an import that a build up to 10107 finished dealt with; none where none did.
    var broughtBefore: [String] = []
    /// The App Group container was there and every file in both places that exists could be read:
    /// only then may the import finish.
    var sawEverything: Bool

    func project(_ key: String) -> Project? {
        at[key].flatMap { $0.songs.project(at: $0.index) }
    }
}

/// What one run of the import of earlier songs did.
private struct EarlierImportRun: Sendable {
    var written: [URL] = []
    /// The names of the songs it read and could not write.
    var failed: [String] = []
    /// Songs it could not read: they are left out.
    var unreadable = 0
    /// It stopped between two songs because the app left the foreground.
    var paused = false
    /// The import is finished: nothing is left to bring over, or it was given up.
    var finished = false
}

/// The Stop of a bake or a preview running off the main thread: set on the main actor, read by the
/// render between blocks. Never on the render thread, so a lock is fine.
final class BakeCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false

    func cancel() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }
}


extension DocumentController {
    /// Generated footage remains in a private staging package until every shot is
    /// ready. This is synchronous on the main actor so a document switch cannot
    /// split the media move and the single project edit.
    func addFilm(_ film: FilmStoryboard, picture: [MediaFile], narration: [AudioFileImport.Imported?],
                 sourceAudio: [AudioFileImport.Imported?], offsets: [Int], from staging: URL,
                 at start: Tick, in original: Project, generation: Int,
                 subtitles: Bool, score: Bool) throws -> ClosedRange<Tick> {
        guard store.documentGeneration == generation, store.project == original, !packageIsBusy else {
            throw FilmDirectorError.changed
        }
        guard picture.count == narration.count, sourceAudio.count == picture.count, offsets.count == picture.count else { throw FilmStoryboard.Failure.material }
        let media = picture.indices.map { FilmStoryboard.Media(picture: picture[$0], voice: narration[$0]?.file,
            sourceSecond: offsets[$0], sourceAudio: sourceAudio[$0]?.file) }
        let importedAudio = (narration + sourceAudio).compactMap { $0 }
        let commands = try film.placement(in: original, at: start, media: media, subtitles: subtitles, score: score)
        let boundaries = try film.boundaries(in: original, startingAt: start)
        let files = picture.filter { original.mediaFile($0.id) == nil } + importedAudio.map(\.file)
        try commitStagedMedia(commands: commands, title: "Add Film Storyboard", files: files,
                              importedAudio: importedAudio, from: staging, in: original, generation: generation)
        return boundaries[0]...boundaries[boundaries.count - 1]
    }

    /// Share the film import transaction, memory limits and undo semantics with
    /// the video sampler. No actor suspension between validation and publication.
    func addVideoPads(_ audio: AudioFileImport.Imported, commands: [Command], from staging: URL,
                      in original: Project, generation: Int, newMovie: MediaFile? = nil) throws {
        let files = newMovie.map { [$0, audio.file] } ?? [audio.file]
        try commitStagedMedia(commands: commands, title: "Make Video Pads", files: files,
                              importedAudio: [audio], from: staging, in: original, generation: generation)
    }

    /// Reuse the same bounded media transaction. An unsuccessful edit leaves no WAV behind.
    func addWorldKit(_ kit: WorldRhythmRender, commands: [Command], from staging: URL,
                     in original: Project, generation: Int) throws {
        let audio = AudioFileImport.Imported(file: kit.file, buffer: kit.buffer, channels: 1)
        try commitStagedMedia(commands: commands, title: "Add World Rhythm", files: [kit.file],
                              importedAudio: [audio], from: staging, in: original, generation: generation)
    }

    private func commitStagedMedia(commands: [Command], title: String, files: [MediaFile],
                                   importedAudio: [AudioFileImport.Imported], from staging: URL,
                                   in original: Project, generation: Int) throws {
        guard store.documentGeneration == generation, store.project == original, !packageIsBusy else {
            throw FilmDirectorError.changed
        }
        try Task.checkCancellation()
        var candidate = original
        for command in commands { try command.apply(to: &candidate) }
        var channels = mediaChannels
        for item in importedAudio { channels[item.file.id] = item.channels }
        guard candidate.newlySilencedMedia(budget: AudioFileImport.songBudgetBytes, comparedTo: original, channels: channels).isEmpty else {
            throw FilmDirectorError.budget
        }
        starterKeepsItsOwnPackage()
        followMovedPackage()
        guard ensureRecoveryCopy(), let package = currentURL else { throw FilmDirectorError.changed }
        var moved: [URL] = []
        do {
            if isUnwritten || awaitsFirstWriteAtFreeName { starterMadeFolder = true }
            for file in files {
                guard let source = file.url(in: staging), let target = file.url(in: package) else {
                    throw FilmStoryboard.Failure.material
                }
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: source, to: target)
                moved.append(target)
            }
            try store.perform(commands, title: title)
        } catch {
            for url in moved { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        for item in importedAudio {
            samples[item.file.id] = item.buffer
            mediaChannels[item.file.id] = item.channels
        }
        mediaRevision += 1
    }
}
