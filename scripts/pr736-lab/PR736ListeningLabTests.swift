import Foundation
import Dispatch
import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelKernels

/// Opt-in offline diagnostic. No production render code, no simulated effect.
/// Copy to Engine/Tests/EchoelKernelsTests, see README.
final class PR736ListeningLabTests: XCTestCase {
    struct Audio {
        var left: [Float]
        var right: [Float]
        var count: Int { left.count }
        func scaled(_ gain: Float) -> Audio {
            Audio(left: left.map { $0 * gain }, right: right.map { $0 * gain })
        }
        func slice(_ from: Int, _ to: Int) -> Audio {
            Audio(left: Array(left[from..<to]), right: Array(right[from..<to]))
        }
    }

    struct Stage {
        let effect: StandardEffect
        let values: [Float]
        func setting(_ id: String, _ value: Float) -> Stage {
            guard let row = EffectKernel.parameters(for: effect).first(where: { $0.identifier == id }),
                  row.range.contains(value), values.indices.contains(row.address) else { return self }
            var changed = values
            changed[row.address] = value
            return Stage(effect: effect, values: changed)
        }
    }

    struct Report {
        let name: String
        let audio: Audio
        let raw: MixAnalysis
        let activeLUFS: Double
        let samplePeak: Double
        let stagePeak: Double
        let overCount: Int
        let p99: Double
        let maximum: Double
        let latency: Double
        let reportedTail: Double
        let finalTailDBFS: Double
        let followerPeak: Double?
        let followerTrace: [Double]
        let dryDeltaRMS: Double
    }

    private func db(_ x: Double) -> Double { x > 0 ? 20 * log10(x) : -.infinity }

    private func measure(_ audio: Audio, rate: Int) throws -> MixAnalysis {
        var analyzer = MixAnalyzer(sampleRate: Double(rate))
        try audio.left.withUnsafeBufferPointer { l in
            try audio.right.withUnsafeBufferPointer { r in
                let a = try XCTUnwrap(l.baseAddress), b = try XCTUnwrap(r.baseAddress)
                analyzer.process(left: a, right: b, count: audio.count)
            }
        }
        return analyzer.analysis
    }

    private func activeLoudness(_ audio: Audio, rate: Int) throws -> Double {
        var meter = LoudnessMeter(sampleRate: Double(rate))
        try audio.left.withUnsafeBufferPointer { l in
            try audio.right.withUnsafeBufferPointer { r in
                let a = try XCTUnwrap(l.baseAddress), b = try XCTUnwrap(r.baseAddress)
                meter.process(left: a, right: b, count: audio.count)
            }
        }
        return meter.integratedLoudness
    }

