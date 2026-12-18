import Foundation

/// One physical output and one microphone position. The curve has a zero median in dB.
/// Neither its level nor the alignment of the recording is an SPL or distance measurement.
public struct RoomResponse: Sendable {
    public let frequencies: [Double]
    public let levelsDB: [Double]
    public let snrDB: Double
    public var calibrated: Bool { !microphoneDB.isEmpty }
    fileprivate let microphoneDB: [Double]
    fileprivate let sampleRate: Double
}

public struct RoomCut: Sendable, Equatable {
    public let hz: Double
    public let gainDB: Double
    public let q: Double

    public init(hz: Double, gainDB: Double, q: Double) {
        self.hz = hz
        self.gainDB = gainDB
        self.q = q
    }
}

/// Offline only. Prepare the probe before playback and analyse after the recording has stopped.
/// Device gain and the acoustic level of a digital signal are unknown to this processor.
public enum RoomMeasurement {
    private enum Failure: LocalizedError {
        case format, overload, quiet, unrelated, calibration

        var errorDescription: String? {
            switch self {
            case .format: "Record the whole sweep at a supported sample rate (32–192 kHz)."
            case .overload: "Invalid or clipped recording. Reduce input gain and repeat."
            case .quiet: "Too little signal above the room noise. Check the input and quiet the room."
            case .unrelated: "No clear sweep detected. Check the selected speaker and microphone."
            case .calibration: "Use a mic response file with ascending Hz and dB columns covering 40–1280 Hz."
            }
        }
    }

    private static let frequencies: [Double] = (0...60).map { 40 * exp2(Double($0) / 12) }

    /// Three seconds, 30–1500 Hz, with 250 ms of silence on either side. Peak below −36 dBFS.
    public static func sweep(sampleRate: Double) -> [Float] {
        guard (32_000...192_000).contains(sampleRate) else { return [] }
        let scale: Double = 3 / Foundation.log(50.0)
        var samples = [Float](repeating: 0, count: Int(3.5 * sampleRate))
        for index in samples.indices {
            let time = Double(index) / sampleRate - 0.25
            guard time > 0, time < 3 else { continue }
            let fade = Swift.min(1, Swift.min(time, 3 - time) / 0.04)
            let phase = 2 * Double.pi * 30 * scale * expm1(time / scale)
            samples[index] = Float(0.015 * sin(phase) * (0.5 - 0.5 * cos(Double.pi * fade)))
        }
        return samples
    }

    /// The capture starts 0–500 ms before the probe arrives. Only the first 4.25 s are used.
    /// The ratio of spectral magnitudes is insensitive to the arrival offset. A matched filter
    /// checks for the probe separately, so a loud unrelated recording cannot pass on RMS alone.
    public static func analyze(_ samples: [Float], sampleRate: Double, calibration: String?) throws -> RoomResponse {
        guard (32_000...192_000).contains(sampleRate),
              samples.count >= Int(4.25 * sampleRate), samples.count <= Int(8 * sampleRate) else {
            throw Failure.format
        }
        let microphone = try calibration.map(microphoneResponse) ?? []
        let capture = samples.prefix(Int(4.25 * sampleRate))
        guard capture.allSatisfy({ $0.isFinite && abs($0) < 0.99 }) else { throw Failure.overload }
        let quiet = capture.prefix(Int(0.18 * sampleRate))
        let noise = energy(quiet) / Double(quiet.count)
        let signal = energy(capture) / Double(capture.count)
        let snr = 10 * log10(Swift.max(signal - noise, 1e-14) / Swift.max(noise, 1e-14))
        guard signal > 1e-10, snr >= 18 else { throw Failure.quiet }

        // Bound FFT cost even at 192 kHz. Both paths use the same fourth-order low-pass.
        let step = Int(ceil(sampleRate / 7_500))
        let reducedRate = sampleRate / Double(step)
        let fft = FFT(size: 32_768)
        var reference = reduced(sweep(sampleRate: sampleRate)[...], rate: sampleRate, step: step, size: fft.size)
        var measured = reduced(capture, rate: sampleRate, step: step, size: fft.size)
        let norm = sqrt(energy(reference[...]) * energy(measured[...]))
        var refImaginary = [Float](repeating: 0, count: fft.size)
        var micImaginary = [Float](repeating: 0, count: fft.size)
        fft.transform(real: &reference, imaginary: &refImaginary)
        fft.transform(real: &measured, imaginary: &micImaginary)

        // About 1/12 octave per band. Median bin ratios reduce sensitivity to narrow interference.
        let binsPerHertz = Double(fft.size) / reducedRate
        let halfBand: Double = exp2(1.0 / 24)
        var levels: [Double] = []
        for (index, frequency) in frequencies.enumerated() {
            let lower = Int(ceil(frequency * binsPerHertz / halfBand))
            let upper = Int(ceil(frequency * binsPerHertz * halfBand))
            var ratios: [Double] = []
            for bin in lower..<upper {
                let x = reference[bin] * reference[bin] + refImaginary[bin] * refImaginary[bin]
                let y = measured[bin] * measured[bin] + micImaginary[bin] * micImaginary[bin]
                ratios.append(Double(Swift.max(y, 1e-20)) / Double(Swift.max(x, 1e-20)))
            }
            let median = ratios.sorted()[ratios.count / 2]
            levels.append(10 * log10(median) - (microphone.isEmpty ? 0 : microphone[index]))
        }

        // Reuse the forward FFT on the conjugate of Y·conj(X). Positive delays through 600 ms
        // fit the zero padding, including a speaker's propagation and filter group delay.
        for bin in measured.indices {
            let a = measured[bin], b = micImaginary[bin]
            measured[bin] = a * reference[bin] + b * refImaginary[bin]
            micImaginary[bin] = a * refImaginary[bin] - b * reference[bin]
        }
        fft.transform(real: &measured, imaginary: &micImaginary)
        let peak = measured.prefix(Int(0.6 * reducedRate)).reduce(Float.zero) { Swift.max($0, abs($1)) }
        guard norm > 0, Double(peak) / (Double(fft.size) * norm) >= 0.2 else { throw Failure.unrelated }

        let center = levels.sorted()[levels.count / 2]
        return RoomResponse(frequencies: frequencies, levelsDB: levels.map { $0 - center },
                            snrDB: snr, microphoneDB: microphone, sampleRate: sampleRate)
    }

