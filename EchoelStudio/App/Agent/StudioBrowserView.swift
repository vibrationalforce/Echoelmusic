import EchoelCore
import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// Reachable from EchoelAI and from Go Live. This reader owns neither transport
/// controls nor the publisher's destination list. Every new presentation is empty.
/// Up to three sources run side by side, each with its own choice, stop, reset and result
/// (`StudioReadBoard`). Nothing is requested before a source is chosen and read by a tap.
@MainActor
struct StudioBrowserView: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @State private var board = StudioReadBoard()
    @State private var work: [Int: Task<Void, Never>] = [:]
    @State private var comparesTwice = true
    @State private var notice: String?
    @State private var search = ""
    @State private var selected = 0
    @State private var previous: Int?
    @State private var report: StudioReadDocument?
    @State private var exporting = false
    @State private var exportID = UUID()

    private var active: Bool { !board.running.isEmpty }
    private var pages: [Int] { board.channels.indices.filter { extract($0) != nil } }
    /// The page on screen: the chosen one while it is there, else the first that was read.
    private var shown: Int? { pages.contains(selected) ? selected : pages.first }

    private func extract(_ channel: Int) -> StudioWebPage? {
        board.channels.indices.contains(channel) ? board.channels[channel].latest?.page : nil
    }

    var body: some View {
        let ticket = exportID
        List {
            kinds
            templates
            ForEach(board.channels.indices, id: \.self) { index in
                channelSection(index)
            }
            request
            if !pages.isEmpty { pageSections }
            if board.channels.contains(where: { !$0.samples.isEmpty }) { export }
        }
        .navigationTitle("Browser & Streams")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        // The one main action stays at the lower edge, within a thumb's reach.
        .safeAreaInset(edge: .bottom) { actionBar }
        .onChange(of: phase) { _, value in
            if value != .active { clear() }
        }
        .onDisappear { clear() }
        .fileExporter(isPresented: $exporting, document: report, contentType: .json,
                      defaultFilename: "Echoel-Studio-Messung") { result in
            guard ticket == exportID, phase == .active, report != nil else { return }
            report = nil
            switch result {
            case .success: notice = "Datei gesichert."
            case .failure: notice = "Export abgebrochen oder fehlgeschlagen."
            }
        }
    }

    // MARK: - What this page does and does not do

    private var kinds: some View {
        Section {
            kind("Lesen · hier", "Holt den Text einer öffentlichen Seite oder den Stand einer HLS-Liste. Spielt nichts ab und sendet keinen Ton und kein Bild.")
            kind("Ansehen · beim Anbieter", "Bild und Ton einer Quelle öffnest du in Safari oder in der App des Anbieters.")
            kind("Senden · Go Live", streaming?.isOn == true
                 ? "Dein ausgehender Stream ist gerade an. Lesen ändert daran nichts."
                 : "Dein ausgehender Stream ist aus. Diese Seite startet ihn nicht.")
        } header: {
            Text("Lesen, Ansehen, Senden")
        } footer: {
            Text("Instagram mit Kamera und Mischpult läuft über die Instagram-App. Die Anleitung steht unter Go Live.")
        }
    }

    private func kind(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(text).font(.callout)
        }
        .accessibilityElement(children: .combine)
    }

    private var templates: some View {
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
            Text("Trägt nur Adressen ein. iReplay.tv zeigt HD, Audio und Einzelbilder desselben Livekanals. Geprüft wird der Fortschritt der Listen. Die Wiedergabequalität bleibt offen.")
        }
    }

    // MARK: - One source

    @ViewBuilder private func channelSection(_ index: Int) -> some View {
        let channel = board.channels[index]
        let refusal = board.refusal(index)
        let name = "Quelle \(index + 1)"
        Section {
            TextField("https://…", text: Binding(get: { board.channels[index].address }, set: { value in
                guard value != board.channels[index].address else { return }
                withdrawExport()
                board.setAddress(value, channel: index)
            }), axis: .vertical)
            .lineLimit(1...4)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .font(.callout.monospaced())
            .disabled(channel.isRunning)
            .accessibilityLabel("HTTPS-Adresse \(index + 1)")
            .accessibilityIdentifier("studio.reader.source.\(index)")
            if let refusal, refusal != .empty {
                Text(explain(refusal)).font(.footnote)
            }
            Toggle("\(name) auswählen", isOn: Binding(get: { board.channels[index].isChosen }, set: { value in
                board.setChosen(value, channel: index)
            }))
            .disabled(refusal != nil || channel.isRunning)
            .accessibilityIdentifier("studio.reader.choose.\(index)")
            if channel.phase != .idle { status(channel, index: index) }
            if channel.isRunning {
                Button("\(name) stoppen", role: .destructive) { stop(index) }
                    .accessibilityIdentifier("studio.reader.stop.\(index)")
            } else if channel.isChosen {
                Button(channel.phase == .idle ? "Nur \(name) lesen" : "\(name) erneut lesen") { start([index]) }
                    .disabled(refusal != nil || phase != .active)
                    .accessibilityIdentifier("studio.reader.read.\(index)")
            }
            if !channel.isBlank {
                Button("\(name) zurücksetzen") { reset(index) }
                    .accessibilityIdentifier("studio.reader.reset.\(index)")
            }
        } header: {
            Text(name)
        }
    }

    private func status(_ channel: StudioReadBoard.Channel, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(words(channel.phase)).font(.headline)
            if let base = channel.base {
                Text(verbatim: "Runde 1 · " + describe(base, since: nil)).font(.callout.monospacedDigit())
            }
            if let latest = channel.latest {
                Text(verbatim: (channel.base == nil ? "" : "Runde 2 · ") + describe(latest, since: channel.base))
                    .font(.body.monospacedDigit())
                Text("\(latest.latencyMS) ms · \(latest.captured, style: .time)").font(.caption)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("studio.reader.row.\(index)")
    }

    private func words(_ phase: StudioReadBoard.Phase) -> String {
        switch phase {
        case .idle: "Bereit"
        case .reading(let round): round == 1 ? "Liest …" : "Liest zum zweiten Mal …"
        case .pausing: "Wartet 15 Sekunden auf die zweite Runde"
        case .stopped: "Gestoppt"
        case .finished: "Fertig"
        }
    }

    private func explain(_ refusal: StudioReadBoard.Refusal) -> String {
        switch refusal {
        case .empty: "Noch keine Adresse."
        case .tooLong: "Adresse zu lang. Maximal 2048 Bytes. Bitte zurücksetzen oder ersetzen."
        case .notPublic: "Bitte eine HTTPS-Adresse ohne IP, Port, Parameter oder Fragment eintragen."
        case .sameAs(let other): "Steht schon bei Quelle \(other + 1)."
        }
    }

    // MARK: - Before and during a read

    private var request: some View {
        Section {
            if let notice { Text(notice) }
            Text(board.summary)
                .accessibilityIdentifier("studio.reader.status")
            let targets = board.ready.compactMap { board.source($0)?.url.host }
            if !targets.isEmpty {
                Text(verbatim: "Anfrage geht an · " + targets.joined(separator: ", "))
            }
            Toggle("Nach 15 Sekunden ein zweites Mal lesen", isOn: $comparesTwice)
                .disabled(active)
                .accessibilityIdentifier("studio.reader.watch")
            if !board.isBlank { Button("Alles leeren") { clear() } }
        } header: {
            Text("Auswahl und Datenfluss")
        } footer: {
            Text("Dein iPhone fragt jede ausgewählte Quelle direkt. Jeder Anbieter sieht deine IP-Adresse und den Pfad. Nur über WLAN, ohne Anmeldung, Cookies oder Weiterleitungen, höchstens 256 KiB je Quelle und Runde. Bitte keine Stream-Keys oder privaten Adressen eintragen. Seiteninhalte sind nur Text und lösen nichts aus. Beim Verlassen dieser Ansicht, beim Sperren und beim Wechsel der App wird alles verworfen. Ein Sendestream läuft beim Zurückgehen in Echoelmusic weiter. Wechselt die App in den Hintergrund, endet der Sendestream.")
        }
    }

    private var actionBar: some View {
        let ready = board.ready
        return Group {
            if active {
                Button(role: .destructive) {
                    stopAll()
                } label: {
                    Text("Alle stoppen").frame(maxWidth: .infinity, minHeight: 48)
                }
                .accessibilityIdentifier("studio.reader.stop")
            } else {
                Button {
                    start(ready)
                } label: {
                    Text(ready.isEmpty ? "Erst eine Quelle auswählen" : (ready.count == 1 ? "1 Quelle lesen" : "\(ready.count) Quellen gleichzeitig lesen"))
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .disabled(ready.isEmpty || phase != .active)
                .accessibilityIdentifier("studio.reader.read")
            }
        }
        .buttonStyle(.bordered)
        .padding(.horizontal)
        .padding(.vertical, 4)
        .background(.bar)
    }

    // MARK: - Pages

    @ViewBuilder private var pageSections: some View {
        Section("Seiten lesen") {
            TextField("Text suchen oder Linkziel prüfen", text: $search)
                .autocorrectionDisabled()
                .onChange(of: search) { _, value in
                    if value.count > 96 { search = String(value.prefix(96)) }
                }
            ForEach(pages, id: \.self) { index in
                if let page = extract(index) { pageRow(page, index: index) }
            }
            if let previous, previous != shown, pages.contains(previous) {
                Button("Zurück zu Quelle \(previous + 1)") {
                    selected = previous
                    self.previous = nil
                }
            }
        }
        if let shown, let page = extract(shown) { reading(page, channel: shown) }
        let comparisons = StudioProbe.comparisons(board.channels.compactMap(\.latest))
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

    @ViewBuilder private func pageRow(_ page: StudioWebPage, index: Int) -> some View {
        Button {
            select(index)
        } label: {
            Label("\(index + 1) · \(page.title)", systemImage: index == shown ? "checkmark.circle" : "doc.text")
        }
        .accessibilityAddTraits(index == shown ? .isSelected : [])
        if !search.isEmpty {
            let found = [page.title, page.summary, page.text].contains {
                $0.localizedCaseInsensitiveContains(search)
            }
            Text(found ? "Text gefunden" : "Kein Treffer im Auszug").font(.caption)
        }
    }

    @ViewBuilder private func reading(_ page: StudioWebPage, channel: Int) -> some View {
        Section {
            Text(verbatim: page.summary)
            DisclosureGroup("Lesetext") {
                Text(verbatim: page.text).textSelection(.enabled)
            }
            if !page.prices.isEmpty { Text(verbatim: page.prices.joined(separator: "\n")) }
            if !page.licenses.isEmpty { Text(verbatim: "Lizenzangaben · " + page.licenses.joined(separator: ", ")) }
            if !page.issues.isEmpty { Text(verbatim: page.issues.joined(separator: "\n")) }
        } header: {
            Text("Quelle \(channel + 1) · Auszug")
        } footer: {
            Text("Statische Inhalte. Preise und Lizenzangaben bleiben Hinweise.")
        }
        Section {
            ForEach(pages.filter { $0 != channel }, id: \.self) { target in
                linkRow(from: channel, page: page, to: target)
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

    @ViewBuilder private func linkRow(from channel: Int, page: StudioWebPage, to target: Int) -> some View {
        if let here = board.channels[channel].latest, let there = board.channels[target].latest {
            let linked = page.links.contains { StudioReadSource($0) == there.source }
            Button(linked ? "Link zu Quelle \(target + 1) öffnen" : "Kein Link zu Quelle \(target + 1)") {
                select(target)
            }
            .disabled(!linked)
            if linked && !search.isEmpty {
                Text(here.containsLink(to: there, expecting: search) ? "Link und Zieltext gefunden" : "Zieltext fehlt")
            }
        }
    }

    private var export: some View {
        Section {
            Button("Messprotokoll sichern") { save(details: false) }
                .disabled(active)
                .accessibilityIdentifier("studio.reader.receipt")
            if !pages.isEmpty {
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
        guard index != shown, pages.contains(index) else { return }
        previous = shown
        selected = index
    }

    // MARK: - Actions

    private func fill(_ values: [String]) {
        guard !active else { return }
        clear()
        for (index, value) in values.enumerated() { board.setAddress(value, channel: index) }
        notice = "Adressen eingetragen. Wähle aus, welche gelesen werden."
    }

    /// An export on its way belongs to the results it was made from.
    private func withdrawExport() {
        exportID = UUID()
        exporting = false
        report = nil
        notice = nil
    }

    private func start(_ channels: [Int]) {
        guard phase == .active else { return }
        withdrawExport()
        for channel in channels {
            guard let ticket = board.begin(channel, rounds: comparesTwice ? StudioReadBoard.maximumRounds : 1) else { continue }
            work[channel] = Task { await run(ticket) }
        }
    }

    /// One source's own run. Its failure, its pause and its end touch no other source.
    private func run(_ ticket: StudioReadBoard.Ticket) async {
        do {
            for round in 0..<ticket.rounds {
                if round > 0 {
                    try await Task.sleep(for: .seconds(15))
                    guard board.resume(ticket) else { return }
                }
                let read = try await StudioProbe.read([ticket.source]) { source in
                    try await StudioReaderTransport.fetch(source)
                }
                guard let sample = read.first, board.record(sample, for: ticket) else { return }
            }
        } catch {
            board.abandon(ticket)
            return
        }
        work[ticket.channel] = nil
        if active {
            announce("Quelle \(ticket.channel + 1) fertig.", priority: .queued)
        } else {
            announce(board.summary, priority: .normal)
        }
    }

    private func stop(_ channel: Int) {
        work.removeValue(forKey: channel)?.cancel()
        board.stop(channel)
        announce("Quelle \(channel + 1) gestoppt.", priority: .normal)
    }

    private func stopAll() {
        for channel in board.running {
            work.removeValue(forKey: channel)?.cancel()
            board.stop(channel)
        }
        announce(board.summary, priority: .normal)
    }

    private func reset(_ channel: Int) {
        work.removeValue(forKey: channel)?.cancel()
        withdrawExport()
        board.reset(channel)
        announce("Quelle \(channel + 1) zurückgesetzt.", priority: .normal)
    }

    private func clear() {
        for task in work.values { task.cancel() }
        work = [:]
        withdrawExport()
        board = StudioReadBoard()
        search = ""
        selected = 0
        previous = nil
    }

    private func announce(_ text: String, priority: Announcement.Priority) {
        guard voiceOver, phase == .active else { return }
        Theme.Accessibility.announce(Announcement(text, priority: priority))
    }

    private func save(details: Bool) {
        #if targetEnvironment(simulator)
        let device = "simulator"
        #elseif targetEnvironment(macCatalyst)
        let device = "mac"
        #else
        let device = UIDevice.current.model == "iPhone" && !ProcessInfo.processInfo.isiOSAppOnMac ? "iPhone" : "other"
        #endif
        guard !active, let record = StudioReadReport(channels: board.samples, device: device,
            system: UIDevice.current.systemVersion,
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
            includeExtracts: details), let data = try? record.json() else {
            notice = "Kein vollständiger Messstand zum Sichern."
            return
        }
        exportID = UUID()
        notice = nil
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
