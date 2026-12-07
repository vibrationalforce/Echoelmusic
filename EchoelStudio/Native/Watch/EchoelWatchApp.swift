import SwiftUI

@main
struct EchoelWatchApp: App {
    var body: some Scene { WindowGroup { WatchTransportView() } }
}

private struct WatchTransportView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var remote = WatchTransportRemote()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading) {
                Text(remote.status)
                    .font(.headline)
                    .accessibilityIdentifier("watch.status")
                Button { remote.command(.play) } label: { Label("Play", systemImage: "play.fill") }
                    .disabled(remote.playing != false || remote.pending != nil)
                    .accessibilityIdentifier("watch.play")
                Button { remote.command(.stop) } label: { Label("Stop", systemImage: "stop.fill") }
                    .disabled(remote.playing != true || remote.pending != nil)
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
        #if WATCH_TRANSPORT_ACCEPTANCE
        .task {
            if ProcessInfo.processInfo.arguments.contains("--verify-watch-transport") {
                await WatchTransportProbe.run(remote)
            }
        }
        #endif
    }
}
