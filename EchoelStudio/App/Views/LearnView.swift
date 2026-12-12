import EchoelCore
import SwiftUI

/// Learn (Recovery 8): short chapters on what this build does, each with the way to its controls.
/// The words are data (`LearnGuide` in EchoelCore), so this page only draws and searches them.
/// It reads nothing that changes while it is open. A chapter opens as a push inside the page,
/// never as a second sheet (Law 7).
struct LearnView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let found = LearnGuide.search(query)
        let count = StudioFeatureIndex.search(query).count
        NavigationStack {
            List {
                EchoelSection {
                    NavigationLink {
                        FeatureMatrixView(initialQuery: count == 0 ? "" : query)
                    } label: {
                        FeatureRow(title: "Feature Matrix",
                                   detail: query.isEmpty || count == 0
                                       ? "\(StudioFeatureIndex.entries.count) entries · Includes plans and earlier tests"
                                       : "\(count) matching entries")
                    }
                }
                if found.isEmpty && count == 0 {
                    EchoelSection {
                        NoteText("No chapter or entry mentions “\(query)”.")
                    }
                } else if !found.isEmpty {
                    EchoelSection {
                        ForEach(found) { chapter in
                            NavigationLink {
                                LearnChapterView(chapter: chapter)
                            } label: {
                                chapterRow(chapter)
                            }
                        }
                    }
                }
            }
            .echoelList()
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Learn")
            .navigationTitle("Learn")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) } }
        }
        .preferredColorScheme(.dark)
    }

    private func chapterRow(_ chapter: LearnChapter) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            Text(chapter.title)
                .font(Theme.Font.body)
                .foregroundStyle(Theme.Color.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(chapter.summary)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, Theme.Space.xxs)
        .accessibilityElement(children: .combine)
    }
}

/// One chapter: where its controls are, then its text.
private struct LearnChapterView: View {
    let chapter: LearnChapter

    var body: some View {
        List {
            EchoelSection("Where") {
                ForEach(chapter.paths.indices, id: \.self) { index in
                    pathRow(chapter.paths[index])
                }
            }
            EchoelSection {
                ForEach(chapter.paragraphs.indices, id: \.self) { index in
                    ParagraphText(chapter.paragraphs[index])
                }
            }
        }
        .echoelList()
        .navigationTitle(chapter.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func pathRow(_ path: [StudioPlace]) -> some View {
        Text(LearnChapter.line(path))
            .font(Theme.Font.label)
            .foregroundStyle(Theme.Color.text)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, Theme.Space.xxs)
            .accessibilityLabel(LearnChapter.spoken(path))
    }
}

private struct FeatureRow: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            Text(title)
                .font(Theme.Font.body)
                .foregroundStyle(Theme.Color.text)
                .fixedSize(horizontal: false, vertical: true)
            NoteText(detail)
        }
        .frame(maxWidth: .infinity, minHeight: Theme.Size.touch, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Search all entries together, or browse nine small lists. Stay in Learn's stack.
private struct FeatureMatrixView: View {
    @State private var query: String

    init(initialQuery: String) {
        _query = State(initialValue: initialQuery)
    }

    var body: some View {
        let matches = StudioFeatureIndex.search(query)
        List {
            EchoelSection {
                NoteText("Snapshot · \(StudioFeatureIndex.date). Includes plans and earlier tests. Device and host checks are pending.")
            }
            if matches.isEmpty {
                EchoelSection {
                    NoteText("No matches. Try a name in English or German, or an ID such as ST-019.")
                }
            }
            ForEach(StudioFeatureIndex.groups, id: \.self) { group in
                let items = matches.filter { $0.group == group }
                if query.isEmpty {
                    NavigationLink {
                        List {
                            EchoelSection { featureLinks(items) }
                        }
                        .echoelList()
                        .navigationTitle(group)
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        FeatureRow(title: group, detail: "\(items.count) entries")
                    }
                    .listRowBackground(Theme.Color.surface)
                } else if !items.isEmpty {
                    EchoelSection(group) { featureLinks(items) }
                }
            }
        }
        .echoelList()
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "English, Deutsch or ID")
        .navigationTitle("Feature Matrix")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func featureLinks(_ items: [StudioFeature]) -> some View {
        ForEach(items) { item in
            NavigationLink {
                FeatureDetailView(item: item)
            } label: {
                FeatureRow(title: item.title, detail: "\(item.status) · \(item.id)")
            }
        }
    }
}

private struct FeatureDetailView: View {
    let item: StudioFeature

    var body: some View {
        List {
            EchoelSection {
                FeatureRow(title: item.title, detail: item.status)
                if let note = item.note { ParagraphText(note) }
                if let chapter = item.chapter {
                    NavigationLink {
                        LearnChapterView(chapter: chapter)
                    } label: {
                        FeatureRow(title: chapter.title, detail: "Related chapter in Learn")
                    }
                }
            }
            EchoelSection("Earlier checks · \(StudioFeatureIndex.date)",
                          footer: "An earlier result does not confirm this build on your device.") {
                ForEach(item.checks, id: \.label) { check in
                    FeatureRow(title: check.label, detail: check.value)
                }
            }
        }
        .echoelList()
        .navigationTitle(item.id)
        .navigationBarTitleDisplayMode(.inline)
    }
}
