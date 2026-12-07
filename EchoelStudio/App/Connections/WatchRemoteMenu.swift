import SwiftUI

struct WatchRemoteMenu: View {
    @Environment(WatchTransportController.self) private var transport

    var body: some View {
        Menu("Apple Watch Remote", systemImage: "applewatch") {
            Toggle("Allow Play and Stop", isOn: Binding(get: { transport.enabled }, set: { transport.setEnabled($0) }))
                .accessibilityIdentifier("watch.remote.enabled")
            Text(transport.connection)
        }
    }
}
