import EchoelCore
import EchoelDSP
import EchoelKernels
import Foundation

/// Bounded, local work. No file reads and no analyzer or effect construction in a live callback.
public enum GenesisAudio {
    public enum Colour: String, CaseIterable, Sendable {
        case clean = "Clean", tape = "70s · Tape", chorus = "80s · Chorus", digital = "90s · Digital"
    }

    /// The same binary insert states go to the preview and to the editable mixer.
    public static func rack(_ colour: Colour, amount: Double, space: Double) throws -> [GenesisLandscape.Effect] {
        guard (0...1).contains(amount), (0...1).contains(space) else { throw Genesis.Failure.invalid }
        var result: [GenesisLandscape.Effect] = []
        func add(_ effect: StandardEffect, values: [String: Float]) throws {
            let parameters = EffectKernel.parameters(for: effect)
            guard parameters.allSatisfy({ values[$0.identifier].map($0.range.contains) == true }),
                  let data = StandardEffectSettings.state(values, for: effect) else { throw Genesis.Failure.invalid }
            result.append(.init(kind: effect, data: data))
        }
        let mix = Float(amount)
        if mix > 0 {
            switch colour {
            case .clean: break
            case .tape:
                try add(.tape, values: ["wow": 0.18 * mix, "saturation": 0.55 * mix, "tone": 1 - 0.4 * mix])
            case .chorus:
                try add(.chorus, values: ["rate": 0.36, "depth": 0.65 * mix, "mix": 0.48 * mix])
            case .digital:
                try add(.bitcrusher, values: ["bits": 10, "downsample": 3, "mix": 0.62 * mix])
            }
        }
        if space > 0 {
            // Create a stereo difference even for a mono patch. Remove the low side after modulation.
            if colour != .chorus || mix == 0 {
                try add(.chorus, values: ["rate": 0.21, "depth": 0.35, "mix": 0.25 * Float(space)])
            }
            try add(.midSide, values: ["width": 1 + 0.32 * Float(space), "midGain": 0, "sideGain": 0,
                                       "tilt": 2 * Float(space), "monoBelow": 150])
        }
        return result
    }

    public static func point(file: MediaFile, fingerprint: SoundFingerprint, bpm: Double?) -> GenesisLandscape.Point {
        let bands = fingerprint.bands
        let brightness = bands[1] * 0.32 + bands[2] * 0.70 + bands[3]
        return .init(file: file, position: .init(brightness, fingerprint.crest),
                     bpm: AudioRegion.nativeBPM(heard: TempoHint.resolve(name: file.name, heard: bpm)))
    }

    public static func canSlice(_ file: MediaFile, buffer: SampleBuffer) -> Bool {
        file.kind == .audio && file.sampleRate == buffer.sampleRate && file.frameCount == buffer.frameCount
            && (8_000...192_000).contains(file.sampleRate) && file.frameCount > 0
            && Double(file.frameCount) <= 30 * file.sampleRate
    }

    /// One low / mid / high estimate per attack, not source separation. Measure each attack's
    /// spectral envelope on the stronger channel, preserving anti-phase material and dynamics.
    public static func analyze(file: MediaFile, buffer: SampleBuffer, bpm: Double?) throws -> GenesisLandscape.Loop {
        guard canSlice(file, buffer: buffer) else { throw Genesis.Failure.changedAudio }
        let rate = file.sampleRate
        var detector = OnsetDetector(sampleRate: rate)
        var peak: Float = 0, monoPeak: Float = 0
        var mono = [Float](repeating: 0, count: file.frameCount)
        try buffer.withFrames { frames in
            for index in mono.indices {
                if index.isMultiple(of: 8192) { try Task.checkCancellation() }
                let left = frames[index * buffer.channelCount]
                let right = frames[index * buffer.channelCount + buffer.channelCount - 1]
                guard left.isFinite, right.isFinite, abs(left) <= 64, abs(right) <= 64 else { throw Genesis.Failure.changedAudio }
                // Follow one channel within each short window to avoid rectifying stereo transients.
                mono[index] = left
                peak = max(peak, abs(left), abs(right))
                monoPeak = max(monoPeak, abs(0.5 * (left + right)))
            }
            if buffer.channelCount == 2 {
                for start in stride(from: 0, to: mono.count, by: 1024) {
                    let end = min(mono.count, start + 1024)
                    var a: Float = 0, b: Float = 0
                    for i in start..<end {
                        a += abs(mono[i])
                        b += abs(frames[i * 2 + 1])
                    }
                    if b > a {
                        for i in start..<end { mono[i] = frames[i * 2 + 1] }
                    }
                }
            }
        }
        guard peak > 0.00001 else { throw Genesis.Failure.noHits }
        for start in stride(from: 0, to: mono.count, by: 8192) {
            try Task.checkCancellation()
            detector.process(Array(mono[start..<min(start + 8192, mono.count)]))
        }
        var offsets = detector.onsets.map { Int(($0 * rate).rounded()) }.filter { mono.indices.contains($0) }
        let head = min(Int(rate * 0.015), mono.count)
        if (offsets.first ?? mono.count) >= head, mono.prefix(head).contains(where: { abs($0) > 0.08 * peak }) {
            offsets.insert(0, at: 0)
        }
        var hits: [GenesisLandscape.Hit] = []
        for offset in offsets.prefix(512) {
            try Task.checkCancellation()
            let window = mono[offset..<min(offset + Int(rate * 0.055), mono.count)]
            let shape = mono.withUnsafeBufferPointer {
                SoundFingerprint.measure(frames: .init(rebasing: $0[window.indices]), channels: 1, sampleRate: rate)
            }
            guard let shape else { continue }
            let bands = shape.bands
            let pitch = bands[0] > 0.48 ? 36 : (bands[3] > 0.37 ? 42 : 38)
            let strength = window.reduce(Float(0)) { max($0, abs($1)) } / peak
            let velocity = min(127, max(1, Int((sqrt(strength) * 118).rounded())))
            hits.append(.init(frame: offset, pitch: pitch, velocity: velocity))
        }
        return try .init(file: file, hits: hits, bpm: bpm, audibleInMono: monoPeak > max(0.00001, peak * 0.001))
    }
}

