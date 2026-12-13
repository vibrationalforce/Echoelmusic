import EchoelCore
import Foundation

/// One bounded stereo loop for local playback outside the project graph. Run on a worker.
/// The only input is a timing choice. Neither the attention target nor a sensor reaches the audio.
public enum ResonanceSound {
    public static let rate = 24_000
    public static func loop(_ pace: EchoelResonance.Pace) -> Data {
        let frames = Int(pace.period) * rate
        var left = [Float](repeating: 0, count: frames)
        var right = left
        for frame in 0..<frames {
            let time = Double(frame) / Double(rate)
            let wave = pace.amplitude(at: time)
            let phase = time * 2 * Double.pi
            // Whole cycles at either loop length. Gentle stereo movement, compatible with mono.
            let low = 0.044 * sin(phase * 147) + 0.022 * sin(phase * 220)
            let high = 0.016 * sin(phase * 330) + 0.009 * sin(phase * 440)
            let level = 0.19 + 0.81 * wave
            let pan = 0.45 * sin(phase / pace.period)
            left[frame] = Float((low + high * (1 - pan)) * level)
            right[frame] = Float((low + high * (1 + pan)) * level)
        }
        return WAVFile.data(left: left, right: right, sampleRate: Double(rate), bitDepth: .sixteen)
    }
}
