import EchoelCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// A proposal is never applied on import. The one confirmation only changes this open session.
struct PerformanceTuningView: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var tuning = "edo24"
    @State private var frequency = "440"
    @State private var mapping = TuningRequest.Mapping.degrees
    @State private var adaptive = false
    @State private var jam = false
    @State private var imported: TuningFile?
    @State private var choosing = false
    @State private var saving = false
    @State private var output: TuningDocument?
    @State private var filename = ""
    @State private var status: String?
    @State private var document: Int?
    @State private var reading = false

    static func summary(_ value: PerformanceTuning) -> String {
        let file = value.file
        let hz = NumberText.string(file.referenceHz, decimals: 2, unit: "Hz")
        let mode = value.request.map { $0.mapping == .degrees ? "every step" : "12 keys" } ?? "file map"
        let adjusted = value.adaptive ? "adaptive" : "fixed"
        return "\(file.system.name) · MIDI \(file.referenceNote) = \(hz) · \(mode) · \(adjusted)"
    }

    private var draft: PerformanceTuning? {
        if let imported { return try? PerformanceTuning(importing: imported, adaptive: adaptive) }
        guard let hz = MusicalContext.typedConcertPitch(frequency) else { return nil }
        return try? PerformanceTuning(TuningRequest(tuning: tuning, concertPitch: hz, mapping: mapping,
                                                   adaptive: adaptive, jam: jam))
    }

    var body: some View {
        NavigationStack {
            List {
                if let current = engine.performanceTuning {
                    EchoelSection("Playing now") {
                        Text(Self.summary(current))
                        Button("Restore Song Tuning") { engine.usePerformanceTuning(nil); dismiss() }
                    }
                }
                controls
                if let candidate = draft {
                    review(candidate)
                    exchange(candidate)
                } else {
                    NoteText("Enter A4 from 400 to 480 Hz with up to two decimals, or choose another map.")
                }
                if let status { NoteText(status) }
            }
            .disabled(reading)
            .echoelList()
            .navigationTitle("Play & Exchange Tuning")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            guard document == nil else { return }
            document = engine.documentGeneration()
            if let current = engine.performanceTuning { load(current) }
            else {
                let context = store.project.context
                frequency = String((context.concertPitch * 100).rounded() / 100)
                if TuningRequest.systems.contains(context.tuning) { tuning = context.tuning }
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { status = "No tuning opened."; return }
            let hz = MusicalContext.typedConcertPitch(frequency)
            reading = true
            Task {
                defer { reading = false }
                do {
                    let value = try await Task.detached(priority: .userInitiated) {
                        try Self.read(urls, fallback: hz)
                    }.value
                    load(value)
                    status = "Ready to review. Nothing has changed."
                } catch {
                    status = "Check the scale, the optional keyboard map and the reference. Choose at most 128 KiB per file."
                }
            }
        }
        .fileExporter(isPresented: $saving, document: output, contentType: .data, defaultFilename: filename) { result in
            if case .failure = result { status = "The file could not be saved." }
        }
    }

    private var allowsAdaptive: Bool {
        if let imported { return abs(imported.system.periodCents - 1200) < 1e-8 }
        return tuning != "bohlen-pierce"
    }

    private var controls: some View {
        EchoelSection("Proposal", footer: "A plain SCL uses the selected A4. Select SCL and KBM together to keep the keyboard map. ASCL and EchoelAI JSON open individually.") {
            Button("Open SCL, KBM, ASCL or EchoelAI JSON…") { choosing = true }
            if let imported {
                Text(imported.system.name)
                Button("Use a Preset Instead") { self.imported = nil; adaptive = false }
            } else {
                Picker("System", selection: $tuning) {
                    ForEach(TuningRequest.systems, id: \.self) { id in
                        Text(TuningSystem.named(id).name).tag(id)
                    }
                }
                .onChange(of: tuning) { _, value in
                    if value == "bohlen-pierce" { mapping = .degrees; adaptive = false }
                }
                TextField("A4 in Hz", text: $frequency).keyboardType(.decimalPad)
                if tuning != "bohlen-pierce" {
                    Picker("Keyboard", selection: $mapping) {
                        Text("Every step").tag(TuningRequest.Mapping.degrees)
                        Text("12 keys per octave").tag(TuningRequest.Mapping.keys)
                    }
                }
                Toggle("Allow a Jam proposal", isOn: $jam)
                if jam { NoteText("Offer it separately as host in Jam. This switch starts no connections or sensors.") }
            }
            if allowsAdaptive {
                Toggle("Adaptive just intervals", isOn: $adaptive)
                if adaptive { NoteText("New notes follow the lowest held key within 25 cents. Held notes keep their pitch.") }
            }
        }
    }

    private func review(_ value: PerformanceTuning) -> some View {
        let count = (0...127).filter { value.pitch(key: $0) != nil }.count
        return EchoelSection("Review", footer: "Applies to new synth and unsliced sampler notes and their MPE output while this song is open. The pads bypass Keys Follow Scale. Recordings keep MIDI keys. Offline export uses the song tuning.") {
            Text(Self.summary(value))
            Text("\(count) of 128 keys mapped in 4 Hz to 20 kHz")
            Button("Use for This Session") {
                guard document == engine.documentGeneration() else { dismiss(); return }
                engine.usePerformanceTuning(value)
                dismiss()
            }
            .disabled(count == 0)
        }
    }

    private func exchange(_ value: PerformanceTuning) -> some View {
        EchoelSection("Save proposal", footer: "Keep SCL and KBM together. Scala files describe the fixed base pitches. Adaptive playing is a session setting.") {
            Button("Save Scale (.scl)") { save(Data(value.file.scl.utf8), "scl") }
            Button("Save Keyboard Map (.kbm)") { save(Data(value.file.kbm.utf8), "kbm") }
            if let file = value.file.ascl {
                Button("Save Live Tuning (.ascl)") { save(Data(file.utf8), "ascl") }
            }
            if let request = value.request {
                Button("Save Session Proposal (.json)") {
                    if let data = try? JSONEncoder().encode(request) { save(data, "json") }
                }
            }
        }
    }

    private func save(_ bytes: Data, _ ext: String) {
        guard bytes.count <= TuningFile.byteLimit else { status = "This conversion exceeds 128 KiB."; return }
        filename = "Echoel-Tuning." + ext
        output = TuningDocument(bytes)
        saving = true
    }

    private func load(_ value: PerformanceTuning) {
        adaptive = value.adaptive
        jam = value.request?.jam ?? false
        if let request = value.request {
            imported = nil
            tuning = request.tuning
            frequency = String(request.concertPitch)
            mapping = request.mapping
        } else {
            imported = value.file
        }
    }

    private nonisolated static func read(_ urls: [URL], fallback: Double?) throws -> PerformanceTuning {
        guard (1...2).contains(urls.count) else { throw TuningFile.ReadError.size }
        var files: [String: Data] = [:]
        for url in urls {
            let ext = url.pathExtension.lowercased()
            guard url.isFileURL, ["scl", "kbm", "ascl", "json"].contains(ext), files[ext] == nil else {
                throw TuningFile.ReadError.mapping
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: TuningFile.byteLimit + 1) ?? Data()
            guard data.count <= TuningFile.byteLimit else { throw TuningFile.ReadError.size }
            files[ext] = data
        }
        if files.count == 1, let json = files["json"] { return try PerformanceTuning(TuningRequest.read(json)) }
        guard let scale = files["scl"] ?? files["ascl"],
              files.count == 1 || (files["scl"] != nil && files["kbm"] != nil),
              fallback != nil || files["kbm"] != nil || files["ascl"] != nil else {
            throw TuningFile.ReadError.mapping
        }
        let file = try TuningFile(scaleData: scale, keyboardData: files["kbm"], referenceHz: fallback ?? 440)
        return try PerformanceTuning(importing: file)
    }
}

private struct TuningDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.data]
    let bytes: Data
    init(_ bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, data.count <= TuningFile.byteLimit else {
            throw TuningFile.ReadError.size
        }
        bytes = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}
