import Foundation

/// A random-access score for the portrait film. Geometry uses a 1080 × 1920
/// canvas with the origin at top left. Label coordinates are left baselines.
/// The only audio measurement is the stereo mix peak. Individual parts are
/// the arranged score, never labelled as isolated recordings of the stems.
public struct LayerReelDrawing: Sendable {
    public struct Point: Codable, Equatable, Sendable {
        public let x, y: Double
        init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    }
    public struct Stroke: Codable, Equatable, Sendable {
        public let points: [Point]
        public let color: Int
        public let opacity, width: Double
    }
    public struct Label: Codable, Equatable, Sendable {
        public let text: String
        public let x, y, size: Double
        public let color: Int
        public let opacity: Double
    }
    public struct Frame: Codable, Equatable, Sendable {
        /// One-based arrangement track number, or zero for the overview.
        public let spotlight: Int
        public fileprivate(set) var strokes: [Stroke] = []
        public fileprivate(set) var labels: [Label] = []
    }

    private struct Part: Sendable {
        let number: Int
        let title: String
        let activity: [Double]
        let pose: [SpatialPosition]
    }

    private let tempo: TempoMap
    private let meter: MeterMap
    private let origin, duration, firstBar, bars: Double
    private let wave, energy: [Double]
    private let frameRate: Double
    private let parts: [Part]
    private static let palette = [0x82dfdf, 0xc3acff, 0xffbd90]
    private static let neutral = 0xe9e9f4
    private static let resolution = 128

    public init(project: Project, range: ClosedRange<Tick>, peaks: [Float], fps: Int = 30) {
        let start = min(MusicalTime.maximumTick, max(0, range.lowerBound))
        let stop = min(MusicalTime.maximumTick, max(start, range.upperBound))
        let map = project.tempoMap, grid = project.meterMap
        tempo = map
        meter = grid
        origin = map.seconds(at: start)
        duration = min(MusicClipTiming.maximumSeconds, max(0, map.seconds(at: stop) - origin))
        firstBar = Self.barPosition(Double(start), grid)
        bars = max(0.0001, Self.barPosition(Double(stop), grid) - firstBar)

        // Precompute the attack and decay. The compositor can request the
        // final frame first or draw the same frame repeatedly.
        let rate = Double(min(120, max(1, fps)))
        frameRate = rate
        let frames = max(1, Int(ceil(duration * rate)))
        var envelope = [Double]()
        var trace = Array(repeating: 0.0, count: Self.resolution)
        let fall = exp(-1 / (0.25 * rate)), rise = 1 - exp(-1 / (0.11 * rate))
        var previous = 0.0
        for i in 0..<frames {
            let peak = i < peaks.count && peaks[i].isFinite ? sqrt(min(1, max(0, Double(peaks[i])))) : 0
            let bin = i * trace.count / frames
            trace[bin] = max(trace[bin], peak)
            previous += (peak - previous) * (peak > previous ? rise : 1 - fall)
            envelope.append(previous)
        }
        energy = envelope
        wave = trace
        parts = Self.parts(in: project, start: start, stop: stop, map: map)
    }

    private static func barPosition(_ tick: Double, _ meter: MeterMap) -> Double {
        let whole = MusicalTime.integer(tick.rounded(.down))
        let fraction = (tick - Double(meter.barStart(at: whole))) / Double(meter.ticksPerBar(at: whole))
        return Double(meter.bar(at: whole)) + fraction
    }

