import EchoelCore
import SwiftUI

struct StreamDestinationPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    let choose: (StreamPlatform) -> Void

    private var groups: [(String, [StreamPlatform])] {
        let relay: [StreamPlatform] = [.restream, .owncast, .peertube, .customRTMP]
        let providers = StreamPlatform.offered.filter { !relay.contains($0) }
        return [("Platforms", providers), ("Relays and own servers", relay)]
    }

    var body: some View {
        List {
            ForEach(groups, id: \.0) { group in
                let matches = group.1.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
                if !matches.isEmpty {
                    Section(group.0) {
                        ForEach(matches, id: \.self) { platform in
                            Button { choose(platform) } label: {
                                Text(platform.title)
                                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                        }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Find a destination")
        .overlay {
            if !search.isEmpty && !StreamPlatform.offered.contains(where: { $0.title.localizedCaseInsensitiveContains(search) }) {
                ContentUnavailableView.search(text: search)
            }
        }
        .navigationTitle("Add Destination")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }
}
