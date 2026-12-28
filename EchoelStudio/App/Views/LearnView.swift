import EchoelCore
import EchoelEngine
import Foundation
import SwiftUI

/// Learn (Recovery 8): short chapters on what this build does, each with the way to its controls.
/// The chapters come from `LearnGuide`. The pan exercise has only local state.
/// Personal check results stay in app preferences. A chapter opens as a push inside the page,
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
            if chapter.id == "effects" {
                EchoelSection("Try track pan") {
                    TrackPanExercise()
                }
            }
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

/// A silent exercise outside the live mixer, also safe during an automation pass.
private struct TrackPanExercise: View {
    @State private var pan = 0.0

    var body: some View {
        let split = TrackPanPreview(pan: pan)
        let left = NumberText.percent(split.leftPower * 100, decimals: 1)
        let right = NumberText.percent(split.rightPower * 100, decimals: 1)
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            NoteText("Move the slider to split a mono signal’s power between two channels. This silent example leaves your mix unchanged.")
            Text(Spoken.pan(pan))
                .font(Theme.Font.label)
                .accessibilityHidden(true)
            Slider(value: $pan, in: MixerStrip.panRange, step: 0.05)
                .frame(minHeight: Theme.Size.touch)
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityLabel("Track pan")
                .accessibilityValue("\(Spoken.pan(pan)), left \(left), right \(right)")
                .accessibilityAction(named: "Center pan") { pan = 0 }
            channel("Left", power: split.leftPower, reading: left)
            channel("Right", power: split.rightPower, reading: right)
            Button("Center pan") { pan = 0 }
                .buttonStyle(EchoelRowButtonStyle())
        }
    }

    private func channel(_ title: String, power: Double, reading: String) -> some View {
        ProgressView(value: power) {
            Text(title)
        } currentValueLabel: {
            Text(reading).font(Theme.Font.value)
        }
        .progressViewStyle(.linear)
        .accessibilityValue(reading)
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
    @State private var filter = TrialFilter.all
    @AppStorage("echoel.featureTrial.v1") private var saved = Data()

    init(initialQuery: String) {
        _query = State(initialValue: initialQuery)
    }

    var body: some View {
        let trial = FeatureTrial.current(saved)
        let matches = StudioFeatureIndex.search(query).filter { filter.includes($0, trial: trial) }
        List {
            EchoelSection("My checks · build \(trial.build)") {
                if trial.canSave {
                    NoteText(trial.summary)
                    if let report = trial.report {
                        ShareLink("Share my check results", item: report)
                        NoteText("Shares the version, build, counts, feature IDs and your selected results. Save a copy before testing another build.")
                    }
                } else {
                    NoteText("Build number unavailable. Checks are read-only.")
                }
                Picker("Show", selection: $filter) {
                    ForEach(TrialFilter.allCases, id: \.self) { choice in
                        Text(choice.rawValue).tag(choice)
                    }
                }
                NoteText("Catalog · \(StudioFeatureIndex.date). Earlier evidence is separate from your observations.")
            }
            if matches.isEmpty {
                EchoelSection {
                    NoteText("No matches. Try a name in English or German, or an ID such as ST-019.")
                }
            }
            ForEach(StudioFeatureIndex.groups, id: \.self) { group in
                let items = matches.filter { $0.group == group }
                if query.isEmpty && filter == .all {
                    NavigationLink {
                        List {
                            EchoelSection { featureLinks(items, trial: trial) }
                        }
                        .echoelList()
                        .navigationTitle(group)
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        FeatureRow(title: group, detail: "\(items.count) entries")
                    }
                    .listRowBackground(Theme.Color.surface)
                } else if !items.isEmpty {
                    EchoelSection(group) { featureLinks(items, trial: trial) }
                }
            }
        }
        .echoelList()
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "English, Deutsch or ID")
        .navigationTitle("Feature Matrix")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func featureLinks(_ items: [StudioFeature], trial: FeatureTrial) -> some View {
        ForEach(items) { item in
            NavigationLink {
                FeatureDetailView(item: item, saved: $saved)
            } label: {
                let state = item.canTryOnPhone ? trial.result(for: item.id).rawValue : "Reference"
                FeatureRow(title: item.title, detail: "\(item.id) · \(item.status) · \(state)")
            }
        }
    }
}

private struct FeatureDetailView: View {
    let item: StudioFeature
    @Binding var saved: Data

    var body: some View {
        let trial = FeatureTrial.current(saved)
        List {
            EchoelSection {
                FeatureRow(title: item.title, detail: item.status)
                NoteText(item.german)
                if let note = item.note { ParagraphText(note) }
                if let chapter = item.chapter {
                    NavigationLink {
                        LearnChapterView(chapter: chapter)
                    } label: {
                        FeatureRow(title: chapter.title, detail: "Related chapter in Learn")
                    }
                }
            }
            if item.canTryOnPhone && trial.canSave {
                EchoelSection("My check · build \(trial.build)",
                              footer: "Your observation stays on this device. Choose Unchecked to clear it. This does not change the song or the catalog.") {
                    if let steps = item.rehearsal { ParagraphText(steps) }
                    Picker("Result", selection: result) {
                        ForEach(FeatureTrial.Result.allCases, id: \.self) { choice in
                            Text(choice.rawValue).tag(choice)
                        }
                    }
                }
            } else if !item.canTryOnPhone {
                EchoelSection { NoteText("Reference only. Outside this phone checklist.") }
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

    private var result: Binding<FeatureTrial.Result> {
        Binding {
            FeatureTrial.current(saved).result(for: item.id)
        } set: { choice in
            var latest = FeatureTrial.current(saved)
            latest.record(choice, for: item.id)
            if let data = latest.saved() { saved = data }
        }
    }
}

private extension FeatureTrial {
    static func current(_ data: Data) -> FeatureTrial {
        let info = Bundle.main.infoDictionary
        return FeatureTrial(version: info?["CFBundleShortVersionString"] as? String ?? "?",
                            build: info?["CFBundleVersion"] as? String ?? "?", saved: data)
    }
}

private enum TrialFilter: String, CaseIterable {
    case all = "All entries"
    case phone = "Phone checklist"
    case unchecked = "Unchecked"
    case issues = "Issues or blocked"
    case worked = "Worked for me"
    case reference = "Reference only"

    func includes(_ item: StudioFeature, trial: FeatureTrial) -> Bool {
        if self == .all { return true }
        if self == .reference { return !item.canTryOnPhone }
        guard item.canTryOnPhone else { return false }
        let value = trial.result(for: item.id)
        switch self {
        case .phone: return true
        case .unchecked: return value == .untested
        case .issues: return value == .failed || value == .blocked
        case .worked: return value == .works
        case .all, .reference: return false
        }
    }
}
