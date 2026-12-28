import EchoelCore
import Foundation
import SwiftUI

/// The video export's choices (wave W7, C6), in the one sheet slot: the frame (9:16, 16:9, 1:1,
/// 4:5), fill or fit, the Field over the picture (W15), H.264 or HEVC, the whole song or a short
/// stretch of whole bars from the bar the playhead stands in, and the loudness the mix is brought to
/// (CUT; −14 LUFS unless chosen otherwise). The song itself never changes; the export is one new
/// MP4 for the share sheet.
struct VideoExportView: View {
    /// The Field Layer's blend and opacity: kept on this device, never in the song (no format
    /// field), so the next export starts where this one was set.
    nonisolated static let fieldBlendKey = "video.fieldLayer.blend"
    nonisolated static let fieldOpacityKey = "video.fieldLayer.opacity"

    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    @Environment(StudioRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var options = VideoExport.Options()
    /// Seconds a short export is about; nil exports the whole song.
    @State private var shortSeconds: Double?
    @State private var startBar = 1
    /// Why the last Export did not finish, until the next one starts.
    @State private var failure: String?
    @AppStorage(VideoExportView.fieldBlendKey) private var fieldBlend = FieldLayer.Blend.off
    /// Percent, 0 … 100.
    @AppStorage(VideoExportView.fieldOpacityKey) private var fieldOpacity = FieldLayer().opacityPercent
    @AppStorage(SongMenu.zipExportsKey) private var zipExports = false

    var body: some View {
        NavigationStack {
            Form {
                exportStatus
                EchoelSection("Frame") {
                    EchoelSegments("Frame", selection: $options.shape, options: shapeOptions)
                    if options.shape == .spherical {
                        NoteText("Use stitched 2:1 equirectangular footage. The 360° movie opens in a spherical player.")
                    } else {
                        EchoelSegments("Picture", selection: $options.fit, options: [
                            SegmentOption(VideoExportPlan.Fit.fill, "Fill"),
                            SegmentOption(VideoExportPlan.Fit.fit, "Fit"),
                        ])
                        NoteText("Fill crops the picture to the frame in the export only; Fit shows all of it on black.")
                    }
                }
                fieldSection
                EchoelSection("Length") {
                    Picker("Length", selection: $shortSeconds) {
                        Text("Whole Song").tag(Double?.none)
                        ForEach(VideoExportPlan.shortFormSeconds, id: \.self) { seconds in
                            Text("About " + NumberText.string(seconds, decimals: 0, unit: "s")).tag(Double?.some(seconds))
                        }
                    }
                    if let range = shortRange {
                        let seconds = VideoExportPlan.seconds(of: range, in: store.project)
                        NoteText(rangeText(range, seconds: seconds.to - seconds.from))
                    }
                }
                EchoelSection("Motion Graphics") {
                    Button("Share Motion Plan (JSON)") { exportMotionPlan() }
                        .disabled(documents.isExporting)
                    NoteText("Share cut timing, media IDs and captions with a desktop editor. Video files and sensor readings stay out of the plan.")
                }
                EchoelSection("Encoding") {
                    EchoelSegments("Codec", selection: $options.codec, options: [
                        SegmentOption(VideoExportPlan.Codec.h264, "H.264"),
                        SegmentOption(VideoExportPlan.Codec.hevc, "HEVC"),
                    ])
                    Picker("Loudness", selection: $options.loudness) {
                        ForEach(ExportLoudness.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    NoteText("Brings the mix to the chosen loudness with its peaks at or under −1 dBTP: −14 LUFS for social and streaming platforms, −16 LUFS for podcasts, −23 LUFS for broadcast. Off keeps the mix as it plays.")
                }
            }
            .echoelList()
            // Field Opacity is typed on Echoel's number pad, docked here.
            .numberPadHost()
            .navigationTitle("Export Video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(documents.isExporting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export") { export() }.disabled(documents.isExporting)
                }
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(documents.isExporting)
        .onAppear {
            // The bar the playhead stands in: read once, never observed.
            startBar = Int(clamping: store.project.meterMap.bar(at: Swift.max(0, engine.playheadTick(in: store.project)))) + 1
        }
    }

    /// What the export is doing, or why it did not finish — first in the sheet, under the Export
    /// button that started it. The failure stood only on the strip under the sheet, where nobody
    /// saw it (W18, M7); VoiceOver hears it from the strip, so it is shown here, not said twice.
    @ViewBuilder private var exportStatus: some View {
        if documents.isExporting {
            EchoelSection { NoteText(documents.exportProgress ?? "Exporting the song…") }
        } else if let failure {
            EchoelSection { NoteText(failure, tone: .problem) }
        }
    }

    /// The frames and the blends by name, for their rows of cells.
    private var shapeOptions: [SegmentOption<VideoExportPlan.Shape>] {
        VideoExportPlan.Shape.allCases.map { (shape: VideoExportPlan.Shape) -> SegmentOption<VideoExportPlan.Shape> in
            SegmentOption(shape, shape.title)
        }
    }

    private var blendOptions: [SegmentOption<FieldLayer.Blend>] {
        FieldLayer.Blend.allCases.map { (blend: FieldLayer.Blend) -> SegmentOption<FieldLayer.Blend> in
            SegmentOption(blend, blend.title)
        }
    }

    /// The Field over the picture (W15): Off, or Screen, Add or Normal at an opacity. Without Metal
    /// the choice is held at Off and says why.
    private var fieldSection: some View {
        EchoelSection("Field") {
            EchoelSegments("Field Layer", selection: $fieldBlend, options: blendOptions)
                .disabled(!MetalField.isAvailable)
            if !MetalField.isAvailable {
                NoteText("The Field layer needs Metal graphics, which this device does not have.")
            } else {
                if fieldBlend != .off {
                    SettingField(title: "Field Opacity", value: fieldOpacity, range: 0...100, unit: "%",
                                 standard: FieldLayer().opacityPercent, spokenUnit: "percent") { fieldOpacity = $0 }
                }
                NoteText("The Field follows the song's beat, key and mix, with the looks the Field window shows, and the video window shows it as the export will draw it. Body readings are live and not part of the song, so the export leaves them out: two exports of a song with the same looks chosen look the same.")
            }
        }
    }

    /// The layer as chosen, as the video window shows it.
    private var fieldLayer: FieldLayer { FieldLayer.stored(blend: fieldBlend, percent: fieldOpacity) }

    private var shortRange: ClosedRange<Tick>? {
        shortSeconds.flatMap { VideoExportPlan.shortRange(in: store.project, startBar: startBar, seconds: $0) }
    }

    private func rangeText(_ range: ClosedRange<Tick>, seconds: Double) -> String {
        let meter = store.project.meterMap
        let bars = meter.bar(at: range.upperBound) - meter.bar(at: range.lowerBound)
        return "Bars \(startBar) to \(startBar + Int(bars) - 1), \(NumberText.string(seconds, decimals: 1, unit: "s"))."
    }

    /// Read-only, opt-in JSON share. The song is unchanged and no external process executes.
    private func exportMotionPlan() {
        failure = nil
        do {
            let manifest = try MotionExportPlan.make(in: store.project, shape: options.shape, range: shortRange)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("echoelmusic-motion-\(UUID().uuidString)")
                .appendingPathExtension("json")
            try encoder.encode(manifest).write(to: destination, options: .atomic)
            router.share(destination)
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }

    private func export() {
        var chosen = options
        chosen.range = shortRange
        chosen.fieldLayer = fieldLayer
        failure = nil
        Task {
            if let url = await documents.exportVideo(plugins: engine.plugins, options: chosen) {
                if let shareURL = await documents.shareExport(url, asZIP: zipExports) {
                    router.share(shareURL)
                    dismiss()
                } else {
                    failure = documents.lastError
                }
            } else {
                // What this export left on its way out: a failure writes its message there.
                failure = documents.lastError
            }
        }
    }
}
