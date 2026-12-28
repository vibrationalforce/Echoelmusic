import EchoelCore
import Foundation
import SwiftUI
import UIKit

/// Experimental manual still preview inside Field. No change to the live Field,
/// project format, audio thread or stage output until GPU and flash gates pass.
@MainActor
struct FieldFractalLab: View {
    let close: () -> Void
    @AppStorage("field.fractal.scene.v1") private var saved = Data()
    @State private var scene = FractalScene()
    @State private var picture: UIImage?
    @State private var worker: Task<[UInt8]?, Never>?
    @State private var delivery: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var status = "Choose a scene and render a still preview."
    private let width = 256, height = 192

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Fractal Lab").font(.title2.bold())
                    Spacer()
                    Button("Back to Field", action: close).frame(minHeight: 44)
                }
                Text("Experimental still renderer. Changes are local to this device; no audio or live stage output is modified.")
                    .font(.subheadline)
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFit()
                        .accessibilityLabel("Rendered 3D fractal still preview")
                }
                Picker("Geometry", selection: $scene.form) {
                    Text("Mandelbulb").tag(FractalForm.bulb)
                    Text("Sponge").tag(FractalForm.sponge)
                    Text("Orbit").tag(FractalForm.orbit)
                }.pickerStyle(.menu).frame(minHeight: 44)
                control("Zoom (log2)", value: $scene.zoom, range: 0...6, step: 0.125)
                control("Rotation", value: $scene.yaw, range: -Double.pi...Double.pi, step: 0.05)
                control("Elevation", value: $scene.pitch, range: -1.35...1.35, step: 0.05)
                control("Colour", value: $scene.hue, range: 0...1, step: 0.02)
                if scene.form == .bulb { control("Power", value: $scene.power, range: 4...12, step: 0.25) }
                Stepper("Detail: \(scene.detail)", value: $scene.detail, in: 2...10).frame(minHeight: 44)
                Button("Render still preview", action: render)
                    .buttonStyle(.borderedProminent).frame(minHeight: 44)
                if worker != nil { Button("Cancel render", action: cancel).frame(minHeight: 44) }
                Button("Reset scene") { cancel(); scene = FractalScene() }.frame(minHeight: 44)
                Text(status).font(.subheadline).accessibilityLabel(status)
            }.padding(16)
        }
        .background(Color(uiColor: .systemBackground))
        .onAppear {
            if let value = try? JSONDecoder().decode(FractalScene.self, from: saved) { scene = value.clamped }
        }
        .onDisappear { cancel() }
    }

    private func control(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Stepper(value: value, in: range, step: step) {
                Text("\(title): \(value.wrappedValue, specifier: "%.3f")")
            }.frame(minHeight: 44)
            Slider(value: value, in: range) { Text(title) }
                .accessibilityValue(String(format: "%.3f", value.wrappedValue))
                .frame(minHeight: 44)
        }
    }

    private func cancel() {
        generation = UUID()
        worker?.cancel(); delivery?.cancel()
        worker = nil; delivery = nil
        status = "Render stopped."
    }

    private func render() {
        cancel()
        let token = generation, request = scene.clamped, w = width, h = height
        scene = request
        if let data = try? JSONEncoder().encode(request) { saved = data }
        status = "Rendering a still…"
        let next = Task.detached(priority: .userInitiated) {
            FractalRenderer.Prepared(request).rgb8(width: w, height: h)
        }
        worker = next
        delivery = Task { @MainActor in
            let result = await next.value
            guard !Task.isCancelled, generation == token else { return }
            worker = nil
            delivery = nil
            guard let result, let provider = CGDataProvider(data: Data(result) as CFData),
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 24,
                    bytesPerRow: w*3, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
                status = "Preview could not be rendered."; return
            }
            picture = UIImage(cgImage: image)
            status = "Still rendered: \(w) × \(h)."
        }
    }
}
