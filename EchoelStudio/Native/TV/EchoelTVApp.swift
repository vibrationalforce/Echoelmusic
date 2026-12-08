import EchoelCore
import Foundation
import Observation
import SwiftUI

@MainActor @Observable
final class StageTVMonitor {
    private(set) var listening = false
    private(set) var peer: String?
    private(set) var feed = StageMonitorFeed()
    private(set) var lastUpdate: Date?
    private(set) var movie: StageMovieFile?
    private(set) var message: String?
    @ObservationIgnored private var link: StageMonitorLink?
    @ObservationIgnored private var reader: Task<Void, Never>?

    func listen() {
        stop()
        let opened = StageMonitorLink(role: .display)
        link = opened
        listening = true
        reader = Task { [weak self] in
            for await event in opened.events {
                guard let self, self.link?.id == opened.id else { return }
                switch event {
                case .connected(let name):
                    self.feed.connect(opened.id)
                    self.peer = name
                    opened.stopInvitations()
                case .state(let state):
                    if self.feed.receive(state, on: opened.id) { self.lastUpdate = Date() }
                case .movie(let transfer, let file):
                    if self.feed.receive(transfer, actualBytes: transfer.bytes, on: opened.id) {
                        self.movie = file
                        self.message = nil
                    }
                case .disconnected: self.stop("Studio disconnected.")
                case .problem(let text): self.message = text
                case .sentMovie: break
                }
            }
        }
        opened.allowInvitations()
    }

    func stop(_ reason: String? = nil) {
        if let link { feed.disconnect(link.id); link.stop() }
        link = nil
        reader?.cancel()
        reader = nil
        movie = nil
        listening = false
        lastUpdate = nil
        peer = nil
        message = reason
    }
}

@main struct EchoelTVApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var monitor = StageTVMonitor()
    @State private var showMovie = false

    var body: some SwiftUI.Scene {
        WindowGroup {
            VStack(alignment: .leading, spacing: 28) {
                Text("Stage monitor").font(.title2)
                if let state = monitor.feed.snapshot, let last = monitor.lastUpdate {
                    Text(state.title).font(.title).lineLimit(2)
                    TimelineView(.periodic(from: .now, by: 1)) { clock in
                        let fresh = clock.date.timeIntervalSince(last) < 3
                        VStack(alignment: .leading) {
                            Text(fresh ? "Bar \(state.bar) · Beat \(state.beat)" : "Waiting for Studio…")
                                .font(.largeTitle).monospacedDigit()
                            if fresh {
                                Text("\(state.playing ? "Playing" : "Stopped") · \(state.bpm, format: .number.precision(.fractionLength(0...1))) BPM")
                            }
                        }
                    }
                } else if let peer = monitor.peer {
                    Text("Waiting for \(peer)…").font(.title)
                } else if monitor.listening {
                    Text("Choose this Apple TV in Studio, then approve its invitation here.")
                }
                if let message = monitor.message { Text(message) }
                HStack {
                    if monitor.movie != nil {
                        Button("Play Reference Movie") { showMovie = true }
                    }
                    if monitor.listening {
                        Button(monitor.peer == nil ? "Stop Listening" : "Disconnect") { monitor.stop() }
                    } else {
                        Button("Allow Studio Connection") { monitor.listen() }
                    }
                }
            }
            .padding(64)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .fullScreenCover(isPresented: $showMovie) {
                if let movie = monitor.movie {
                    StageMovieView(url: movie.url).id(movie.url)
                        .onExitCommand { showMovie = false }
                }
            }
            .onChange(of: monitor.movie?.url) { _, url in if url == nil { showMovie = false } }
            .onChange(of: phase) { _, phase in if phase == .background { monitor.stop() } }
        }
    }
}
