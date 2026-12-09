import Foundation

/// Uniform partitioned convolution for offline inserts. Each transform consumes one 256-frame
/// block and produces the next. A mono IR filters each stereo channel independently.
public final class ImpulseConvolution {
    public static let latencyFrames = 256
    private let left, right: Channel

    public init?(response: SampleBuffer, outputRate: Double) {
        guard response.frameCount > 0, response.frameCount <= 192_000,
              (1_000...768_000).contains(response.sampleRate),
              Double(response.frameCount) <= response.sampleRate,
              outputRate.isFinite, (8_000...768_000).contains(outputRate) else { return nil }
        let channels = response.channelCount
        let source = response.copyFrames()
        let count = max(1, Int((Double(response.frameCount) * outputRate / response.sampleRate).rounded()))
        // Convert IR coefficients rather than waveform amplitudes. The unit's DC gain is the
        // sum of its taps. A windowed sinc places each tap in time with preserved weight.
        func coefficients(_ channel: Int) -> [Float] {
            let input = stride(from: channel, to: source.count, by: channels).map { source[$0] }
            guard response.sampleRate != outputRate else { return input }
            var result = [Float](repeating: 0, count: count)
            let ratio = outputRate / response.sampleRate
            let bandwidth = min(1, 1 / ratio)
            let radius = 12 / bandwidth
            for (index, coefficient) in input.enumerated() where coefficient != 0 {
                let position = Double(index) * ratio
                let first = max(0, Int(ceil(position - radius)))
                let last = min(count - 1, Int(floor(position + radius)))
                guard first <= last else { continue }
                var total = 0.0
                func weight(_ at: Int) -> Double {
                    let x = (Double(at) - position) * bandwidth
                    let sinc = abs(x) < 1e-12 ? 1 : sin(.pi * x) / (.pi * x)
                    return sinc * (0.5 + 0.5 * cos(.pi * x / 12))
                }
                for at in first...last { total += weight(at) }
                if abs(total) > 1e-12 {
                    for at in first...last { result[at] += coefficient * Float(weight(at) / total) }
                }
            }
            return result
        }
        let first = coefficients(0)
        left = Channel(first)
        right = Channel(channels == 1 ? first : coefficients(1))
    }

    public func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        self.left.process(frames, left)
        self.right.process(frames, right)
    }

    private final class Channel {
        static let block = ImpulseConvolution.latencyFrames
        static let size = 2 * block
        static let bins = block + 1
        let fft = FFT(size: size)
        let parts: Int
        var filterR, filterI, historyR, historyI: [Float]
        var real = [Float](repeating: 0, count: size)
        var imag = [Float](repeating: 0, count: size)
        var input = [Float](repeating: 0, count: block)
        var output = [Float](repeating: 0, count: block)
        var overlap = [Float](repeating: 0, count: block)
        var position = 0, head = 0
        var active: [Bool]

        init(_ taps: [Float]) {
            let block = Self.block, bins = Self.bins
            parts = (taps.count + block - 1) / block
            active = [Bool](repeating: false, count: parts)
            filterR = [Float](repeating: 0, count: bins * parts)
            filterI = [Float](repeating: 0, count: bins * parts)
            historyR = [Float](repeating: 0, count: bins * parts)
            historyI = [Float](repeating: 0, count: bins * parts)
            for part in 0..<parts {
                for j in real.indices {
                    let t = part * block + j
                    real[j] = j < block && t < taps.count ? taps[t] : 0
                    imag[j] = 0
                }
                fft.transform(real: &real, imaginary: &imag)
                for k in 0..<bins {
                    filterR[part*bins+k] = real[k]
                    filterI[part*bins+k] = imag[k]
                }
            }
        }

        func process(_ count: Int, _ io: UnsafeMutablePointer<Float>) {
            for frame in 0..<count {
                input[position] = io[frame]
                io[frame] = output[position]
                position += 1
                if position == Self.block { transformBlock(); position = 0 }
            }
        }

        func transformBlock() {
            let block = Self.block, size = Self.size, bins = Self.bins
            for i in 0..<size { real[i] = i < block ? input[i] : 0; imag[i] = 0 }
            active[head] = input.contains { $0 != 0 }
            if !active.contains(true) {
                for i in 0..<block { output[i] = overlap[i]; overlap[i] = 0 }
                head = (head + 1) % parts
                return
            }
            if active[head] { fft.transform(real: &real, imaginary: &imag) }
            for k in 0..<bins {
                historyR[head*bins+k] = real[k]
                historyI[head*bins+k] = imag[k]
                real[k] = 0
                imag[k] = 0
            }
            var slot = head
            for part in 0..<parts {
                let previous = slot
                slot = slot == 0 ? parts-1 : slot-1
                if !active[previous] { continue }
                let x = previous * bins, h = part * bins
                for k in 0..<bins {
                    real[k] += historyR[x+k] * filterR[h+k] - historyI[x+k] * filterI[h+k]
                    // Conjugate Y for the inverse transform using the forward FFT.
                    imag[k] -= historyR[x+k] * filterI[h+k] + historyI[x+k] * filterR[h+k]
                }
            }
            for k in 1..<block { real[size-k] = real[k]; imag[size-k] = -imag[k] }
            fft.transform(real: &real, imaginary: &imag)
            let scale = 1 / Float(size)
            for i in 0..<block {
                output[i] = real[i]*scale + overlap[i]
                overlap[i] = real[i+block]*scale
            }
            head = (head + 1) % parts
        }
    }
}
