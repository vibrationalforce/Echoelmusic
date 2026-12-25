import EchoelCore
import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// Reachable from EchoelAI and from Go Live. This reader owns neither transport
/// controls nor the publisher's destination list. Every new presentation is empty.
@MainActor
struct StudioBrowserView: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var fields = ["", "", ""]
    @State private var samples = [[StudioProbe]]()
    @State private var generation = UUID()
    @State private var work: Task<Void, Never>?
    @State private var message = "Bereit. Erst beim Start werden Daten abgerufen."
    @State private var search = ""
    @State private var selected = 0
    @State private var previous: Int?
    @State private var report: StudioReadDocument?
    @State private var exporting = false
    @State private var exportID = UUID()

    private var latest: [StudioProbe] { samples.last ?? [] }
    private var active: Bool { work != nil }
    private var sources: [StudioReadSource]? { StudioReadSource.batch(fields) }

    var body: some View {
        let ticket = exportID
        List {
            controls
            if !samples.isEmpty {
                results
                export
            }
        }
        .navigationTitle("Browser & Streams")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: phase) { _, value in
            if value != .active { clear() }
        }
        .onDisappear { clear() }
        .fileExporter(isPresented: $exporting, document: report, contentType: .json,
                      defaultFilename: "Echoel-Studio-Messung") { result in
            guard ticket == exportID, phase == .active, report != nil else { return }
            report = nil
            switch result {
            case .success: message = "Datei gesichert."
            case .failure: message = "Export abgebrochen oder fehlgeschlagen."
            }
        }
    }

    @ViewBuilder private var controls: some View {
        Section {
            Button("Drei HLS-Testlisten eintragen") { fill(StudioReadSource.testLists) }
                .accessibilityIdentifier("studio.reader.ireplay")
                .disabled(active)
            Button("Obscura und Kitesurf eintragen") {
                fill(["https://api.github.com/repos/h4ckf0r0day/obscura",
                      "https://api.github.com/repos/cloudflare/kitesurf", ""])
            }
            .disabled(active)
        } header: {
            Text("Vorlagen")
        } footer: {
            Text("iReplay.tv · HD, Audio und Einzelbilder desselben Livekanals. Geprüft wird der Fortschritt der Listen. Die Wiedergabequalität bleibt offen.")
        }

        Section {
            ForEach(0..<3, id: \.self) { i in
                TextField("HTTPS · Quelle \(i + 1)", text: Binding(get: { fields[i] }, set: { value in
                    guard !active else { return }
                    fields[i] = StudioReadSource.draft(value)
                    invalidate()
                    if value.utf8.count > 2048 { message = "Adresse zu lang. Maximal 2048 Bytes." }
                }), axis: .vertical)
                .lineLimit(1...4)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .font(.callout.monospaced())
                .disabled(active)
                .accessibilityLabel("HTTPS-Adresse \(i + 1)")
                .accessibilityIdentifier("studio.reader.source.\(i)")
            }
        } header: {
            Text("Bis zu drei öffentliche Quellen")
        } footer: {
            Text("Nur vertrauenswürdige, kostenlose Ziele ohne Schlüssel oder private Pfade. Jeder Anbieter sieht deine IP-Adresse. Kein Mobilfunk, keine Anmeldung, keine Weiterleitungen. Maximal 256 KiB pro Quelle und Runde.")
        }

        Section {
            if active {
                Button("Messung stoppen", role: .destructive) {
                    cancel()
                    announceStatus()
                }
                    .accessibilityIdentifier("studio.reader.stop")
            } else {
                Button("Zweimal messen · 15 s Pause") { start(repeatCheck: true) }
                    .disabled(sources == nil || phase != .active)
                    .accessibilityIdentifier("studio.reader.watch")
                Button("Einmal lesen") { start(repeatCheck: false) }
                    .disabled(sources == nil || phase != .active)
                    .accessibilityIdentifier("studio.reader.read")
            }
            if !active && sources == nil && fields.contains(where: { !$0.isEmpty }) {
                if let index = fields.firstIndex(of: StudioReadSource.tooLong) {
                    Button("Zu lange Adresse in Feld \(index + 1) entfernen") {
                        fields[index] = ""
                        invalidate()
                    }
                } else {
                    Text("Bitte unterschiedliche HTTPS-Adressen ohne IP, Port, Parameter oder Fragment eintragen.")
                }
            }
            HStack {
                if active { ProgressView() }
                Text(message).font(.footnote)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("studio.reader.status")
            Button("Leeren") { clear() }
        } footer: {
            Text("Im Vordergrund lassen. Beim Verlassen oder Sperren wird die Messung verworfen. Ein laufender Sendestream bleibt unabhängig davon aktiv.")
        }
    }

    @ViewBuilder private var results: some View {
        let rounds = samples
        let rows = rounds.last ?? []
        let choice = selected
        let slots = StudioReadSource.slots(fields)
        Section("Messung \(rounds.count)") {
            ForEach(rows.indices, id: \.self) { i in
                let base = rounds.count == 2 && rounds[0].indices.contains(i) ? rounds[0][i] : nil
                let item = rows[i]
                VStack(alignment: .leading, spacing: 5) {
                    Text("Kanal \(i + 1) · \(item.source.url.host ?? "")").font(.headline)
                    if slots.indices.contains(i), slots[i] != i {
                        Text("Adresse aus Feld \(slots[i] + 1)").font(.caption)
                    }
                    Text(verbatim: item.source.url.lastPathComponent).font(.caption).lineLimit(2)
                    if let base {
                        Text(verbatim: "Runde 1 · " + describe(base, since: nil)).font(.caption.monospacedDigit())
                    }
                    Text(verbatim: (base == nil ? "" : "Runde 2 · ") + describe(item, since: base))
                        .font(.body.monospacedDigit())
                    Text("\(item.latencyMS) ms · \(item.captured, style: .time)").font(.caption)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("studio.reader.row.\(i)")
            }
        }
        if rows.contains(where: { $0.page != nil }) {
            Section("Seiten lesen") {
                TextField("Text suchen oder Linkziel prüfen", text: $search)
                    .autocorrectionDisabled()
                    .onChange(of: search) { _, value in
                        if value.count > 96 { search = String(value.prefix(96)) }
                    }
                ForEach(rows.indices, id: \.self) { i in
                    if let page = rows[i].page {
                        Button {
                            select(i)
                        } label: {
                            Label("\(i + 1) · \(page.title)", systemImage: i == choice ? "checkmark.circle" : "doc.text")
                        }
                        .accessibilityAddTraits(i == choice ? .isSelected : [])
                        if !search.isEmpty {
                            let found = [page.title, page.summary, page.text].contains {
                                $0.localizedCaseInsensitiveContains(search)
                            }
                            Text(found ? "Text gefunden" : "Kein Treffer im Auszug").font(.caption)
                        }
                    }
                }
                if let previous {
                    Button("Zurück zu Kanal \(previous + 1)") {
                        selected = previous
                        self.previous = nil
                    }
                }
            }
            if rows.indices.contains(choice), let page = rows[choice].page {
                reading(page, rows: rows, choice: choice)
            }
            let comparisons = StudioProbe.comparisons(rows)
            if !comparisons.isEmpty {
                Section {
                    ForEach(comparisons, id: \.self) { Text(verbatim: $0) }
                } header: {
                    Text("Preisspanne und Differenz")
                } footer: {
                    Text("Nur gleiche Währung und Laufzeit. Konditionen und Steuern am Original prüfen.")
                }
            }
        }
    }

    @ViewBuilder private func reading(_ page: StudioWebPage, rows: [StudioProbe], choice: Int) -> some View {
        Section {
            Text(verbatim: page.summary)
            DisclosureGroup("Lesetext") {
                Text(verbatim: page.text).textSelection(.enabled)
            }
            if !page.prices.isEmpty { Text(verbatim: page.prices.joined(separator: "\n")) }
            if !page.licenses.isEmpty { Text(verbatim: "Lizenzangaben · " + page.licenses.joined(separator: ", ")) }
            if !page.issues.isEmpty { Text(verbatim: page.issues.joined(separator: "\n")) }
        } header: {
            Text("Kanal \(choice + 1) · Auszug")
        } footer: {
            Text("Statische Inhalte. Preise und Lizenzangaben bleiben Hinweise.")
        }
        Section {
            ForEach(rows.indices, id: \.self) { target in
                if target != choice, rows[target].page != nil {
                    let linked = page.links.contains { StudioReadSource($0) == rows[target].source }
                    Button(linked ? "Link zu Kanal \(target + 1) öffnen" : "Kein Link zu Kanal \(target + 1)") {
                        select(target)
                    }.disabled(!linked)
                    if linked && !search.isEmpty {
                        let found = rows[choice].containsLink(to: rows[target], expecting: search)
                        Text(found ? "Link und Zieltext gefunden" : "Zieltext fehlt")
                    }
                }
            }
            DisclosureGroup("Linkziele · \(page.links.count)") {
                ForEach(page.links, id: \.self) { address in
                    Text(verbatim: address).font(.footnote).textSelection(.enabled)
                }
            }
        } header: {
            Text("Navigation in den geladenen Seiten")
        }
    }

    private var export: some View {
        Section {
            Button("Messprotokoll sichern") { save(details: false) }
                .disabled(active)
                .accessibilityIdentifier("studio.reader.receipt")
            if latest.contains(where: { $0.page != nil }) {
                Button("Mit Seitenauszügen sichern") { save(details: true) }.disabled(active)
            }
        } footer: {
            Text("Das Messprotokoll enthält Geräteklasse, Systemversion, Build, Zeiten und Zustände. Der zweite Export enthält auch öffentliche Textauszüge. Gesicherte Dateien bleiben nach dem Sperren erhalten.")
        }
    }

    private func describe(_ item: StudioProbe, since base: StudioProbe?) -> String {
        if let problem = item.problem {
            switch problem {
            case .network: return "Verbindung fehlgeschlagen · WLAN prüfen"
            case .http: return "Antwort abgelehnt · Status oder Umleitung"
            case .tooLarge: return "Antwort über 256 KiB"
            case .format: return "Format oder Inhalt nicht unterstützt"
            }
        }
        guard let state = item.state(since: base) else {
            guard let page = item.page else { return "Kein Messwert" }
            guard let old = base?.page else { return "Seite gelesen · \(page.issues.count) Hinweise" }
            let same = page.text == old.text && page.title == old.title && page.summary == old.summary
                && page.links == old.links && page.issues == old.issues && page.prices == old.prices
                && page.licenses == old.licenses
            return same ? "Auszug unverändert" : "Auszug geändert"
        }
        let current = item.playlist?.lastSequence.map { String($0) } ?? "–"
        let old = base?.playlist?.lastSequence.map { String($0) } ?? "–"
        switch state {
        case .initial: return base == nil ? "Erste Sequenz · \(current)" : "Ohne Vergleich · \(current)"
        case .progressing: return "Fortschritt · \(old) → \(current)"
        case .stalled: return "Keine neue Sequenz · \(current)"
        case .waiting: return "Messabstand zu kurz · \(current)"
        case .ended: return "Listenende · \(current)"
        case .master: return "Variantenliste · direkte Medienliste wählen"
        case .reset: return "Sequenz zurückgesetzt · \(old) → \(current)"
        }
    }

    private func select(_ index: Int) {
        guard index != selected, latest.indices.contains(index) else { return }
        previous = selected
        selected = index
    }

    private func fill(_ values: [String]) {
        guard !active, values.count == 3 else { return }
        fields = values
        invalidate()
        message = "Adressen prüfen und Messung starten."
    }

    private func invalidate() {
        samples = []
        previous = nil
        selected = 0
        search = ""
        exportID = UUID()
        exporting = false
        report = nil
        message = "Bereit."
    }

    private func announceStatus() {
        if voiceOver, phase == .active {
            Theme.Accessibility.announce(Announcement(message, priority: .normal))
        }
    }

    private func cancel() {
        generation = UUID()
        work?.cancel()
        work = nil
        invalidate()
        message = "Abgebrochen. Keine Ergebnisse übernommen."
    }

    private func clear() {
        cancel()
        fields = ["", "", ""]
        message = "Sitzung geleert."
    }

    private func start(repeatCheck: Bool) {
        guard !active, phase == .active, let sources else { return }
        invalidate()
        let current = UUID()
        generation = current
        message = "Erste Messung läuft …"
        work = Task { @MainActor in
            defer { if generation == current { work = nil } }
            do {
                for round in 0..<(repeatCheck ? 2 : 1) {
                    if round == 1 {
                        message = "Erste Runde abgeschlossen. Zweite Messung in 15 Sekunden."
                        try await Task.sleep(for: .seconds(15))
                        guard generation == current, phase == .active else { return }
                        message = "Zweite Messung läuft …"
                    }
                    let rows = try await StudioProbe.read(sources) { source in
                        try await StudioReaderTransport.fetch(source)
                    }
                    try Task.checkCancellation()
                    guard generation == current, phase == .active else { return }
                    samples.append(rows)
                    if !rows.indices.contains(selected) || rows[selected].page == nil {
                        previous = nil
                        selected = rows.firstIndex(where: { $0.page != nil }) ?? 0
                    } else if let prior = previous, !rows.indices.contains(prior) || rows[prior].page == nil {
                        previous = nil
                    }
                }
                message = StudioProbe.summary(samples)
                announceStatus()
            } catch {
                guard generation == current else { return }
                invalidate()
                message = "Messung unterbrochen."
                announceStatus()
            }
        }
    }

    private func save(details: Bool) {
        #if targetEnvironment(simulator)
        let device = "simulator"
        #elseif targetEnvironment(macCatalyst)
        let device = "mac"
        #else
        let device = UIDevice.current.model == "iPhone" && !ProcessInfo.processInfo.isiOSAppOnMac ? "iPhone" : "other"
        #endif
        guard !active, let record = StudioReadReport(samples: samples, device: device,
            system: UIDevice.current.systemVersion,
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
            includeExtracts: details), let data = try? record.json() else {
            message = "Kein vollständiger Messstand zum Sichern."
            return
        }
        exportID = UUID()
        report = StudioReadDocument(data: data)
        exporting = true
    }
}

private struct StudioReadDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