    /// Show up to three arranged parts with samplers first. Capture neither
    /// free text nor a live modulation source in the film. The spatial curve
    /// is sampled from authored object points; pan is the stereo fallback.
    private static func parts(in project: Project, start: Tick, stop: Tick, map: TempoMap) -> [Part] {
        let offset = map.seconds(at: start)
        let duration = map.seconds(at: stop) - offset
        guard duration.isFinite, duration > 0 else { return [] }
        let solo = project.tracks.contains { $0.mixer.isSoloed }
        let candidates = project.tracks.enumerated().filter { _, track in
            (track.kind == .audio || track.kind == .instrument) && !track.mixer.isMuted
                && (!solo || track.mixer.isSoloed)
        }
        var result: [Part] = []
        let swing = Swing(project.context.swing)
        for padsFirst in [true, false] {
            for (index, track) in candidates where (track.kind == .instrument && track.instrument.device == .sampler) == padsFirst {
                if result.count == 3 || Task.isCancelled { return result }
                let volume = project.automation(for: .volume(track.id))
                var activity = Array(repeating: 0.0, count: resolution)
                func mark(_ begin: Double, _ end: Double, _ value: Double) {
                    let lo = max(begin, Double(start)), hi = min(end, Double(stop))
                    guard hi > lo else { return }
                    let a = (map.seconds(atPosition: lo) - offset) / duration
                    let b = (map.seconds(atPosition: hi) - offset) / duration
                    let i = min(resolution - 1, max(0, Int(a * Double(resolution))))
                    let j = min(resolution, max(i + 1, Int(ceil(b * Double(resolution)))))
                    for bin in i..<j {
                        let time = offset + duration * (Double(bin) + 0.5) / Double(resolution)
                        let tick = min(hi, max(lo, map.position(atSeconds: time)))
                        let db = volume?.value(atPosition: tick) ?? track.mixer.volumeDB
                        guard db > MixerStrip.volumeRange.lowerBound else { continue }
                        let level = min(1, pow(10, db / 40)) * value
                        activity[bin] = max(activity[bin], level * (bin == i ? 1 : 0.62))
                    }
                }
                let title: String
                if track.kind == .audio {
                    title = "AUDIO"
                    for region in track.playedRegions(in: project) where region.start < stop {
                        if let end = Arranging.end(of: region, in: project) {
                            mark(Double(region.start), Double(end), min(1, region.linearGain))
                        }
                    }
                } else {
                    guard track.instrument.device != .unrecognized else { continue }
                    title = WorldKit.isExpressive(track: track, in: project) ? "PADS" : track.instrument.device.title.uppercased()
                    var intervals = PlaybackPlan.noteIntervals(of: track)
                    if let arp = track.playingArpeggio {
                        intervals = PlaybackPlan.arpeggiate(intervals, arp, meter: project.meterMap, cap: stop)
                    }
                    for note in intervals where note.start < stop {
                        mark(swing.position(of: note.start), swing.position(of: note.end), Double(note.velocity) / 127)
                    }
                }
                guard activity.contains(where: { $0 > 0 }) else { continue }
                let pose = (0...resolution).map { bin in
                    let time = offset + duration * Double(bin) / Double(resolution)
                    return project.spatialPosition(of: track, at: map.position(atSeconds: time))
                }
                result.append(Part(number: index + 1, title: title, activity: activity, pose: pose))
            }
        }
        return result
    }

