import EchoelCore
import EchoelDSP
import EchoelEngine
import SwiftUI

/// A slow, illustrative projection of the two channels, not an FFT. The last active
/// voice reports its smoothed pitch and Character after automation, breath and fingers.
struct ZetaField: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var display = DisplayFlickerPreference()
    let track: TrackID
    let base: Float

    init(track: TrackID, base: Float) {
        self.track = track
        self.base = base
    }

    var body: some View {
        if display.holdsPicture() {
            NoteText("Echoel Zeta · visual preview off")
        } else if reduceMotion || display.lowFlicker {
            drawing(ZetaProjection(morph: base), text: "Static spectrum")
        } else {
            ForegroundTimeline(.animation(minimumInterval: 1.0 / 20)) { date in
                let tone = engine.isRunning ? engine.zetaReading(for: track) : nil
                let level = engine.meterLevel(track)
                let amount = Swift.min(1, Swift.max(level.left, level.right)).squareRoot()
                let projection = ZetaProjection(
                    morph: tone?.morph ?? base, frequency: tone?.frequency,
                    rate: Float(engine.sampleRate ?? 48_000),
                    energy: tone == nil ? 0 : Double(amount), time: date.timeIntervalSinceReferenceDate
                )
                drawing(projection, text: tone.map { NumberText.string(Double($0.frequency), decimals: 1, unit: "Hz") } ?? "Preview")
            }
        }
    }

    private func drawing(_ picture: ZetaProjection, text: String) -> some View {
        VStack(spacing: Theme.Space.xs) {
            HStack {
                Text("Echoel Zeta").font(Theme.Font.label)
                Spacer()
                Text(text).font(Theme.Font.caption).monospacedDigit()
            }
            Canvas { context, size in
                picture.draw(in: &context, size: size)
            }
            .frame(height: 126)
            .background(Theme.Color.background)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.medium))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Echoel Zeta, stereo interference")
        .accessibilityValue(text + ", Character " + ParameterFormat.spoken(Double(picture.morph), unit: .amount))
    }
}

/// Render on the display side only. A fixed horizontal span of two fundamental periods
/// keeps detuning visible as the notes change. Dots show log frequency and pan.
private struct ZetaProjection: Sendable {
    let morph: Float
    var frequency: Float?
    var rate: Float = 48_000
    var energy: Double = 0
    var time: Double = 0

    func draw(in context: inout GraphicsContext, size: CGSize) {
        let w = Double(size.width), h = Double(size.height)
        guard w > 0, h > 0 else { return }
        let samples = 240
        var mid = [Double](repeating: 0, count: samples + 1)
        var side = mid
        for n in 1...ZetaSpectrum.partialCount {
            let ratio = ZetaSpectrum.ratio(partial: n, morph: morph)
            if let frequency, frequency * ratio >= rate * 0.5 { break }
            let pan = Double(ZetaSpectrum.pan(partial: n))
            let x = 6 + (w - 12) * log2(Double(ratio)) / log2(Double(ZetaSpectrum.partialCount))
            let y = h * (0.84 + 0.23 * pan)
            let dot = Path(ellipseIn: CGRect(x: x - 1.75, y: y - 1.75, width: 3.5, height: 3.5))
            context.fill(dot, with: .color(Theme.Color.accent.opacity(0.78)))
            let scale = 1 / Double(n)
            let phase = sin(time * 0.6 + Double(n)) * energy * 0.7
            let step = Double(ratio) * 4 * Double.pi / Double(samples)
            for i in 0...samples {
                let v = scale * sin(Double(i) * step + phase)
                mid[i] += v
                side[i] += v * pan
            }
        }
        for sign in [-1.0, 1.0] {
            var trace = Path()
            for i in 0...samples {
                let dy = tanh((mid[i] + sign * side[i]) * 0.52)
                let point = CGPoint(x: w * Double(i) / Double(samples), y: h * (0.38 + dy * (0.22 + 0.10 * energy)))
                if i == 0 { trace.move(to: point) } else { trace.addLine(to: point) }
            }
            let colour = sign < 0 ? Theme.Color.textSecondary : Theme.Color.accent
            context.stroke(trace, with: .color(colour.opacity(0.82)), lineWidth: 1.5)
        }
    }
}