    /// Supply positions for ONE output. Both shoulders of a peak must fall away at every
    /// position. Never boost a null or infer bass management from a subwoofer's roll-off.
    public static func corrections(_ responses: [RoomResponse]) -> [RoomCut] {
        guard let first = responses.first, responses.allSatisfy({
            $0.sampleRate == first.sampleRate && $0.microphoneDB == first.microphoneDB
        }) else { return [] }
        let ceiling = first.calibrated ? 500.0 : 300.0
        let repeated = responses.dropFirst().contains { $0.levelsDB != first.levelsDB }
        let limit = first.calibrated && repeated ? 6.0 : 3.0
        let maxima = responses.map { $0.levelsDB.max() ?? 0 }
        var prominence = [Double](repeating: 0, count: frequencies.count)
        for i in 7..<(frequencies.count - 7) where (63...ceiling).contains(frequencies[i]) {
            var common = Double.infinity
            for (position, response) in responses.enumerated() {
                let db = response.levelsDB
                let low = (db[i - 7] + db[i - 6] + db[i - 5]) / 3
                let high = (db[i + 5] + db[i + 6] + db[i + 7]) / 3
                let shoulder = Swift.max(low, high, 0, maxima[position] - 15)
                common = Swift.min(common, db[i] - shoulder)
            }
            prominence[i] = common
        }

        var cuts: [RoomCut] = []
        for _ in 0..<3 {
            guard let index = prominence.indices.max(by: { prominence[$0] < prominence[$1] }),
                  prominence[index] >= 3 else { break }
            let depth = Swift.min(limit, 0.65 * prominence[index])
            cuts.append(RoomCut(hz: frequencies[index], gainDB: -depth, q: 4))
            for i in prominence.indices where abs(i - index) < 6 { prominence[i] = 0 }
        }
        return cuts
    }

    private static func energy(_ samples: ArraySlice<Float>) -> Double {
        samples.reduce(0.0) { $0 + Double($1) * Double($1) }
    }

    private static func reduced(_ samples: ArraySlice<Float>, rate: Double, step: Int, size: Int) -> [Float] {
        var a = ZDFStage(), b = ZDFStage()
        let coefficients = ZDFStage.Coefficients(g: ZDFStage.g(1_800, sampleRate: rate), k: ZDFStage.butterworth)
        var result = [Float](repeating: 0, count: size)
        for (index, sample) in samples.enumerated() {
            let first = a.process(sample, coefficients: coefficients, k: ZDFStage.butterworth).low
            let second = b.process(first, coefficients: coefficients, k: ZDFStage.butterworth).low
            if index % step == 0 { result[index / step] = second }
        }
        return result
    }

    /// REW-style microphone RESPONSE, not inverse EQ. Ignore comments, sensitivity metadata
    /// and optional phase. Never extrapolate, assume an unknown sign or claim absolute SPL.
    public static func validateCalibration(_ text: String) throws { _ = try microphoneResponse(text) }

    private static func microphoneResponse(_ text: String) throws -> [Double] {
        guard text.utf8.count <= 1_048_576 else { throw Failure.calibration }
        var points: [(hz: Double, db: Double)] = []
        for line in text.split(whereSeparator: { $0.isNewline }) {
            let row = line.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
            guard let start = row.first, !"*#;\"".contains(start) else { continue }
            let columns = row.split(whereSeparator: { $0.isWhitespace || $0 == "," })
            guard (2...3).contains(columns.count),
                  let hz = Double(columns[0]), hz > (points.last?.hz ?? 0) * 1.00000001, hz <= 200_000,
                  let db = Double(columns[1]), abs(db) <= 40,
                  columns.count == 2 || Double(columns[2])?.isFinite == true else { throw Failure.calibration }
            points.append((hz, db))
        }
        guard let first = points.first, let last = points.last, first.hz <= 40, last.hz >= 1_280 else {
            throw Failure.calibration
        }
        var upper = 1
        return frequencies.map { frequency in
            while points[upper].hz < frequency { upper += 1 }
            let a = points[upper - 1], b = points[upper]
            let t = (log(frequency) - log(a.hz)) / (log(b.hz) - log(a.hz))
            return a.db + t * (b.db - a.db)
        }
    }
}

extension RoomMeasurement {
    /// Compare a new acoustic pass through the proposed filters with the same mic at the
    /// last dry position. Reject worse absolute error at any proposed centre and broad
    /// changes indicating a moved mic or different routing. These are engineering limits.
    public static func acceptsVerification(before: RoomResponse, after: RoomResponse, cuts: [RoomCut]) -> Bool {
        guard !cuts.isEmpty, before.microphoneDB == after.microphoneDB,
              before.sampleRate == after.sampleRate, before.frequencies == after.frequencies else { return false }
        let shifts = zip(before.levelsDB, after.levelsDB).map { abs($0 - $1) }.sorted()
        guard shifts[shifts.count / 2] < 2 else { return false }
        return cuts.allSatisfy { cut in
            guard let index = before.frequencies.firstIndex(of: cut.hz) else { return false }
            return abs(before.levelsDB[index]) - abs(after.levelsDB[index]) >= 1
        }
    }
}
