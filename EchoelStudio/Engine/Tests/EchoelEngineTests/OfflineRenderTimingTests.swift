import Dispatch
import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation
import XCTest

final class OfflineRenderTimingTests: XCTestCase {
    func testBuiltInSongRendersFiniteSamplesAtEveryOutputFormat() throws {
        let (song, samples) = try makeSong()
        let plan = PlaybackPlan(compiling: song)
        var slots = SlotAssigner(capacity: Track.limit(for: .instrument))
        slots.update(for: song)

        for rate in [44_100, 48_000, 96_000] {
            for channels in [2, 64] {
                let snapshot = EngineSnapshot(plan: plan, project: song, slots: slots.slots,
                                              sampleRate: Double(rate), generation: 1, samples: samples,
                                              outputChannels: channels)
                for frames in [64, 128, 256, 1_024, 4_096] {
                    measureSong(snapshot, rate: rate, frames: frames, channels: channels)
                }
            }
        }
    }

    /// One repeating bar. The sampler uses the last output pair, which folds into the master in stereo.
    private func makeSong() throws -> (Project, [MediaID: SampleBuffer]) {
        var song = Project()
        try Command.setTempo(bpm: 120).apply(to: &song)
        let beat = MusicalTime.ticksPerQuarter
        let tone = (0..<2_400).map { (index: Int) -> Float in
            Float(sin(Double(index) * 2 * .pi / 120)) * 0.25
        }
        let sample = try XCTUnwrap(SampleBuffer(samples: tone, sampleRate: 48_000))
        let media = MediaFile(name: "Tone", path: "Media/tone.wav", frameCount: tone.count, sampleRate: 48_000)
        try Command.addMedia(media).apply(to: &song)
        let parts: [(InstrumentDevice, [Int])] = [
            (.synth, [48, 55, 51, 53]), (.drums, [36, 38, 36, 38]), (.sampler, [60, 67, 63, 65])
        ]
        for (device, pitches) in parts {
            let track = TrackID(), clip = ClipID()
            try Command.addTrack(id: track, name: device.title, kind: .instrument, index: nil).apply(to: &song)
            try Command.setInstrumentDevice(track, device).apply(to: &song)
            if device == .sampler {
                try Command.setInstrumentSample(track, media.id).apply(to: &song)
                try Command.setOutput(track, channel: 62).apply(to: &song)
            }
            try Command.createClip(track: track, id: clip, name: device.title, length: 4 * beat).apply(to: &song)
            let notes = pitches.enumerated().map { index, pitch in
                Note(pitch: pitch, start: Tick(index) * beat, length: beat)
            }
            try Command.addNotes(clip, notes).apply(to: &song)
            try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &song)
        }
        return (song, [media.id: sample])
    }

    private func measureSong(_ snapshot: EngineSnapshot, rate: Int, frames: Int, channels: Int) {
        // The offline core leaves its output guard off, so it cannot hide a nonfinite sample.
        let core = EngineCore(sampleRate: Double(rate))
        core.publish(snapshot)
        core.setLoop(0..<(4 * MusicalTime.ticksPerQuarter))
        core.play()

        let count = frames * channels
        let samples = UnsafeMutablePointer<Float>.allocate(capacity: count)
        samples.initialize(repeating: .nan, count: count)
        let planes = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: channels)
        for channel in 0..<channels {
            (planes + channel).initialize(to: samples + channel * frames)
        }
        defer {
            planes.deinitialize(count: channels)
            planes.deallocate()
            samples.deinitialize(count: count)
            samples.deallocate()
        }

        // Include the first downbeat and snapshot adoption. Time only the render call.
        let format = "rate_hz=\(rate) frames=\(frames) channels=\(channels)"
        // Bound the work on Debug runners: a 4,096-frame block has 64 times as many samples as a 64-frame block.
        let blockCount = frames <= 256 ? 100 : 32
        var times = [UInt64](repeating: 0, count: blockCount)
        for block in times.indices {
            samples.update(repeating: .nan, count: count)
            let start = DispatchTime.now().uptimeNanoseconds
            if channels == 2 {
                core.render(frameCount: frames, left: planes[0], right: planes[1])
            } else {
                core.render(frameCount: frames, channels: planes, channelCount: channels)
            }
            times[block] = DispatchTime.now().uptimeNanoseconds - start
            for index in 0..<count where !samples[index].isFinite {
                XCTFail("\(format) block=\(block + 1) channel=\(index / frames + 1) frame=\(index % frames): nonfinite sample")
                return
            }
        }

        // Linearly interpolate between adjacent order statistics. Overruns use one-based block numbers.
        let sorted = times.sorted()
        func percentile(_ fraction: Double) -> UInt64 {
            let position = Double(sorted.count - 1) * fraction
            let lower = Int(position)
            let upper = Int(position.rounded(.up))
            let offset = Double(sorted[upper] - sorted[lower]) * (position - Double(lower))
            return sorted[lower] + UInt64(offset.rounded())
        }
        let budget = UInt64(frames) * 1_000_000_000 / UInt64(rate)
        let overruns = times.indices.filter { times[$0] > budget }.map { $0 + 1 }
        let row = "RT-2 \(format) blocks=\(times.count) budget_ns=\(budget)"
            + " p50_ns=\(percentile(0.50)) p95_ns=\(percentile(0.95)) p99_ns=\(percentile(0.99)) max_ns=\(sorted[blockCount - 1])"
            + " over_budget=\(overruns.count) blocks_over_budget=\(overruns)\n"
        FileHandle.standardOutput.write(Data(row.utf8))
    }
}