    public func frame(at seconds: Double) -> Frame {
        let time = seconds.isFinite ? min(duration, max(0, seconds)) : 0
        let elapsed = time / max(0.0001, duration)
        let tick = tempo.position(atSeconds: origin + time)
        let bar = Self.barPosition(tick, meter) - firstBar
        let progress = min(1, max(0, bar / bars))
        let segment = min(3, Int(floor(progress * 4 + 1e-8)))
        let part = segment > 0 && !parts.isEmpty ? parts[(segment - 1) % parts.count] : nil
        var output = Frame(spotlight: part?.number ?? 0)
        let active = min(energy.count - 1, Int((time * frameRate).rounded()))
        let mix = energy[active]
        let cursor = elapsed * Double(Self.resolution)
        let bin = min(Self.resolution - 1, Int(cursor))
        let fraction = cursor - Double(bin)
        let phase = 2 * Double.pi * progress

        // Fade between sections rather than flashing the score on beat hits.
        func strength(_ index: Int) -> Double {
            guard !parts.isEmpty else { return 1 }
            var value = 0.0
            for section in 0..<4 {
                let center = Double(section) + 0.5
                let d = abs(4 * progress - center)
                let amount = min(1, max(0, (0.62 - min(d, 4 - d)) / 0.24))
                let weight = section == 0 ? 0.74 : (section - 1) % parts.count == index ? 1.0 : 0.30
                value += weight * amount * amount * (3 - 2 * amount)
            }
            return min(1, max(0, value))
        }

        // A three-strand torus braid. Each filament is projected separately;
        // the pitch of the braid and its radius follow the mix and score.
        for strand in 0..<3 {
            let index = strand % max(1, parts.count)
            let current = parts.isEmpty ? nil : parts[index]
            let gain = strength(index)
            let color = Self.palette[parts.count < 2 ? strand : index]
            // Interpolate projected coordinates to cross ±180° without a jump.
            func projected(_ i: Int) -> SIMD3<Double> {
                guard let p = current?.pose[i], p.isValid else { return .zero }
                let a = p.azimuth * .pi / 180, e = p.elevation * .pi / 180
                return SIMD3(sin(a) * cos(e), sin(e), cos(a) * cos(e)) * p.distance
            }
            let point = projected(bin) * (1 - fraction) + projected(bin + 1) * fraction
            let x = 503 - 25 * point.x
            let y = 811 - 31 * point.y
            let tilt = 0.65 + 0.31 * sin(phase) + 0.09 * point.z
            let previous = current?.activity[max(0, bin - 1)] ?? 0
            let accent = previous + ((current?.activity[bin] ?? 0) - previous) * fraction
            let cosine = cos(tilt), sine = sin(tilt)
            let spin = phase + 0.20 * sin(phase * 2)
            let step = Double(strand) * 2 * .pi / 3
            for j in -5...5 {
                let edge = Double(j) / 5
                var line: [Point] = []
                line.reserveCapacity(193)
                for k in 0...192 {
                    let u = Double(k) * .pi / 96
                    let twist = 3 * u + step + 0.44 * edge + phase
                    let weave = 0.20 * sin(5 * u - 2 * phase + step)
                    let radius = 192 + (97 + 13 * mix + 5 * accent) * cos(twist + weave) + 9 * edge
                    let px = radius * cos(2 * u + spin)
                    let py = radius * sin(2 * u + spin)
                    let pz = 113 * sin(twist + weave) + edge * 17 * sin(4 * u + phase)
                    let depth = py * sine + pz * cosine
                    let scale = (1 + 0.07 * mix) / (1 - depth / 1850)
                    line.append(Point(x + px * scale, y + (py * cosine - pz * sine) * scale))
                }
                let rim = abs(j) == 5
                if j == 0 {
                    output.strokes.append(Stroke(points: line, color: color, opacity: gain * 0.08, width: 14))
                }
                output.strokes.append(Stroke(points: line, color: color, opacity: gain * (rim ? 0.84 : 0.46),
                                             width: rim ? 2.4 : 1.35))
            }
        }
        let bpm = tempo.bpm(at: tempo.tick(atSeconds: origin + time))
        let tempoLabel = tempo.hasRamps || bpm.rounded() == bpm
            ? String(format: "%.0f BPM", bpm) : String(format: "%.2f BPM", bpm)
        func label(_ text: String, _ x: Double, _ y: Double, _ size: Double, _ color: Int, _ opacity: Double) {
            output.labels.append(Label(text: text, x: x, y: y, size: size, color: color, opacity: opacity))
        }
        label("ECHOEL LAYER", 112, 338, 33, Self.neutral, 0.9)
        label(tempoLabel, 883 - 17.5 * Double(tempoLabel.count), 338, 29, Self.neutral, 0.82)
        func line(_ x: Double, _ y: Double, _ endX: Double, _ endY: Double, _ color: Int, _ alpha: Double, _ width: Double) {
            output.strokes.append(Stroke(points: [Point(x, y), Point(endX, endY)], color: color, opacity: alpha, width: width))
        }
        line(112, 373, 894, 373, Self.neutral, 0.38, 1.5)
        let playhead = 342 + 544 * elapsed
        func row(_ title: String, _ y: Double, _ values: [Double], _ color: Int, _ alpha: Double) {
            label(title, 112, y + 9, 26, color, alpha)
            line(342, y, 886, y, color, 0.23, 1.2)
            for (i, v) in values.enumerated() where v > 0 {
                let x = 342 + 544 * (Double(i) + 0.5) / Double(values.count)
                line(x, y - 21 * v, x, y + 21 * v, color, alpha * 0.85, 2.45)
            }
            line(playhead, y - 26, playhead, y + 26, Self.neutral, 0.88, 2.8)
        }
        row("MIX", 1255, wave, Self.neutral, part == nil ? 1 : 0.70)
        for (i, entry) in parts.enumerated() {
            let text = String(format: "%02d", entry.number) + " " + entry.title
            row(text, 1330 + Double(i) * 75, entry.activity, Self.palette[i], 0.24 + 0.76 * strength(i))
        }
        return output
    }
}
