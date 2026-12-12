import EchoelCore
import Foundation
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor @Observable
final class StageMonitorSender {
    static let shared = StageMonitorSender()
    private(set) var link: StageMonitorLink?
    private(set) var peer: String?
    private(set) var sending = false
    private(set) var message: String?
    @ObservationIgnored private var events: Task<Void, Never>?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var background: NSObjectProtocol?
    @ObservationIgnored private var sequence: UInt64 = 0
    @ObservationIgnored private var movieSequence: UInt64 = 0

    private init() {
        background = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                             object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    func start(store: ProjectStore, engine: AudioEngine) {
        stop()
        let opened = StageMonitorLink(role: .studio)
        link = opened
        events = Task { [weak self, weak store, weak engine] in
            for await event in opened.events {
                guard let self, self.link?.id == opened.id else { return }
                switch event {
                case .connected(let name):
                    self.peer = name
                    guard let store, let engine else { self.stop(); return }
                    self.heartbeat = Task { [weak self, weak store, weak engine] in
                        while !Task.isCancelled {
                            guard let self, self.link?.id == opened.id, let store, let engine else { return }
                            self.sequence &+= 1
                            let song = store.project
                            let tick = MusicalTime.integer(engine.heardTick(in: song))
                            let state = StageMonitorSnapshot(session: opened.id, sequence: self.sequence, project: song,
                                                              tick: tick, bpm: engine.playedTempoMap(of: song).bpm(at: tick),
                                                              playing: engine.isPlaying,
                                                              playedMeter: engine.playedMeterMap(of: song))
                            do { try opened.send(state); try await Task.sleep(for: .milliseconds(500)) }
                            catch {
                                if !Task.isCancelled { self.stop("The TV connection ended.") }
                                return
                            }
                        }
                    }
                case .disconnected: self.stop("The TV disconnected.")
                case .sentMovie: self.sending = false; self.message = "Reference movie delivered."
                case .problem(let text): self.sending = false; self.message = text
                default: break
                }
            }
        }
    }

    func sendMovie(_ url: URL) {
        guard let opened = link, peer != nil, !sending else { return }
        sending = true
        message = "Preparing reference movie…"
        movieSequence &+= 1
        let revision = movieSequence
        Task {
            do {
                let (file, transfer) = try await Task.detached {
                    let scope = url.startAccessingSecurityScopedResource()
                    defer { if scope { url.stopAccessingSecurityScopedResource() } }
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard url.isFileURL, url.pathExtension.lowercased() == "mp4",
                          let transfer = StageMovieTransfer(session: opened.id, sequence: revision, bytes: size) else {
                        throw CocoaError(.fileReadUnsupportedScheme)
                    }
                    let copy = StageMovieFile(StageMovieFile.privateURL())
                    try FileManager.default.copyItem(at: url, to: copy.url)
                    guard StageMovieFileFormat.accepts(copy.url, bytes: size) else { throw CocoaError(.fileReadCorruptFile) }
                    return (copy, transfer)
                }.value
                guard link?.id == opened.id else { return }
                message = "Sending reference movie…"
                opened.send(file, as: transfer)
            } catch {
                guard link?.id == opened.id else { return }
                sending = false
                message = "Choose a self-contained MP4 up to 256 MiB."
            }
        }
    }

    func stop(_ reason: String? = nil) {
        let closing = link
        link = nil
        peer = nil
        sending = false
        sequence = 0
        movieSequence = 0
        heartbeat?.cancel()
        events?.cancel()
        heartbeat = nil
        events = nil
        closing?.stop()
        message = reason
    }
}

struct StageMonitorSenderView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @State private var sender = StageMonitorSender.shared
    @State private var browse = false
    @State private var chooseMovie = false

    var body: some View {
        List {
            EchoelSection("Stage monitor") {
                if let peer = sender.peer {
                    Text(peer)
                    Button("Send Reference Movie…") { chooseMovie = true }.disabled(sender.sending)
                    Button("Disconnect") { sender.stop() }
                } else {
                    Button("Choose Apple TV…") {
                        sender.start(store: store, engine: engine)
                        browse = true
                    }
                }
                NoteText("On the Apple TV, choose Allow Studio Connection. After you approve the invitation there, the TV sees the song title, bar, beat, tempo and transport. Send Reference Movie shares one MP4 you choose, up to 256 MiB.")
                if let message = sender.message { Text(message) }
            }
        }
        .echoelList()
        .navigationTitle("Apple TV")
        .sheet(isPresented: $browse) {
            if let link = sender.link {
                StageMonitorBrowser(link: link) { selected in
                    browse = false
                    if !selected { sender.stop() }
                }
                .interactiveDismissDisabled()
            }
        }
        .fileImporter(isPresented: $chooseMovie, allowedContentTypes: [.mpeg4Movie]) { result in
            if case .success(let url) = result { sender.sendMovie(url) }
        }
    }
}
