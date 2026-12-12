import CoreTransferable
import EchoelCore
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Manual stills only. No changes to the song, audio thread or stage output.
@MainActor
struct FieldFractalLab: View {
    let close: () -> Void
    @Environment(\.scenePhase) private var phase
    @AppStorage("field.fractal.scene.v1") private var legacy = Data()
    @AppStorage("field.fractal.shot.v2") private var saved = Data()
    @State private var shot = FractalShot()
    @State private var loaded = false
    @State private var section = Section.shape
    @State private var focusMissed = false
    @StateObject private var renderer = StillRenderer()
    @State private var reference: Still?
    @State private var showingReference = false

    private enum Section: String, CaseIterable {
        case shape = "Shape", transforms = "Transforms", camera = "Camera", light = "Light", render = "Render"
    }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("Fractal Lab").font(.title2.bold())
                        Spacer()
                        Button(action: close) { Text("Back to Field").frame(minHeight: 48) }
                    }.id("fractal-start")
                    Text("Experimental stills. Settings stay on this device. Your song and stage output are unchanged.")
                        .font(.subheadline)
                    preview
                    editor.disabled(renderer.busy)
                }.padding(16)
            }
            .onChange(of: renderer.still?.id) { _, _ in
                showingReference = false
                reader.scrollTo("fractal-start", anchor: .top)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .safeAreaInset(edge: .bottom) { transport }
        .onAppear {
            guard !loaded else { return }
            shot = .restored(current: saved, previous: legacy)
            loaded = true
        }
        .onChange(of: shot) { _, _ in focusMissed = false }
        .onChange(of: phase) { _, next in
            if next != .active { renderer.cancel() }
        }
        .onDisappear { renderer.cancel() }
    }

    @ViewBuilder private var preview: some View {
        if let latest = renderer.still {
            let frame = showingReference ? (reference ?? latest) : latest
            Image(uiImage: frame.image).resizable().scaledToFit()
                .accessibilityLabel("Rendered \(frame.shot.scene.form.rawValue) fractal, \(frame.width) by \(frame.height)")
            if showingReference {
                Text("A · Pinned still")
            } else if latest.shot != shot.checked {
                Text("Settings changed. Render again to update the image.")
            }
            ViewThatFits(in: .horizontal) {
                HStack { comparison(latest, visible: frame) }
                VStack(alignment: .leading) { comparison(latest, visible: frame) }
            }.disabled(renderer.busy)
        } else {
            Text("Pick a look or edit a shape, then tap Render. Start with one sample for a quick preview.")
        }
    }

    @ViewBuilder private func comparison(_ latest: Still, visible: Still) -> some View {
        Button {
            reference = latest
        } label: { Text(reference == nil ? "Pin A" : "Replace A").frame(minHeight: 48) }
            .disabled(showingReference || reference?.id == latest.id)
            .accessibilityHint("Keep the last render for comparison until you leave the lab.")
        if let reference, reference.id != latest.id {
            Button { showingReference.toggle() } label: {
                Text(showingReference ? "Show B" : "Show A").frame(minHeight: 48)
            }
        }
        ShareLink(item: StillPNG(image: visible.image), preview: SharePreview("Fractal Lab")) {
            Label("Share PNG", systemImage: "square.and.arrow.up").frame(minHeight: 48)
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Starting looks").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92))]) {
                ForEach(FractalShot.Look.allCases, id: \.self) { look in
                    Button { shot = .preset(look) } label: {
                        Text(look.rawValue.capitalized).frame(maxWidth: .infinity, minHeight: 48)
                    }.buttonStyle(.bordered)
                        .accessibilityHint("Replace all settings with this look.")
                }
            }
            Text("Edit").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 124))]) {
                ForEach(Section.allCases, id: \.self) { item in
                    Button { section = item } label: {
                        HStack(spacing: 4) {
                            if item == section { Image(systemName: "checkmark").accessibilityHidden(true) }
                            Text(item.rawValue)
                        }.frame(maxWidth: .infinity, minHeight: 48)
                    }.buttonStyle(.bordered)
                        .accessibilityAddTraits(item == section ? .isSelected : [])
                }
            }
            Divider()
            switch section {
            case .shape: shape
            case .transforms: transforms
            case .camera: camera
            case .light: light
            case .render: quality
            }
            Divider()
            if let latest = renderer.still, latest.shot != shot.checked {
                Button { shot = latest.shot } label: { Text("Restore last render settings").frame(minHeight: 48) }
            }
            Button { shot = FractalShot() } label: { Text("Reset scene").frame(minHeight: 48) }
        }
    }

    private var shape: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Geometry", selection: $shot.scene.form) {
                Text("Mandelbulb").tag(FractalForm.bulb)
                Text("Sponge").tag(FractalForm.sponge)
                Text("Orbit").tag(FractalForm.orbit)
            }.pickerStyle(.menu).frame(minHeight: 48)
            if shot.scene.form == .bulb {
                control("Power", $shot.scene.power, 4...12, 0.25)
            }
            let maximum = shot.scene.form == .bulb ? 10.0 : (shot.scene.form == .orbit ? 8.0 : 6.0)
            control("Detail", integer($shot.scene.detail, ceiling: maximum), 2...maximum, 1)
            control("Colour", $shot.scene.hue, 0...1, 0.01)
        }
    }

    private var transforms: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Each point passes through the enabled steps from top to bottom before it reaches the shape.")
                .font(.subheadline)
            ForEach(shot.order, id: \.self) { op in
                let name = op.rawValue.capitalized
                Toggle(name, isOn: Binding(get: { shot.enabled.contains(op) }, set: { on in
                    if on { shot.enabled.insert(op) } else { shot.enabled.remove(op) }
                })).frame(minHeight: 48)
                HStack(spacing: 16) {
                    icon("arrow.up", "Move \(name) earlier") { shot.move(op, earlier: true) }
                        .disabled(op == shot.order.first)
                    icon("arrow.down", "Move \(name) later") { shot.move(op, earlier: false) }
                        .disabled(op == shot.order.last)
                }
                if shot.enabled.contains(op) {
                    switch op {
                    case .mirror: control("Mirror offset", $shot.mirror, 0...0.85, 0.01)
                    case .roll: control("Roll in degrees", $shot.roll, -180...180, 1)
                    case .twist: control("Twist strength", $shot.twist, -1.5...1.5, 0.01)
                    case .fold: control("Fold size", $shot.fold, 0.2...1.1, 0.01)
                    }
                }
                Divider()
            }
        }
    }

    private var camera: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Lens", selection: $shot.lens) {
                Text("Perspective").tag(FractalShot.Lens.perspective)
                Text("Fisheye").tag(FractalShot.Lens.fisheye)
            }.pickerStyle(.menu).frame(minHeight: 48)
            control("Field of view in degrees", $shot.fieldOfView, 18...98, 1)
            control("Zoom in stops", $shot.scene.zoom, 0...6, 0.125)
            control("Rotation in radians", $shot.scene.yaw, -Double.pi...Double.pi, 0.05)
            control("Elevation in radians", $shot.scene.pitch, -1.35...1.35, 0.05)
            if shot.samples == 1 {
                Button { shot.samples = 4 } label: { Text("Use 4 samples for depth of field").frame(minHeight: 48) }
            } else {
                control("Aperture radius", $shot.aperture, 0...0.25, 0.005)
                if shot.aperture > 0 {
                    control("Focus distance", $shot.focus, 1...7, 0.05)
                    Button { focusMissed = !shot.focusOnCentre() } label: {
                        Text("Focus on centre").frame(minHeight: 48)
                    }
                    if focusMissed {
                        Text("No surface at the centre. Set the distance manually.").font(.subheadline)
                    }
                }
            }
            Button {
                let fresh = FractalShot()
                shot.scene.yaw = fresh.scene.yaw
                shot.scene.pitch = fresh.scene.pitch
                shot.scene.zoom = fresh.scene.zoom
                shot.lens = fresh.lens
                shot.fieldOfView = fresh.fieldOfView
                shot.aperture = fresh.aperture
                shot.focus = fresh.focus
            } label: { Text("Reset camera").frame(minHeight: 48) }
        }
    }

    private var light: some View {
        VStack(alignment: .leading, spacing: 8) {
            control("Exposure in EV", $shot.exposure, -3...3, 0.1)
            control("Rim light", $shot.rim, 0...2, 0.02)
            control("Haze", $shot.haze, 0...1, 0.01)
            control("Ambient occlusion", $shot.occlusion, 0...1, 0.01)
            Toggle("One indirect bounce", isOn: $shot.bounce).frame(minHeight: 48)
        }
    }

    private var quality: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Quality", selection: $shot.samples) {
                Text("Preview · 1 sample").tag(1)
                Text("Fine · 4 samples").tag(4)
                Text("Final · 12 samples").tag(12)
            }.pickerStyle(.menu).frame(minHeight: 48)
            Text("More samples soften edges and enable depth of field. Detailed stills can take a while.")
            if shot.samples > 1 {
                Toggle("Reduce noise", isOn: $shot.denoise).frame(minHeight: 48)
            }
            control("Maximum ray steps", integer($shot.steps), 32...160, 1)
        }
    }

    private var transport: some View {
        VStack(spacing: 4) {
            if renderer.busy {
                ProgressView(value: renderer.progress)
                    .accessibilityLabel("Render progress")
                HStack(spacing: 16) {
                    Button { renderer.paused.toggle() } label: {
                        Text(renderer.paused ? "Resume" : "Pause").frame(minHeight: 48)
                    }.buttonStyle(.bordered)
                    Button(action: renderer.cancel) {
                        Text("Cancel").frame(minHeight: 48)
                    }.buttonStyle(.bordered)
                }
            } else {
                if let status = renderer.status { Text(status).font(.footnote) }
                Button {
                    let settings = shot.checked
                    if let data = try? JSONEncoder().encode(settings) { saved = data }
                    renderer.start(settings)
                } label: {
                    Text("Render · \(shot.stillWidth) × \(shot.stillWidth * 3 / 4)")
                        .frame(maxWidth: .infinity, minHeight: 48)
                }.buttonStyle(.borderedProminent)
            }
        }.padding(.horizontal, 16).padding(.vertical, 6).background(.regularMaterial)
    }

    private func icon(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 48, height: 48).contentShape(Rectangle())
        }.accessibilityLabel(Text(label))
    }

    private func integer(_ binding: Binding<Int>, ceiling: Double = 160) -> Binding<Double> {
        Binding(get: { min(ceiling, Double(binding.wrappedValue)) },
                set: { binding.wrappedValue = Int($0.rounded()) })
    }

    private func control(_ title: String, _ value: Binding<Double>,
                         _ range: ClosedRange<Double>, _ step: Double) -> some View {
        let number = value.wrappedValue.formatted(.number.precision(.fractionLength(0...3)))
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(title) · \(number)").monospacedDigit()
            HStack(spacing: 12) {
                icon("minus", "Decrease \(title)") {
                    value.wrappedValue = max(range.lowerBound, value.wrappedValue - step)
                }.disabled(value.wrappedValue <= range.lowerBound)
                Slider(value: value, in: range) { Text(title) }
                    .accessibilityValue(Text(number)).frame(minHeight: 48)
                icon("plus", "Increase \(title)") {
                    value.wrappedValue = min(range.upperBound, value.wrappedValue + step)
                }.disabled(value.wrappedValue >= range.upperBound)
            }
        }
    }
}