    /// Render block-major, using the same kernels and parameter state as VocalChainTests.
    /// Peak monitoring, file I/O and loudness analysis occur OUTSIDE the timed process call.
    private func render(_ name: String, stages: [Stage], input: Audio, rate: Int,
                        block: Int = 256) throws -> Report {
        let kernels = stages.map { EffectKernel(effect: $0.effect, sampleRate: Double(rate), values: $0.values) }
        for kernel in kernels { kernel.follow(tempo: 150) }
        let latency = kernels.reduce(0.0) { $0 + $1.latencySeconds }
        let tail = kernels.reduce(0.0) { $0 + $1.tailSeconds }
        var left = input.left, right = input.right
        let count = input.count
        var timings: [Double] = []
        timings.reserveCapacity((count + block - 1) / block)
        var stagePeak: Float = 0
        var samplePeak: Float = 0
        var over = 0
        var followerPeak: Double?
        var followerTrace: [Double] = []
        try left.withUnsafeMutableBufferPointer { l in
            try right.withUnsafeMutableBufferPointer { r in
                let a = try XCTUnwrap(l.baseAddress), b = try XCTUnwrap(r.baseAddress)
                for offset in stride(from: 0, to: count, by: block) {
                    let frames = min(block, count - offset)
                    var elapsed: UInt64 = 0
                    for kernel in kernels {
                        let time = DispatchTime.now().uptimeNanoseconds
                        if kernel.keepsTime {
                            kernel.follow(beat: Double(offset) / Double(rate) * 2.5, tempo: 150, isPlaying: true)
                        }
                        kernel.process(left: a + offset, right: b + offset, frames: frames)
                        elapsed += DispatchTime.now().uptimeNanoseconds - time
                        for index in offset..<(offset + frames) {
                            guard a[index].isFinite, b[index].isFinite else {
                                throw LabError.invalid("\(name): nonfinite DSP output")
                            }
                            stagePeak = max(stagePeak, max(abs(a[index]), abs(b[index])))
                        }
                        if let level = kernel.followerLevel {
                            guard level.isFinite else { throw LabError.invalid("\(name): nonfinite follower level") }
                            followerPeak = max(followerPeak ?? 0, level)
                            followerTrace.append(level)
                        }
                    }
                    if frames == block {
                        timings.append(Double(elapsed) / 1e9 / (Double(frames) / Double(rate)))
                    }
                    for index in offset..<(offset + frames) {
                        samplePeak = max(samplePeak, max(abs(a[index]), abs(b[index])))
                        if abs(a[index]) >= 1 { over += 1 }
                        if abs(b[index]) >= 1 { over += 1 }
                    }
                }
            }
        }
        let audio = Audio(left: left, right: right)
        // Keep raw metrics before gain matching or latency correction. A float value above
        // unity is an overload risk, not proof of clipping inside a floating-point kernel.
        let raw = try measure(audio, rate: rate)
        let delay = max(0, min(count - 1, Int((latency * Double(rate)).rounded())))
        let activeEnd = min(audio.count, delay + Int((6.4 * Double(rate)).rounded()))
        let active = try activeLoudness(audio.slice(min(delay, activeEnd), activeEnd), rate: rate)
        let end = audio.slice(max(0, count - rate), count)
        var energy = 0.0
        for (a, b) in zip(end.left, end.right) { energy += (Double(a) * Double(a) + Double(b) * Double(b)) / 2 }
        var difference = 0.0
        let alignedFrames = max(1, count - delay)
        for i in 0..<alignedFrames {
            let a = Double(audio.left[i + delay]) - Double(input.left[i])
            let b = Double(audio.right[i + delay]) - Double(input.right[i])
            difference += (a*a + b*b) / 2
        }
        let sorted = timings.sorted()
        let p99 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(ceil(Double(sorted.count) * 0.99)) - 1)]
        return Report(name: name, audio: audio, raw: raw, activeLUFS: active, samplePeak: db(Double(samplePeak)),
                      stagePeak: stages.isEmpty ? db(Double(samplePeak)) : db(Double(stagePeak)), overCount: over,
                      p99: p99, maximum: sorted.last ?? 0, latency: latency, reportedTail: tail,
                      finalTailDBFS: db(sqrt(energy / Double(max(1, end.count)))), followerPeak: followerPeak,
                      followerTrace: followerTrace, dryDeltaRMS: db(sqrt(difference / Double(alignedFrames))))
    }

    enum LabError: Error { case invalid(String) }

    /// The fixture producer writes canonical stereo PCM24 WAV; reject other formats instead
    /// of quietly misinterpreting them. No dependency on AVFoundation, so Linux can run it.
    private func readFixture(_ url: URL, rate: Int) throws -> Audio {
        let d = [UInt8](try Data(contentsOf: url))
        func u32(_ i: Int) -> Int {
            Int(d[i]) | (Int(d[i+1]) << 8) | (Int(d[i+2]) << 16) | (Int(d[i+3]) << 24)
        }
        guard d.count >= 44, String(bytes: d[0..<4], encoding: .ascii) == "RIFF",
              String(bytes: d[8..<12], encoding: .ascii) == "WAVE",
              String(bytes: d[12..<16], encoding: .ascii) == "fmt ", u32(16) == 16,
              d[20] == 1, d[21] == 0, d[22] == 2, d[23] == 0, u32(24) == rate,
              d[34] == 24, d[35] == 0, String(bytes: d[36..<40], encoding: .ascii) == "data",
              u32(40) == d.count - 44, (d.count - 44) % 6 == 0 else {
            throw LabError.invalid("Unsupported fixture WAV: \(url.lastPathComponent)")
        }
        func sample(_ i: Int) -> Float {
            var n = Int32(d[i]) | (Int32(d[i+1]) << 8) | (Int32(d[i+2]) << 16)
            if n & 0x800000 != 0 { n -= 0x1000000 }
            return Float(n) / 8_388_608
        }
        var l: [Float] = [], r: [Float] = []
        l.reserveCapacity((d.count-44)/6); r.reserveCapacity(l.capacity)
        for i in stride(from: 44, to: d.count, by: 6) { l.append(sample(i)); r.append(sample(i+3)) }
        guard l.count >= Int(Double(rate) * 12.3) else { throw LabError.invalid("Fixture lacks tail") }
        return Audio(left: l, right: r)
    }

    private func writeWAV(_ audio: Audio, url: URL, rate: Int, gain: Double, latency: Double) throws {
        // Align declared delay only for listening. The raw report retains full original signal.
        let delay = max(0, Int((latency * Double(rate)).rounded()))
        let byteCount = audio.count * 6
        var d = Data()
        d.reserveCapacity(44 + byteCount)
        func word(_ value: UInt32, bytes: Int) {
            for i in 0..<bytes { d.append(UInt8(truncatingIfNeeded: value >> (8*i))) }
        }
        d.append(contentsOf: "RIFF".utf8); word(UInt32(36 + byteCount), bytes: 4)
        d.append(contentsOf: "WAVEfmt ".utf8); word(16, bytes: 4); word(1, bytes: 2); word(2, bytes: 2)
        word(UInt32(rate), bytes: 4); word(UInt32(rate*6), bytes: 4); word(6, bytes: 2); word(24, bytes: 2)
        d.append(contentsOf: "data".utf8); word(UInt32(byteCount), bytes: 4)
        for i in 0..<audio.count {
            let j = i + delay
            let a = j < audio.count ? audio.left[j] : 0
            let b = j < audio.count ? audio.right[j] : 0
            for sample in [a, b] {
                let v = Double(sample) * gain
                guard v.isFinite, abs(v) <= 1 else { throw LabError.invalid("Unsafe WAV quantization") }
                let q = Int32((v * 8_388_607).rounded())
                word(UInt32(bitPattern: q), bytes: 3)
            }
        }
        try d.write(to: url, options: .atomic)
    }

    private func fixture(for effect: StandardEffect) -> String {
        switch effect {
        case .pitchCorrection, .harmonizer, .formantFilter, .deEsser, .envelopeFollower: return "vocal"
        case .transientDesigner, .bitcrusher, .multibandClipper: return "drums"
        case .harmonics, .duck: return "bass"
        case .chorus, .phaser, .flanger, .granular, .granularFreeze, .ringModulator, .frequencyShifter, .whirltool: return "keys"
        default: return "mix"
        }
    }

    private func stages(_ chain: VocalChain) throws -> [Stage] {
        try chain.stages.map { stage in
            let state = try XCTUnwrap(stage.state)
            let rows = EffectKernel.parameters(for: stage.effect)
            var values = rows.map(\.defaultValue)
            for s in StandardEffectSettings.values(in: state, for: stage.effect) {
                guard values.indices.contains(s.address) else { throw LabError.invalid("Bad state address") }
                values[s.address] = s.value
            }
            return Stage(effect: stage.effect, values: values)
        }
    }

    private func safeName(_ s: String) -> String {
        String(s.map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }
    private func number(_ x: Double?) -> String {
        guard let x else { return "" }
        return x.isFinite ? String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), x) : ""
    }
    private func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    /// Objective candidate generation; the candidate is never applied to the production bank.
    /// A/B it at the same target, retain only if the stress rerender confirms an improvement.
    private func candidate(_ stages: [Stage], stress: Report, levelReduction: Float) -> [Stage]? {
        guard stress.raw.truePeak > -1 || stress.stagePeak > -1 else { return nil }
        var proposed = stages
        if let i = stages.lastIndex(where: { $0.effect == .compressor }), stages.count > 1 {
            let rows = EffectKernel.parameters(for: .compressor)
            guard let row = rows.first(where: { $0.identifier == "threshold" }) else { return nil }
            let old = stages[i].values[row.address]
            let place = max(0, min(1, (-10 - old)/20))
            let newPlace = max(0, place - levelReduction)
            guard newPlace < place else { return nil }
            for setting in VocalStrip.Control.level.settings(at: newPlace) {
                proposed[i] = proposed[i].setting(setting.identifier, setting.value)
            }
            return proposed
        }
        guard stages.count == 1, let stage = stages.first,
              let row = EffectKernel.parameters(for: stage.effect).first(where: {
                  $0.identifier == "output" && $0.unit == .decibels
              }) else { return nil }
        let gain = stage.values[row.address]
        let needed = Float(max(stress.raw.truePeak, stress.stagePeak) + 1.5)
        let lowered = max(row.range.lowerBound, gain - min(6, max(0.5, needed)))
        guard lowered < gain else { return nil }
        return [stage.setting("output", lowered)]
    }

    func testRenderPR736MusicalAB() throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["ECHOEL_PR736_LAB"], let rate = Int(env["ECHOEL_PR736_RATE"] ?? "48000"),
              [44100, 48000].contains(rate) else { throw XCTSkip("Set ECHOEL_PR736_LAB and ECHOEL_PR736_RATE to run offline lab") }
        let base = URL(fileURLWithPath: root, isDirectory: true)
        let destination = base.appendingPathComponent("renders-\(rate)", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        var fixtures: [String: Audio] = [:]
        for name in ["vocal", "drums", "bass", "keys", "mix"] {
            fixtures[name] = try readFixture(base.appendingPathComponent("fixtures/\(rate)-\(name).wav"), rate: rate)
        }
        // A stale COMPLETE must never mark a failed re-run complete.
        let complete = destination.appendingPathComponent("COMPLETE.txt")
        if FileManager.default.fileExists(atPath: complete.path) { try FileManager.default.removeItem(at: complete) }
        var candidateCSV = ["group,preset,candidate_preset,original_stress_dbtp,candidate_stress_dbtp,original_stage_peak,candidate_stage_peak,original_mono_loss,candidate_mono_loss,decision"]
        var csv = ["group,preset,variant,fixture,rate,block,raw_integrated_lufs,active_lufs,raw_dbtp,sample_peak_dbfs,stage_peak_dbfs,output_samples_ge_unity,correlation,low_correlation,mono_loss_db,p99_fraction,max_fraction,declared_latency_s,declared_tail_s,last_second_rms_dbfs,follower_peak,aligned_dry_delta_rms_dbfs,listen_gain_db,target_active_lufs,actual_matched_active_lufs,estimated_matched_dbtp,wav,flags"]
        func group(_ id: String, fixture: String, entries: [(String, [Stage])]) throws {
            let input = try XCTUnwrap(fixtures[fixture])
            let hot = input.scaled(Float(pow(10.0, 6.0/20)))
            let dry = try render("Dry", stages: [], input: input, rate: rate)
            let dryStress = try render("Dry", stages: [], input: hot, rate: rate, block: 128)
            var nominal: [(Report, String)] = [(dry, "dry")]
            var stress: [(Report, String)] = [(dryStress, "stress_dry")]
            for (entryIndex, entry) in entries.enumerated() {
                let (name, stages) = entry
                let original = try render(name, stages: stages, input: input, rate: rate)
                let stressed = try render(name, stages: stages, input: hot, rate: rate, block: 128)
                nominal.append((original, "original"))
                stress.append((stressed, "stress"))
                // Search a bounded, shared grid of Level reductions on both sample rates.
                // Keep all non-duplicate candidates for cross-rate qualification and human A/B;
                // never promote a preset merely because it became quieter.
                let reductions: [Float] = stages.count > 1 ? [0.15, 0.25, 0.35, 0.45, 0.55] : [0.15]
                var previousValues: [[Float]]?
                for reduction in reductions where entryIndex > 0 {
                    guard let recipe = candidate(stages, stress: stressed, levelReduction: reduction) else { continue }
                    let recipeValues = recipe.map(\.values)
                    if let previousValues, previousValues == recipeValues { continue }
                    previousValues = recipeValues
                    let suffix = stages.count > 1 ? "Level minus \(Int((reduction * 100).rounded())) points" : "output trim"
                    let newName = name + " (headroom candidate - " + suffix + ")"
                    let changed = try render(newName, stages: recipe, input: input, rate: rate)
                    let changedStress = try render(newName, stages: recipe, input: hot, rate: rate, block: 128)
                    let oldPeak = max(stressed.raw.truePeak, stressed.stagePeak)
                    let newPeak = max(changedStress.raw.truePeak, changedStress.stagePeak)
                    let monoOK = (changedStress.raw.monoLoss ?? -100) >= (stressed.raw.monoLoss ?? -100) - 0.5
                    let decision = newPeak <= -1 && oldPeak - newPeak >= 0.5 && monoOK
                        ? "eligible_for_human_AB" : "not_qualified"
                    let comparison = [quote(id), quote(name), quote(newName), number(stressed.raw.truePeak),
                                      number(changedStress.raw.truePeak), number(stressed.stagePeak),
                                      number(changedStress.stagePeak), number(stressed.raw.monoLoss),
                                      number(changedStress.raw.monoLoss), quote(decision)]
                    candidateCSV.append(comparison.joined(separator: ","))
                    // Retain every attempted candidate as evidence; do not promote it automatically.
                    nominal.append((changed, "candidate"))
                    stress.append((changedStress, "candidate_stress"))
                    let url = destination.appendingPathComponent("\(safeName(id))-\(safeName(newName))-recipe.txt")
                    let text = recipe.map { stage in
                        stage.effect.rawValue + ": " + zip(EffectKernel.parameters(for: stage.effect), stage.values)
                            .map { "\($0.0.identifier)=\($0.1)" }.joined(separator: ", ")
                    }.joined(separator: "\n")
                    try text.write(to: url, atomically: true, encoding: .utf8)
                }
            }
            // One common target for ALL nominal files in this group; no limiter, no per-file
            // peak-normalization. If necessary lower the whole group to leave -1.2 dBTP.
            let target = nominal.reduce(-23.0) { t, item in
                let m = item.0
                return m.activeLUFS.isFinite && m.raw.truePeak.isFinite
                    ? min(t, m.activeLUFS - m.raw.truePeak - 1.2) : t
            }
            func addRow(_ r: Report, variant: String, block: Int, matched: Bool) throws {
                var gainDB: Double?, actualLU: Double?, matchedPeak: Double?, file = ""
                var flags: [String] = []
                if r.raw.truePeak > -1 { flags.append("raw_headroom") }
                if r.overCount > 0 { flags.append("float_over_unity") }
                if r.stagePeak > -1 { flags.append("stage_headroom") }
                if let c = r.raw.correlation, c < 0 { flags.append("negative_correlation") }
                if let c = r.raw.lowCorrelation, c < 0 { flags.append("negative_low_correlation") }
                if let loss = r.raw.monoLoss, let baseline = dry.raw.monoLoss, loss < baseline - 3 {
                    flags.append("mono_loss_delta_gt_3dB")
                }
                if r.p99 > 0.25 { flags.append("p99_gt_25pct_runner") }
                if r.maximum > 1 { flags.append("deadline_exceeded_runner") }
                if r.finalTailDBFS > -60 { flags.append("tail_not_below_minus60") }
                if !r.activeLUFS.isFinite { flags.append("silent_or_below_gate") }
                if !r.followerTrace.isEmpty {
                    if r.dryDeltaRMS != -.infinity { flags.append("follower_audio_not_identical") }
                    let trace = ["block_start_seconds,level"] + r.followerTrace.enumerated().map {
                        number(Double($0.offset * block) / Double(rate)) + "," + number($0.element)
                    }
                    try trace.joined(separator: "\n").appending("\n").write(
                        to: destination.appendingPathComponent("\(safeName(id))-\(safeName(r.name))-\(variant)-follower.csv"),
                        atomically: true, encoding: .utf8)
                    flags.append("modulation_preset_not_audio_color")
                }
                if matched, r.activeLUFS.isFinite, r.raw.truePeak.isFinite {
                    let dbGain = target - r.activeLUFS
                    let gain = pow(10.0, dbGain / 20)
                    gainDB = dbGain
                    let delay = max(0, Int((r.latency * Double(rate)).rounded()))
                    let last = min(r.audio.count, delay + Int((6.4 * Double(rate)).rounded()))
                    actualLU = try activeLoudness(r.audio.slice(min(delay,last), last).scaled(Float(gain)), rate: rate)
                    matchedPeak = r.raw.truePeak + dbGain
                    if let actualLU, abs(actualLU - target) > 0.2 { flags.append("match_outside_0_2LU") }
                    if rate == 48000 {
                        file = "\(safeName(id))-\(safeName(r.name)).wav"
                        try writeWAV(r.audio, url: destination.appendingPathComponent(file), rate: rate, gain: gain, latency: r.latency)
                    }
                }
                var cells = [quote(id), quote(r.name), quote(variant), quote(fixture), String(rate), String(block)]
                let numbers: [Double?] = [r.raw.integratedLoudness, r.activeLUFS, r.raw.truePeak, r.samplePeak,
                    r.stagePeak, Double(r.overCount), r.raw.correlation, r.raw.lowCorrelation, r.raw.monoLoss,
                    r.p99, r.maximum, r.latency, r.reportedTail, r.finalTailDBFS, r.followerPeak, r.dryDeltaRMS,
                    gainDB, matched ? target : nil, actualLU, matchedPeak]
                cells += numbers.map(number)
                cells += [quote(file), quote(flags.joined(separator: ";"))]
                csv.append(cells.joined(separator: ","))
            }
            for (report, variant) in nominal { try addRow(report, variant: variant, block: 256, matched: true) }
            for (report, variant) in stress { try addRow(report, variant: variant, block: 128, matched: false) }
            // Checkpoint after every group, never claim a complete set merely because files exist.
            try csv.joined(separator: "\n").appending("\n").write(to: destination.appendingPathComponent("metrics.csv"),
                                                                  atomically: true, encoding: .utf8)
            try candidateCSV.joined(separator: "\n").appending("\n").write(
                to: destination.appendingPathComponent("candidates.csv"), atomically: true, encoding: .utf8)
        }
        let newChains: [VocalChain] = [.closeSilk, .streetSlap, .wideHook, .dubThrow, .pocketRadio, .midnightHall]
        var chainEntries = [(VocalChain.clean.title, try stages(.clean))]
        for chain in newChains { chainEntries.append((chain.title, try stages(chain))) }
        try group("vocal-chains", fixture: "vocal", entries: chainEntries)
        var factoryCount = 0
        for effect in StandardEffect.allCases where effect.studioSounds != nil {
            let bank = EffectKernelPreset.factory(for: effect)
            guard bank.count == 4 else { throw LabError.invalid("Unexpected factory slots: \(effect.title)") }
            let entries = [bank[0], bank[2], bank[3]].map { ($0.name, [Stage(effect: effect, values: $0.values)]) }
            try group("factory-" + effect.rawValue, fixture: fixture(for: effect), entries: entries)
            factoryCount += 2
        }
        guard factoryCount == 76, newChains.count == 6 else { throw LabError.invalid("Unexpected coverage count") }
        try "76 factory sounds; 6 new vocal chains; rate=\(rate)\n".write(
            to: complete, atomically: true, encoding: .utf8)
    }
}
