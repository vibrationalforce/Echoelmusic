import EchoelHost
import Foundation
import SwiftUI

/// The same surface order in Studio and the extension. Everything not on the front shelf
/// stays available, in its original order, behind More Controls.
enum WhirltoolFaceLayout {
    static let front = ["cutoff", "resonance", "filter", "curve", "cycle", "curveDepth", "mix"]
}

struct WhirltoolFace: View {
    let reading: () -> StandardEffectUnit.WhirltoolCutoffReading?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var update = Date.distantPast

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 15)) { context in
            let sample = phase == .background ? nil : reading()
            // Some hosts stop rendering without announcing a transport change. Don't present
            // that host's last frame as an active reading, even if its GUI stays visible.
            let age = context.date.timeIntervalSince(update)
            let live = (0..<0.45).contains(age) ? sample : nil
            let number = live.map { NumberText.string(Double($0.hertz), decimals: 0, unit: "Hz") }
            let spoken = live.map { NumberText.string(Double($0.hertz), decimals: 0, unit: "hertz") }
            VStack(alignment: .leading, spacing: EchoelBrand.Space.xs) {
                Text("Manipool8")
                    .font(EchoelBrand.Font.title)
                    .accessibilityAddTraits(.isHeader)
                Text("Whirltool · Motion Filter")
                    .font(EchoelBrand.Font.caption)
                    .foregroundStyle(EchoelBrand.Color.textSecondary)
                if !reduceMotion {
                    readerArc(hertz: live?.hertz)
                        .frame(height: 76)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
                VStack(alignment: .leading, spacing: EchoelBrand.Space.xs) {
                    Text("Live Filter Cutoff").font(EchoelBrand.Font.caption)
                    Text(number ?? "Waiting for audio").font(EchoelBrand.Font.label.monospacedDigit())
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Live Filter Cutoff")
                .accessibilityValue(spoken ?? "Waiting for audio")
                .accessibilityHint("Shows the applied frequency, including modulation.")
            }
            .foregroundStyle(EchoelBrand.Color.text)
            .padding(EchoelBrand.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: EchoelBrand.Radius.large)
                    .fill(LinearGradient(colors: [
                        Color(red: 0.085, green: 0.125, blue: 0.16),
                        EchoelBrand.Color.surface
                    ], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay {
                RoundedRectangle(cornerRadius: EchoelBrand.Radius.large)
                    .strokeBorder(EchoelBrand.Color.borderStrong, lineWidth: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onChange(of: sample?.generation, initial: true) { _, generation in
                update = generation == nil ? .distantPast : context.date
            }
        }
        .onDisappear { update = .distantPast }
    }

    private func readerArc(hertz: Float?) -> some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height - 4)
            let radius = max(0, min(size.width * 0.46, size.height - 8))
            let start = Double.pi * 1.08, end = Double.pi * 1.92
            var dial = Path()
            dial.addArc(center: center, radius: radius, startAngle: .radians(start),
                        endAngle: .radians(end), clockwise: false)
            context.stroke(dial, with: .color(EchoelBrand.Color.borderStrong), lineWidth: 1)
            func point(_ angle: Double, _ r: CGFloat) -> CGPoint {
                CGPoint(x: center.x + CGFloat(cos(angle)) * r, y: center.y + CGFloat(sin(angle)) * r)
            }
            var marks = Path()
            for index in 0...16 {
                let angle = start + (end - start) * Double(index) / 16
                marks.move(to: point(angle, max(0, radius - (index % 4 == 0 ? 8 : 4))))
                marks.addLine(to: point(angle, radius))
            }
            context.stroke(marks, with: .color(EchoelBrand.Color.textSecondary), lineWidth: 1)
            if let hertz, hertz.isFinite, hertz > 0 {
                let position = min(1, max(0, log(Double(hertz) / 20) / log(1_200)))
                let angle = start + position * (end - start)
                var pointer = Path()
                pointer.move(to: point(angle, radius * 0.28))
                pointer.addLine(to: point(angle, radius * 0.9))
                context.stroke(pointer, with: .color(EchoelBrand.Color.accent),
                               style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        }
    }
}