extension SketchAudition.Worker {
    public func landscape(_ song: Project, sample: SampleBuffer?, origin: Tick) -> SampleBuffer? {
        guard !Task.isCancelled else { return nil }
        let result = SketchAudition.landscape(song, sample: sample, origin: origin)
        return Task.isCancelled ? nil : result
    }
}

extension SketchAudition {
    /// This path additionally allows one sliced loop and one constrained native rack. The
    /// original sketch renderer's acceptance rules are unchanged. No external AU is instantiated.
    static func landscape(_ song: Project, sample: SampleBuffer?, origin: Tick) -> SampleBuffer? {
        guard (1...9).contains(song.tracks.count), song.masterInserts.isEmpty, song.automation.isEmpty,
              song.media.count <= 1, song.modRoutes.isEmpty else { return nil }
        var samples: [MediaID: SampleBuffer] = [:]
        var effects: [TrackID: [any HostedProcessor]] = [:]
        for track in song.tracks {
            guard track.kind == .instrument, track.regions.isEmpty, track.sends.isEmpty, track.output == nil,
                  track.placements.count == 1, track.placements.first?.start == 0 else { return nil }
            switch track.instrument.device {
            case .sampler:
                guard samples.isEmpty, let file = song.media.first, file.id == track.instrument.sample,
                      track.instrument.slices?.isEmpty == false, let sample,
                      GenesisAudio.canSlice(file, buffer: sample) else { return nil }
                samples[file.id] = sample
            case .synth, .drums: break
            default: return nil
            }
            guard !track.inserts.isEmpty else { continue }
            guard effects.isEmpty, track.inserts.count <= 3, track.instrument.device == .synth else { return nil }
            for insert in track.inserts {
                guard let effect = LandscapeInsert(insert) else { return nil }
                effects[track.id, default: []].append(effect)
            }
        }
        guard samples.count == song.media.count else { return nil }
        let fixed = fixedFrameCountForLandscape(song, origin: origin)
        guard fixed > 0 else { return nil }
        let render = OfflineRender.render(song, sampleRate: sampleRate, tailSeconds: 0, ringOutSeconds: 0,
                                          samples: samples, effects: effects, frameCount: fixed,
                                          arrangementSwingOrigin: origin)
        guard render.frameCount == fixed, render.right.count == fixed else { return nil }
        return listenable(render)
    }

    private static func fixedFrameCountForLandscape(_ song: Project, origin: Tick) -> Int {
        let count = OfflineRender.fixedFrameCount(song, sampleRate: sampleRate, tailSeconds: 0.25,
                                                   arrangementSwingOrigin: origin)
        return Int(min(count, Int64(maximumFrames)))
    }
}

/// Confined to a single offline render, like SketchDelay.
private final class LandscapeInsert: HostedProcessor, @unchecked Sendable {
    let sampleRate = SketchAudition.sampleRate
    let insert: InsertID?
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    let isBypassed = false
    private let kernel: EffectKernel

    init?(_ item: Insert) {
        guard let effect = StandardEffect(component: item.plugin),
              [.tape, .bitcrusher, .chorus, .midSide].contains(effect),
              !item.isBypassed, item.keyInput == nil, let data = item.state, data.count <= 16_384 else { return nil }
        let stored = StandardEffectSettings.values(in: data, for: effect)
        let parameters = EffectKernel.parameters(for: effect)
        guard stored.count == parameters.count else { return nil }
        let values = parameters.compactMap { parameter in stored.first { $0.address == parameter.address }?.value }
        guard values.count == parameters.count else { return nil }
        insert = item.id
        kernel = EffectKernel(effect: effect, sampleRate: sampleRate, values: values)
    }
    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}
    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        kernel.process(left: left, right: right, frames: frames)
    }
}
