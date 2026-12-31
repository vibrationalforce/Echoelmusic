import SwiftUI

@main
@MainActor
struct EchoelWatchApp: App {
    @State private var remote: WatchTransportRemote

    init() {
        let remote = WatchTransportRemote()
        _remote = State(initialValue: remote)
        #if WATCH_TRANSPORT_ACCEPTANCE
        WatchTransportProbe.start(remote)
        #endif
    }

    var body: some Scene { WindowGroup { WatchTransportView(remote: remote) } }
}

private struct WatchTransportView: View {
    @Environment(\.scenePhase) private var scenePhase
    let remote: WatchTransportRemote

    var body: some View {
        ScrollView {
            VStack(alignment: .leading) {
                Text(remote.status)
                    .font(.headline)
                    .accessibilityIdentifier("watch.status")
                Button { remote.command(.play) } label: { Label("Play", systemImage: "play.fill") }
                    .disabled(remote.playing != false || remote.waiting || remote.pending != nil)
                    .accessibilityIdentifier("watch.play")
                Button { remote.command(.stop) } label: { Label("Stop", systemImage: "stop.fill") }
                    .disabled(remote.playing == nil || remote.pending != nil)
                    .accessibilityIdentifier("watch.stop")
            }
        }
        .task(id: scenePhase) {
            remote.setActive(scenePhase == .active)
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                remote.refresh()
            }
        }
    }
}