private extension FractalShot {
    var stillWidth: Int { samples == 12 ? 384 : (samples == 4 ? 256 : 160) }
}

private struct Still {
    let id: UUID
    let shot: FractalShot
    let image: UIImage
    var width: Int { shot.stillWidth }
    var height: Int { width * 3 / 4 }
}

private struct StillPNG: Transferable {
    let image: UIImage
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            guard let data = item.image.pngData() else { throw CocoaError(.fileWriteUnknown) }
            return data
        }.suggestedFileName("Fractal-Lab.png")
    }
}

@MainActor
private final class StillRenderer: ObservableObject {
    @Published private(set) var still: Still?
    @Published private(set) var busy = false
    @Published private(set) var progress = 0.0
    @Published private(set) var status: String?
    @Published var paused = false
    private var generation = UUID()
    private var worker: Task<Void, Never>?

    func cancel() {
        guard busy else { return }
        generation = UUID()
        worker?.cancel()
        worker = nil
        paused = false
        busy = false
        status = "Render stopped."
    }

    func start(_ request: FractalShot) {
        cancel()
        let id = UUID()
        generation = id
        progress = 0
        busy = true
        status = nil
        let w = request.stillWidth, h = w * 3 / 4
        worker = Task.detached(priority: .userInitiated) { [weak self] in
            guard var film = FractalFilm(request, width: w, height: h) else {
                await self?.finish(id, request, nil)
                return
            }
            while !film.finished {
                let fraction = Double(film.completedRows) / Double(film.totalRows)
                guard await self?.checkpoint(id, fraction) == true else { return }
                guard film.advance(rows: 4) else { return }
            }
            let bytes = film.rgb8()
            guard await self?.checkpoint(id, 1) == true else { return }
            await self?.finish(id, request, bytes)
        }
    }

    private func checkpoint(_ id: UUID, _ fraction: Double) async -> Bool {
        guard generation == id, !Task.isCancelled else { return false }
        if fraction - progress >= 0.005 || fraction == 1 { progress = fraction }
        while paused && generation == id {
            do { try await Task.sleep(for: .milliseconds(80)) }
            catch { return false }
        }
        return generation == id && !Task.isCancelled
    }

    private func finish(_ id: UUID, _ request: FractalShot, _ bytes: [UInt8]?) {
        guard generation == id else { return }
        worker = nil
        busy = false
        paused = false
        let w = request.stillWidth, h = w * 3 / 4
        guard let bytes, bytes.count == w * h * 3,
              let provider = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 24,
                                  bytesPerRow: w * 3, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            status = "Preview could not be rendered."
            return
        }
        still = Still(id: id, shot: request, image: UIImage(cgImage: image))
        status = "Last render · \(w) × \(h)"
    }
}
