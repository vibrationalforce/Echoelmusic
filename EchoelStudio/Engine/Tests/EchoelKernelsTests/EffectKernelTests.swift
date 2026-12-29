import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelKernels

final class EffectKernelTests: XCTestCase {
    private let rate = 48_000.0

    private func process(_ kernel: EffectKernel, _ input: [Float]) -> [Float] {
        var l = input, r = input
        l.withUnsafeMutableBufferPointer { a in
            r.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                kernel.process(left: x, right: y, frames: a.count)
            }
        }
        return l
    }

    func testEveryEffectStartsAtItsDefaultsAndHoldsValuesInRange() {
        for effect in StandardEffect.allCases {
            let kernel = EffectKernel(effect: effect, sampleRate: rate)
            XCTAssertFalse(kernel.parameters.isEmpty)
            XCTAssertEqual(kernel.parameters.map(\.address), Array(kernel.parameters.indices))
            XCTAssertEqual(Set(kernel.parameters.map(\.identifier)).count, kernel.parameters.count)
            for p in kernel.parameters {
                XCTAssertTrue(p.range.contains(p.defaultValue), "\(effect) \(p.title)")
                XCTAssertEqual(kernel.parameter(p.address), p.defaultValue)
                kernel.setParameter(p.address, p.range.upperBound + 1_000)
                XCTAssertEqual(kernel.parameter(p.address), p.range.upperBound)
                kernel.setParameter(p.address, .nan)
                XCTAssertEqual(kernel.parameter(p.address), p.defaultValue)
            }
            let noise = (0..<4_096).map { Float(sin(Double($0) * 0.21)) * 0.8 }
            XCTAssertTrue(process(kernel, noise).allSatisfy(\.isFinite), "\(effect)")
        }
    }

    /// A saved insert stores its values by address, so a standard effect's parameters keep their
    /// order: a new one goes at the end. The four effects of ECHOELTOOLS B9/B10, pinned as they shipped.
    func testTheNewEffectsKeepTheirParameterOrder() {
        let expected: [StandardEffect: [String]] = [
            .formantFilter: ["vowel", "resonance", "mix"],
            .transientDesigner: ["attack", "sustain", "output"],
            .midSide: ["width", "midGain", "sideGain", "tilt", "monoBelow"],
            .multibandCompressor: ["lowCrossover", "highCrossover", "lowThreshold", "lowRatio", "midThreshold", "midRatio",
                                   "highThreshold", "highRatio", "attack", "release", "makeup"],
            .dynamicEQ: ["lowFrequency", "lowQ", "lowThreshold", "lowRange", "highFrequency", "highQ", "highThreshold",
                         "highRange", "attack", "release"],
            .multibandClipper: ["inputGain", "lowCrossover", "highCrossover", "lowDrive", "midDrive", "highDrive",
                                "softness", "ceiling", "mix"],
            .deEsser: ["frequency", "threshold", "range", "listen"],
            .squish: ["threshold", "ratio", "attack", "release", "detectorHighpass", "compMix", "strike", "body", "focus",
                      "gate", "fundamental", "ring", "foundation", "drive", "wash", "decay", "damping", "hitDuck",
                      "washLowCut", "echoGrid", "echoFeedback", "mix", "output"],
            .deepmaster: ["input", "console", "consoleDrive", "even", "odd", "crosstalk", "tapeMix", "tapeDrive", "tapeSpeed",
                          "tapeBias", "tapeBump", "tapeEmphasis", "tapeMemory", "tapeAutoGain", "lowBoostFrequency", "lowBoost",
                          "lowAttenuation", "highBoostFrequency", "highBoost", "highBandwidth", "highAttenuationFrequency",
                          "highAttenuation", "eqDomain", "highPass", "highPassSlope", "monoBelow", "punchFrequency", "punch",
                          "punchQ", "mudFrequency", "mud", "mudQ", "presenceFrequency", "presence", "presenceQ", "airFrequency",
                          "air", "airQ", "tilt", "tiltPivot", "glueThreshold", "glueDetectorHighPass", "glueAttack",
                          "glueRelease", "glueAutoRelease", "glueRatio", "glueKnee", "glueMix", "glueFeedback", "glueMakeup",
                          "muMix", "muDrive", "muThreshold", "muTime", "muMidSide", "muLink", "muMakeup", "lowSplit", "highSplit",
                          "subSplit", "bodySplit", "airSplit", "bandAutoGain", "subShape", "subDrive", "subKnee", "subMix",
                          "subThreshold", "subSolo", "bassShape", "bassDrive", "bassKnee", "bassMix", "bassThreshold", "bassSolo",
                          "lowMidsShape", "lowMidsDrive", "lowMidsKnee", "lowMidsMix", "lowMidsThreshold", "lowMidsSolo",
                          "bodyShape", "bodyDrive", "bodyKnee", "bodyMix", "bodyThreshold", "bodySolo", "presenceBandShape",
                          "presenceBandDrive", "presenceBandKnee", "presenceBandMix", "presenceBandThreshold", "presenceBandSolo",
                          "airBandShape", "airBandDrive", "airBandKnee", "airBandMix", "airBandThreshold", "airBandSolo",
                          "limiterStyle", "lookahead", "limiterRelease", "ceiling", "output", "push", "vinyl", "discSideHighPass",
                          "discTrim", "discHighLimit", "linkedMode", "linkedTarget", "linkedReference", "linkedGain",
                          "linkedResponse"],
            .duck: ["rate", "depth", "attack", "release", "curve", "offset"],
            .envelopeFollower: ["attack", "release", "gain", "floor"],
            .harmonics: ["evenDrive", "evenFrequency", "evenLevel", "oddDrive", "oddFrequency", "oddLevel", "channels", "output"],
            .whirltool: ["cutoff", "resonance", "filter", "curve", "cycle", "curveDepth", "envelopeDepth", "attack",
                         "release", "voiceA", "voiceB", "harmony", "drive", "echo", "feedback", "mix", "motionMode",
                         "halfSpeed", "medium", "motionEffect", "texture", "stoneRoom", "freeze", "voicing",
                         "architecture", "wow", "flutter", "noise"],
            .tubeStage: ["type", "input", "bias", "tone", "mix", "output"],
            .busCompressor: ["threshold", "ratio", "attack", "release", "autoRelease", "knee", "detectorHighPass",
                             "circuit", "mix", "makeup"],
            .tubeEQ: ["lowFrequency", "lowBoost", "lowAttenuation", "highFrequency", "highBoost", "highQ",
                      "highCutFrequency", "highAttenuation", "drive", "valve", "output"],
            .valveCompressor: ["drive", "threshold", "time", "midSide", "link", "mix", "makeup"],
            .consoleChannel: ["circuit", "drive", "even", "odd", "crosstalk", "lowCut", "low", "mid", "midFrequency",
                              "high", "output"],
        ]
        for (effect, identifiers) in expected {
            XCTAssertEqual(EffectKernel.parameters(for: effect).map(\.identifier), identifiers, effect.rawValue)
        }
    }

    /// Squish counts its echo in the song's tempo: the host hands the tempo over (`follow(tempo:)`),
    /// a tempo that is not a number or not positive is ignored, and no other effect asks for one.
    func testSquishCountsItsEchoInTheTempoTheHostHandsOver() {
        XCTAssertEqual(StandardEffect.allCases.filter { EffectKernel(effect: $0, sampleRate: rate).followsTempo }, [.squish])
        let click: [Float] = (0..<48_000).map { (index: Int) -> Float in index < 48 ? 0.8 : 0 }
        func played(tempo: Double) -> [Float] {
            let kernel = EffectKernel(effect: .squish, sampleRate: rate)
            kernel.setParameter(14, 0.8)  // Wash: the echo returns through it
            kernel.setParameter(17, 0)    // Hit Duck off, so the click does not duck its own echo
            kernel.setParameter(19, 4)    // Echo Grid: 1/4
            kernel.follow(tempo: tempo)
            return process(kernel, click)
        }
        let atTheDefault = played(tempo: 120)
        let slower = played(tempo: 90)
        let difference = zip(atTheDefault, slower).map { abs($0 - $1) }.max() ?? 0
        XCTAssertGreaterThan(difference, 0.01, "the echo moves with the tempo")
        let kernel = EffectKernel(effect: .squish, sampleRate: rate)
        kernel.follow(tempo: 90)
        kernel.follow(tempo: .nan)
        kernel.follow(tempo: 0)
        kernel.follow(tempo: -120)
        XCTAssertEqual(kernel.tempo, 90, accuracy: 1e-6, "a tempo that is no tempo leaves the last one")
    }

    /// Each new effect's parameters reach its sound: turned from its default, the output changes.
    func testEveryNewEffectHearsItsParameters() {
        let tone: [Float] = (0..<9_600).map { (index: Int) -> Float in
            let t = Double(index) / 48_000
            return Float(0.4 * sin(2 * Double.pi * 180 * t) + 0.2 * sin(2 * Double.pi * 2_700 * t))
        }
        let turned: [(StandardEffect, Int, Float)] = [(.formantFilter, 0, 3), (.transientDesigner, 2, -12),
                                                      (.midSide, 1, -12), (.multibandCompressor, 10, 12),
                                                      (.dynamicEQ, 7, -18), (.multibandClipper, 0, 24),
                                                      (.deEsser, 3, 1), (.squish, 13, 18),
                                                      (.deepmaster, 0, 18), (.duck, 1, 0),
                                                      (.harmonics, 2, 1),
                                                      (.whirltool, 0, 400),
                                                      (.tubeStage, 1, 30),
                                                      (.busCompressor, 0, -40),
                                                      (.tubeEQ, 1, 12),
                                                      (.valveCompressor, 0, 18),
                                                      (.consoleChannel, 1, 24)]
        for (effect, address, value) in turned {
            let plain = process(EffectKernel(effect: effect, sampleRate: rate), tone)
            let kernel = EffectKernel(effect: effect, sampleRate: rate)
            kernel.setParameter(address, value)
            let moved = process(kernel, tone)
            let difference = zip(plain.suffix(4_800), moved.suffix(4_800)).map { abs($0 - $1) }.max() ?? 0
            XCTAssertGreaterThan(difference, 0.01, "\(effect.rawValue) address \(address)")
        }
        let multiband = EffectKernel(effect: .multibandCompressor, sampleRate: rate)
        multiband.setParameter(2, -50)
        _ = process(multiband, tone)
        XCTAssertLessThan(multiband.gainReduction, -10, "the meter reads the multiband's deepest band")
    }

    /// The Duck keeps time with the host: its Rate is a named choice, and at 120 BPM a quarter is
    /// 24 000 frames, so the level is lowest just after each quarter's start; a beat handed by the
    /// host moves the shape, and no other effect keeps time.
    func testTheDuckFallsOnTheHostsBeat() {
        let parameters = EffectKernel.parameters(for: .duck)
        XCTAssertEqual(parameters[0].unit, .choice)
        XCTAssertEqual(parameters[0].choices, Duck.rateNames)
        XCTAssertEqual(StandardEffect.allCases.filter { EffectKernel(effect: $0, sampleRate: rate).keepsTime }, [.duck, .whirltool])
        let kernel = EffectKernel(effect: .duck, sampleRate: rate)
        kernel.follow(beat: 0, tempo: 120, isPlaying: true)
        let out = process(kernel, [Float](repeating: 1, count: 48_000))
        for start in [0, 24_000] {
            let window = Array(out[start..<(start + 24_000)])
            let low = window.indices.min { window[$0] < window[$1] } ?? 0
            XCTAssertEqual(window[low], 0.2, accuracy: 0.02)
            XCTAssertLessThan(low, 480, "low at \(low)")
        }
        // Half a quarter in, the shape is rising: the first sample is far above the low.
        let late = EffectKernel(effect: .duck, sampleRate: rate)
        late.follow(beat: 0.5, tempo: 120, isPlaying: true)
        XCTAssertGreaterThan(process(late, [Float](repeating: 1, count: 1_200))[1_199], 0.5)
    }

    /// A host that tells the Duck nothing still hears it: never followed, it runs at its own count,
    /// a quarter note at 120 BPM. The same frames are read at the unit, where the host's blocks are
    /// missing (`testWithoutTheHostsBlocksDuckRunsAtItsOwnCount`).
    func testTheDuckThatIsNeverFollowedRunsAtItsOwnCount() {
        let out = process(EffectKernel(effect: .duck, sampleRate: rate), [Float](repeating: 1, count: 48_000))
        XCTAssertEqual(out[150], 0.2, accuracy: 0.05, "down by the depth after the attack")
        XCTAssertEqual(out[23_900], 1, accuracy: 0.01, "back at full level before the next quarter")
        XCTAssertEqual(out[24_150], 0.2, accuracy: 0.05, "and down again one quarter later")
    }

    /// The Envelope Follower passes the sound as it came and reads its level; Gain raises the
    /// reading; reset reads silence again; no other effect reads a level.
    func testTheEnvelopeFollowerReadsTheLevelAndLeavesTheSound() {
        XCTAssertEqual(StandardEffect.allCases.filter { EffectKernel(effect: $0, sampleRate: rate).followerLevel != nil },
                       [.envelopeFollower])
        let tone: [Float] = (0..<9_600).map { (index: Int) -> Float in 0.25 * Float(sin(2 * Double.pi * 220 * Double(index) / 48_000)) }
        let kernel = EffectKernel(effect: .envelopeFollower, sampleRate: rate)
        XCTAssertEqual(kernel.followerLevel, 0)
        XCTAssertEqual(process(kernel, tone).map(\.bitPattern), tone.map(\.bitPattern))
        // −12 dBFS on the −48 dB floor: three quarters.
        let plain = try? XCTUnwrap(kernel.followerLevel)
        XCTAssertEqual(plain ?? 0, 36.0 / 48, accuracy: 0.03)
        let raised = EffectKernel(effect: .envelopeFollower, sampleRate: rate)
        raised.setParameter(2, 12)
        _ = process(raised, tone)
        XCTAssertGreaterThan(raised.followerLevel ?? 0, (plain ?? 1) + 0.2)
        raised.reset()
        XCTAssertEqual(raised.followerLevel, 0)
    }

    /// The clipper's ranges and defaults as they shipped, and its delay reported to the host in
    /// seconds at the rate the kernel runs at — the other new effects report none.
    func testTheMultibandClipperPinsItsRangesAndReportsItsLatency() {
        let parameters = EffectKernel.parameters(for: .multibandClipper)
        let ranges: [ClosedRange<Float>] = [-12...24, 40...800, 1_000...10_000, 0...18, 0...18, 0...18, 0...1, -12...0, 0...1]
        let defaults: [Float] = [0, 150, 3_000, 0, 0, 0, 0.3, -0.3, 1]
        let units: [EffectParameter.Unit] = [.decibels, .hertz, .hertz, .decibels, .decibels, .decibels, .amount, .decibels, .amount]
        XCTAssertEqual(parameters.map(\.range), ranges)
        XCTAssertEqual(parameters.map(\.defaultValue), defaults)
        XCTAssertEqual(parameters.map(\.unit), units)
        for kernelRate in [44_100.0, 48_000, 96_000] {
            let kernel = EffectKernel(effect: .multibandClipper, sampleRate: kernelRate)
            XCTAssertEqual(kernel.latencySeconds, Double(MultibandClipper.latencySamples) / kernelRate, accuracy: 1e-12)
        }
        XCTAssertEqual(EffectKernel(effect: .dynamicEQ, sampleRate: rate).latencySeconds, 0)
    }

    /// The tape reads its line 6 ms behind and has no dry path, so it reports those 6 ms as its
    /// latency at any rate, and an impulse through it — wow off, saturation off, tone fully open —
    /// comes out 6 ms later (288 frames at 48 kHz, within the tone filter's few frames of smear).
    func testTheTapeReportsTheLineItIsReadBehindAsItsLatency() {
        for kernelRate in [44_100.0, 48_000, 96_000] {
            XCTAssertEqual(EffectKernel(effect: .tape, sampleRate: kernelRate).latencySeconds, Tape.baseSeconds,
                           accuracy: 1e-12)
        }
        let kernel = EffectKernel(effect: .tape, sampleRate: rate)
        kernel.setParameter(0, 0)     // wow
        kernel.setParameter(1, 0)     // saturation
        kernel.setParameter(2, 1)     // tone
        _ = process(kernel, [Float](repeating: 0, count: 4_800))
        var impulse = [Float](repeating: 0, count: 1_200)
        impulse[0] = 1
        let out = process(kernel, impulse)
        let loudest = out.indices.max { (a: Int, b: Int) -> Bool in Swift.abs(out[a]) < Swift.abs(out[b]) } ?? 0
        let expected = Int((Tape.baseSeconds * rate).rounded())
        XCTAssertEqual(expected, 288)
        XCTAssertLessThanOrEqual(Swift.abs(loudest - expected), 3, "the impulse came out at frame \(loudest)")
    }

    /// The de-esser's ranges and defaults as they shipped, no delay to report, and its meter: a
    /// 9 kHz tone at −6 dBFS is far over the −30 dB threshold, so its highs come down by the
    /// whole default Range of 6 dB (4.9 dB at 9 kHz in a float simulation, the shelf's corner
    /// being 6.5 kHz), and at a threshold of 0 dB nothing changes at all.
    func testTheDeEsserPinsItsRangesAndTurnsDownOnlyWhatIsOverItsThreshold() {
        let parameters = EffectKernel.parameters(for: .deEsser)
        let ranges: [ClosedRange<Float>] = [3_000...12_000, -60...0, 0...24, 0...1]
        let defaults: [Float] = [6_500, -30, 6, 0]
        let units: [EffectParameter.Unit] = [.hertz, .decibels, .decibels, .boolean]
        XCTAssertEqual(parameters.map(\.range), ranges)
        XCTAssertEqual(parameters.map(\.defaultValue), defaults)
        XCTAssertEqual(parameters.map(\.unit), units)
        XCTAssertEqual(EffectKernel(effect: .deEsser, sampleRate: rate).latencySeconds, 0)
        let hiss: [Float] = (0..<9_600).map { (index: Int) -> Float in
            let phase: Double = 2 * Double.pi * 9_000 * Double(index) / 48_000
            return Float(0.5 * sin(phase))
        }
        func level(_ x: [Float]) -> Float {
            let tail = Array(x.suffix(4_800))
            return 10 * log10f(tail.reduce(Float(0)) { $0 + $1 * $1 } / Float(tail.count))
        }
        let kernel = EffectKernel(effect: .deEsser, sampleRate: rate)
        let change = level(process(kernel, hiss)) - level(hiss)
        XCTAssertLessThan(change, -4)
        XCTAssertGreaterThan(change, -6.01, "never more than Range")
        XCTAssertEqual(kernel.gainReduction, -6, accuracy: 1e-4, "the meter reads the highs' reduction")
        let untouched = EffectKernel(effect: .deEsser, sampleRate: rate)
        untouched.setParameter(1, 0)
        XCTAssertEqual(process(untouched, hiss), hiss, "under the threshold the input passes untouched")
        XCTAssertEqual(untouched.gainReduction, 0)
    }

    /// The reverb's mode is its last parameter, a named choice that starts at Hall: an insert saved
    /// before it existed keeps its five addresses and sounds as it did, and Room is heard.
    func testTheReverbsModeIsItsLastParameterAndStartsAtHall() {
        let kernel = EffectKernel(effect: .reverb, sampleRate: rate)
        XCTAssertEqual(kernel.parameters.map(\.identifier), ["size", "decay", "damping", "predelay", "mix", "mode"])
        let mode = kernel.parameters[5]
        XCTAssertEqual(mode.unit, .choice)
        XCTAssertEqual(mode.choices, ["Hall", "Plate", "Room"])
        XCTAssertEqual(mode.choice(at: kernel.parameter(5)), "Hall")
        let saved = EffectKernel(effect: .reverb, sampleRate: rate, values: [0.6, 2.2, 7_000, 0.02, 0.5])
        XCTAssertEqual(saved.parameter(5), 0, "five stored values: the mode takes Hall")

        let tone: [Float] = (0..<9_600).map { (index: Int) -> Float in
            let phase: Double = 2 * Double.pi * 220 * Double(index) / 48_000
            return index < 2_400 ? Float(0.5 * sin(phase)) : 0
        }
        let hall = EffectKernel(effect: .reverb, sampleRate: rate, values: [0.6, 2.2, 7_000, 0.02, 0.5, 0])
        XCTAssertEqual(process(saved, tone), process(hall, tone), "no stored mode plays the hall")
        let room = EffectKernel(effect: .reverb, sampleRate: rate, values: [0.6, 2.2, 7_000, 0.02, 0.5, 2])
        let roomed = process(room, tone)
        XCTAssertTrue(roomed.allSatisfy(\.isFinite))
        let difference = zip(process(EffectKernel(effect: .reverb, sampleRate: rate, values: [0.6, 2.2, 7_000, 0.02, 0.5]), tone),
                             roomed).map { (pair: (Float, Float)) -> Float in abs(pair.0 - pair.1) }.max() ?? 0
        XCTAssertGreaterThan(difference, 0.001, "the room is heard")
    }

    func testAParameterReachesTheSoundAtTheNextBlockAndCarriesToANewRate() {
        let eq = EffectKernel(effect: .equalizer, sampleRate: rate)
        let tone = (0..<4_800).map { Float(sin(2 * Double.pi * 3_000 * Double($0) / 48_000)) }
        XCTAssertEqual(process(eq, tone), tone, "a flat EQ passes the signal")
        eq.setParameter(7, 12) // High Mid Gain at 3 kHz
        let boosted = process(eq, tone)
        XCTAssertGreaterThan(boosted.suffix(1_000).map { abs($0) }.max() ?? 0, 3)

        let moved = EffectKernel(effect: .equalizer, sampleRate: 44_100, values: eq.allValues)
        XCTAssertEqual(moved.parameter(7), 12)

        let compressor = EffectKernel(effect: .compressor, sampleRate: rate)
        compressor.setParameter(0, -30)
        _ = process(compressor, tone)
        XCTAssertLessThan(compressor.gainReduction, -10, "the meter reads the reduction")
    }

    private func voiceTone(_ hertz: Double) -> [Float] {
        (0..<48_000).map { (index: Int) -> Float in
            let phase = 2 * Double.pi * hertz * Double(index) / 48_000
            return Float(0.5 * sin(phase) + 0.2 * sin(2 * phase))
        }
    }

    private func cents(_ found: Double?, _ expected: Double) -> Double {
        guard let found else { return .infinity }
        return 1_200 * log2(found / expected)
    }

    /// The key and scale are names whose index the kernel turns into targets: an F sung 30 cents
    /// sharp stays F in C major and becomes F sharp in D major.
    func testTheCorrectionFollowsTheChosenKeyAndScale() throws {
        let kernel = EffectKernel(effect: .pitchCorrection, sampleRate: rate)
        let names = kernel.parameters.map(\.identifier)
        let key = try XCTUnwrap(names.firstIndex(of: "key"))
        let scale = try XCTUnwrap(names.firstIndex(of: "scale"))
        XCTAssertEqual(kernel.parameters[key].choice(at: kernel.parameter(key)), "C")
        XCTAssertEqual(kernel.parameters[scale].choice(at: kernel.parameter(scale)), "Major")
        let sung = voiceTone(349.23 * pow(2, 30.0 / 1_200))
        let inC = process(kernel, sung)
        XCTAssertEqual(cents(PitchTracker.frequency(of: Array(inC.suffix(4_096)), sampleRate: rate), 349.23), 0, accuracy: 3)
        let inD = EffectKernel(effect: .pitchCorrection, sampleRate: rate)
        inD.setParameter(key, 2)
        let output = process(inD, sung)
        XCTAssertEqual(cents(PitchTracker.frequency(of: Array(output.suffix(4_096)), sampleRate: rate), 369.99), 0, accuracy: 3)
    }

    /// No target lies beyond the correction's reach, in any scale, tone system and key the kernel
    /// offers: half the widest gap between two allowed pitches, plus the hysteresis a held target
    /// keeps, is within `PitchCorrector.reach`. The pitches are placed as the kernel hands them to
    /// the corrector — the scale's pitch classes, each moved by the tone system's cents for the key,
    /// clamped to 100 as the corrector clamps them. A tone system widens a gap past a scale's 4.
    func testEveryTargetOfEveryScaleAndToneSystemLiesWithinTheCorrectionsReach() {
        var widest = 0.0
        for system in TuningSystem.library {
            for root in MusicalContext.rootRange {
                let cents = MusicalContext(root: root, tuning: system.id).centsTable()
                for scale in Scale.allCases {
                    let mask = PitchCorrector.Settings.mask(root: root, steps: scale.intervals)
                    let places = (0..<12)
                        .filter { (pitchClass: Int) -> Bool in mask & (1 << UInt16(pitchClass)) != 0 }
                        .map { (pitchClass: Int) -> Double in
                            Double(pitchClass) + Swift.min(Swift.max(cents[pitchClass], -100), 100) / 100
                        }
                        .sorted()
                    guard let lowest = places.first, let highest = places.last else { continue }
                    var gap = lowest + 12 - highest
                    for index in places.indices.dropFirst() { gap = Swift.max(gap, places[index] - places[index - 1]) }
                    widest = Swift.max(widest, gap)
                    XCTAssertLessThanOrEqual(gap / 2 + PitchCorrector.hysteresis, PitchCorrector.reach,
                                             "\(scale) in \(system.id) on \(root)")
                }
            }
        }
        XCTAssertGreaterThan(widest, 4, "a tone system widens a scale's gap of 4 semitones")
    }

    /// Both sides of the effect's output, minus the dry sound: the voices alone.
    private func voices(_ kernel: EffectKernel, _ input: [Float]) -> (left: [Float], right: [Float]) {
        var l = input, r = input
        l.withUnsafeMutableBufferPointer { a in
            r.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                kernel.process(left: x, right: y, frames: a.count)
            }
        }
        let minus = { (out: [Float]) -> [Float] in zip(out, input).map { (pair: (Float, Float)) -> Float in pair.0 - pair.1 } }
        return (minus(l), minus(r))
    }

    /// A harmonizer with its two side voices hard left and right at full level, in `style`.
    private func harmonizer(_ style: HarmonyStyle) throws -> EffectKernel {
        let kernel = EffectKernel(effect: .harmonizer, sampleRate: rate)
        let names = kernel.parameters.map(\.identifier)
        kernel.setParameter(try XCTUnwrap(names.firstIndex(of: "level")), 1)
        kernel.setParameter(try XCTUnwrap(names.firstIndex(of: "spread")), 1)
        kernel.setParameter(try XCTUnwrap(names.firstIndex(of: "style")), Float(style.rawValue))
        return kernel
    }

    /// The style is the effect's last parameter, a named choice that starts at Free: an insert saved
    /// before it existed keeps its addresses and plays as it did.
    func testHarmonizerKeepsStoredAddressesAndDefaults() {
        let kernel = EffectKernel(effect: .harmonizer, sampleRate: rate)
        XCTAssertEqual(kernel.parameters.map(\.identifier), ["voice1", "voice2", "voice3", "level", "spread", "style", "keySource", "key", "scale"])
        let style = kernel.parameters[5]
        XCTAssertEqual(style.unit, .choice)
        XCTAssertEqual(style.choices, HarmonyStyle.allCases.map(\.title))
        XCTAssertEqual(style.choice(at: kernel.parameter(5)), "Free")
        let saved = EffectKernel(effect: .harmonizer, sampleRate: rate, values: [12, 0, 0, 1, 0.5])
        XCTAssertEqual(saved.parameter(5), Float(HarmonyStyle.free.rawValue), "five stored values: the style takes its default")
    }

    func testOrganumSingsAFifthAndAnOctaveBelowTheVoice() throws {
        let sung = voices(try harmonizer(.organum), voiceTone(330))
        XCTAssertEqual(cents(PitchTracker.frequency(of: Array(sung.left.suffix(6_000)), sampleRate: rate),
                             330 * pow(2, -7.0 / 12)), 0, accuracy: 3)
        XCTAssertEqual(cents(PitchTracker.frequency(of: Array(sung.right.suffix(6_000)), sampleRate: rate), 165), 0,
                       accuracy: 3)
    }

    /// Diatonic thirds come from the key the host hands over: E takes G and C in C major, G sharp
    /// and C sharp in E major.
    func testDiatonicThirdsSingInTheSongsKey() throws {
        let inC = try harmonizer(.diatonicThirds)
        inC.follow(key: SongKey(MusicalContext(root: 0, scale: .major)))
        let c = voices(inC, voiceTone(329.63))
        XCTAssertEqual(cents(PitchTracker.frequency(of: Array(c.left.suffix(6_000)), sampleRate: rate), 392.00), 0, accuracy: 4)
        XCTAssertEqual(cents(PitchTracker.frequency(of: Array(c.right.suffix(6_000)), sampleRate: rate), 261.63), 0, accuracy: 4)
        let inE = try harmonizer(.diatonicThirds)
        inE.follow(key: SongKey(MusicalContext(root: 4, scale: .major)))
        XCTAssertEqual(inE.key.root, 4)
        let e = voices(inE, voiceTone(329.63))
        XCTAssertEqual(cents(PitchTracker.frequency(of: Array(e.left.suffix(6_000)), sampleRate: rate), 415.30), 0, accuracy: 4)
        XCTAssertEqual(cents(PitchTracker.frequency(of: Array(e.right.suffix(6_000)), sampleRate: rate), 277.18), 0, accuracy: 4)
    }

    /// The ison sings the key's root below the voice: D under an A in D Dorian.
    func testOwnKeyAndHostFallbackRenderTheSelectedScale() throws {
        let input = voiceTone(329.63)
        for scale in [Scale.major, .minor] {
            let frame = SongKey(MusicalContext(root: 4, scale: scale))
            let expected = try harmonizer(.diatonicThirds)
            expected.follow(key: frame)
            let reference = voices(expected, input)
            for received in [false, true] {
                let local = try harmonizer(.diatonicThirds)
                if received { local.follow(key: SongKey()); local.setParameter(6, 1) }
                local.setParameter(7, 4)
                local.setParameter(8, Float(try XCTUnwrap(Scale.allCases.firstIndex(of: scale))))
                let output = voices(local, input)
                XCTAssertEqual(output.left, reference.left)
                XCTAssertEqual(output.right, reference.right)
            }
        }
    }

    func testLegacySixParametersFollowSongRegardlessOfLocalPitch() {
        let old: [Float] = [12, 0, 0, 1, 1, Float(HarmonyStyle.diatonicThirds.rawValue)]
        let before = EffectKernel(effect: .harmonizer, sampleRate: rate, values: old)
        let after = EffectKernel(effect: .harmonizer, sampleRate: rate, values: old + [0, 8, 2])
        let frame = SongKey(MusicalContext(root: 2, scale: .dorian))
        before.follow(key: frame)
        after.follow(key: frame)
        let input = voiceTone(330)
        let a = voices(before, input), b = voices(after, input)
        XCTAssertEqual(a.left, b.left)
        XCTAssertEqual(a.right, b.right)
    }

    func testTheIsonSingsTheKeysRoot() throws {
        let kernel = try harmonizer(.ison)
        kernel.follow(key: SongKey(MusicalContext(root: 2, scale: .dorian)))
        let sung = voices(kernel, voiceTone(440))
        XCTAssertEqual(cents(PitchTracker.frequency(of: Array(sung.left.suffix(6_000)), sampleRate: rate), 293.66), 0,
                       accuracy: 5)
    }

    /// A style a later build adds plays Free here; Free keeps the chosen intervals.
    func testAStyleThisBuildDoesNotKnowPlaysFree() throws {
        XCTAssertEqual(EffectKernel.voicing(HarmonyStyle(index: 40), in: SongKey()), .free)
        let kernel = EffectKernel(effect: .harmonizer, sampleRate: rate)
        kernel.setParameter(5, 40)
        XCTAssertEqual(kernel.parameter(5), Float(HarmonyStyle.allCases.count - 1), "the range holds the known styles")
    }

    func testAHarmonizerVoiceIsChosenByItsIntervalsName() throws {
        let kernel = EffectKernel(effect: .harmonizer, sampleRate: rate)
        let voice = kernel.parameters[0]
        XCTAssertEqual(voice.unit, .choice)
        XCTAssertEqual(voice.choices, HarmonyInterval.allCases.map(\.title))
        XCTAssertEqual(voice.choice(at: kernel.parameter(0)), "Fifth up")
        kernel.setParameter(0, Float(HarmonyInterval.octaveUp.rawValue))
        kernel.setParameter(3, 1)
        let input = voiceTone(220)
        let added = zip(process(kernel, input), input).map { (pair: (Float, Float)) -> Float in pair.0 - pair.1 }
        XCTAssertEqual(cents(PitchTracker.frequency(of: Array(added.suffix(6_000)), sampleRate: rate), 440), 0, accuracy: 3)
        kernel.setParameter(0, Float(HarmonyInterval.off.rawValue))
        let silent = process(kernel, input)
        XCTAssertEqual(Array(silent.suffix(1_000)), Array(input.suffix(1_000)), "every voice off passes the sound")
    }

    /// The tail a host waits for after the input stops grows with what makes it: the reverb's decay,
    /// the delay's feedback. Room rings shorter than Hall at the same decay; a delay without feedback
    /// rings for one repeat; the longest stays at the cap.
    func testTheReverbAndTheDelayReportATailThatGrowsWithDecayAndFeedback() {
        let reverb = EffectKernel(effect: .reverb, sampleRate: rate)
        let hall = reverb.tailSeconds
        XCTAssertGreaterThan(hall, 2.2, "at least the default decay")
        reverb.setParameter(1, 10)
        XCTAssertGreaterThan(reverb.tailSeconds, hall + 7)
        let longHall = reverb.tailSeconds
        reverb.setParameter(5, 2) // Room
        XCTAssertLessThan(reverb.tailSeconds, longHall, "Room decays faster than the decay set")
        XCTAssertGreaterThan(reverb.tailSeconds, 0)

        let delay = EffectKernel(effect: .delay, sampleRate: rate)
        let plain = delay.tailSeconds
        XCTAssertGreaterThan(plain, 0.375)
        delay.setParameter(1, 0.8)
        XCTAssertGreaterThan(delay.tailSeconds, plain)
        delay.setParameter(1, 0)
        XCTAssertEqual(delay.tailSeconds, 0.375, accuracy: 1e-6, "one repeat without feedback")
        delay.setParameter(0, 2)
        delay.setParameter(1, 0.95)
        XCTAssertEqual(delay.tailSeconds, EffectKernel.longestTailSeconds)
    }

    /// Deepmaster's controls reach its chain in the chain's own units: seconds become ms, 0 … 1
    /// becomes %, a choice its index, a switch on or off. Set before the first block, the values
    /// play at once, so the kernel renders what the chain renders with the same settings.
    func testDeepmasterHandsItsControlsToTheChainInTheChainsUnits() {
        let turned: [(String, Float)] = [("input", 6), ("console", 2), ("consoleDrive", 9), ("tapeMix", 0.4),
                                         ("glueThreshold", -20), ("glueAttack", 0.005), ("glueMix", 0.5),
                                         ("bassShape", 4), ("bassDrive", 12), ("bassMix", 0.8), ("bassSolo", 1),
                                         ("limiterRelease", 0.3), ("push", 6), ("vinyl", 1)]
        let kernel = EffectKernel(effect: .deepmaster, sampleRate: rate)
        for (identifier, value) in turned {
            guard let address = kernel.parameters.firstIndex(where: { $0.identifier == identifier }) else {
                return XCTFail("no parameter \(identifier)")
            }
            kernel.setParameter(address, value)
        }
        var settings = deepmasterDefaults()
        settings.input = 6
        settings.console = 2
        settings.consoleDrive = 9
        settings.tapeMix = held(0.4) * 100
        settings.glueThreshold = -20
        settings.glueAttack = held(0.005) * 1000
        settings.glueMix = 50
        settings.bass.shape = 4
        settings.bass.drive = 12
        settings.bass.mix = held(0.8) * 100
        settings.bass.solo = true
        settings.limiterRelease = held(0.3) * 1000
        settings.push = 6
        settings.vinyl = true
        let chain = Deepmaster(sampleRate: rate, settings: settings)
        let tone: [Float] = (0..<9_600).map { (index: Int) -> Float in
            let t = Double(index) / 48_000
            return Float(0.5 * sin(2 * Double.pi * 90 * t) + 0.2 * sin(2 * Double.pi * 3_100 * t))
        }
        var left = tone, right = tone
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let lb = l.baseAddress, let rb = r.baseAddress else { return }
                chain.process(left: lb, right: rb, frames: l.count)
            }
        }
        let played = process(kernel, tone)
        XCTAssertEqual(played, left)
        XCTAssertGreaterThan(left.reduce(0) { $0 + $1 * $1 }, 1, "the chain plays")
    }

    /// 5 ms held as a Float of seconds are 4.9999999 ms, and the chain, which counts whole samples,
    /// looked one sample less ahead than the desktop plug-in set to the same 5 ms.
    func testDeepmasterLooksAheadByTheMillisecondsThatAreSet() throws {
        for (rate, milliseconds) in [(48_000.0, 5.0), (48_000, 2.5), (44_100, 10), (88_200, 5), (96_000, 9.5)] {
            let kernel = EffectKernel(effect: .deepmaster, sampleRate: rate)
            let push = try XCTUnwrap(kernel.parameters.firstIndex { $0.identifier == "push" })
            let lookahead = try XCTUnwrap(kernel.parameters.firstIndex { $0.identifier == "lookahead" })
            kernel.setParameter(push, 12)
            kernel.setParameter(lookahead, Float(milliseconds / 1000))
            var settings = deepmasterDefaults()
            settings.limiterRelease = held(0.12) * 1000
            settings.push = 12
            settings.lookahead = milliseconds
            let chain = Deepmaster(sampleRate: rate, settings: settings)
            let tone = (0..<9_600).map { Float(0.5 * sin(2 * Double.pi * 90 * Double($0) / rate)) }
            let expected = tone.map { Float(chain.tick(Double($0), Double($0)).0) }
            let played = process(kernel, tone)
            let most = zip(played, expected).map { abs($0 - $1) }.max() ?? 1
            XCTAssertLessThan(most, 1e-6, "\(milliseconds) ms at \(rate) Hz")
            XCTAssertGreaterThan(expected.map(abs).max() ?? 0, 0.8, "the limiter works")
        }
    }

    /// Deepmaster's defaults as the kernel holds them.
    private func deepmasterDefaults() -> Deepmaster.Settings {
        var settings = Deepmaster.Settings()
        settings.tapeBump = held(0.7)
        settings.highBandwidth = held(0.7)
        settings.punchQ = held(0.707)
        settings.mudQ = held(0.707)
        settings.presenceQ = held(0.707)
        settings.airQ = held(0.707)
        settings.glueRelease = held(0.18) * 1000
        return settings
    }

    /// The kernel holds every value as a Float, so a default such as Q 0.707 reaches a chain as the
    /// Float nearest to it; an expected chain gets the same.
    private func held(_ value: Double) -> Double { Double(Float(value)) }

    /// The tube stage's controls reach the stage as they are set, so the kernel plays what a
    /// `TubeStage` with the same settings plays, sample for sample; and it reports the wait of its
    /// oversampling, at every rate, as its latency, and that wait plus the stage's own tail (the
    /// DC blocker giving back a clipped sound's offset) as its tail.
    func testTheTubeStageHandsItsControlsToTheStageAndReportsItsWait() {
        let turned: [(String, Float)] = [("type", 1), ("input", 18), ("bias", -0.4), ("tone", 6_000), ("mix", 0.7), ("output", -3)]
        let kernel = EffectKernel(effect: .tubeStage, sampleRate: rate)
        for (identifier, value) in turned {
            guard let address = kernel.parameters.firstIndex(where: { $0.identifier == identifier }) else {
                return XCTFail("no parameter \(identifier)")
            }
            kernel.setParameter(address, value)
        }
        // The kernel holds every value as a Float; the expected stage gets the same.
        func held(_ value: Double) -> Double { Double(Float(value)) }
        let stage = TubeStage(sampleRate: rate, settings: .init(type: 1, input: 18, bias: held(-0.4), tone: 6_000,
                                                                 mix: held(0.7), output: -3))
        let tone: [Float] = (0..<9_600).map { (index: Int) -> Float in
            let t = Double(index) / 48_000
            return Float(0.6 * sin(2 * Double.pi * 110 * t) + 0.2 * sin(2 * Double.pi * 2_300 * t))
        }
        var left = tone, right = tone
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let lb = l.baseAddress, let rb = r.baseAddress else { return }
                stage.process(left: lb, right: rb, frames: l.count)
            }
        }
        XCTAssertEqual(process(kernel, tone), left)
        XCTAssertGreaterThan(left.reduce(0) { $0 + $1 * $1 }, 1, "the stage plays")
        XCTAssertEqual(EffectKernel.parameters(for: .tubeStage).first { $0.identifier == "type" }?.choices, ["Triode", "Pentode"])
        for kernelRate in [44_100.0, 48_000, 96_000] {
            let other = EffectKernel(effect: .tubeStage, sampleRate: kernelRate)
            XCTAssertEqual(other.latencySeconds, Double(TubeStage.latencySamples) / kernelRate, accuracy: 1e-12)
            XCTAssertEqual(other.tailSeconds, other.latencySeconds + TubeStage.tailSeconds, accuracy: 1e-12,
                           "a host draws until the offset of a clipped sound has died away")
        }
    }

    /// Whirltool's controls reach the unit in the unit's own units (seconds become milliseconds,
    /// shares become percent), so the kernel plays what a `Whirltool` with the same settings plays,
    /// sample for sample.
    func testWhirltoolHandsItsControlsToTheUnitInTheUnitsUnits() {
        let turned: [(String, Float)] = [("cutoff", 900), ("resonance", 3), ("filter", 1), ("curve", 4), ("cycle", 2),
                                         ("curveDepth", 2), ("attack", 0.02), ("release", 0.4), ("voiceA", -5),
                                         ("harmony", 0.5), ("drive", 9), ("echo", 0.5), ("feedback", 0.6), ("mix", 1),
                                         ("halfSpeed", 1), ("medium", 2), ("motionEffect", 1), ("texture", 0.8),
                                         ("stoneRoom", 0.4), ("voicing", 3), ("architecture", 2), ("wow", 1.5),
                                         ("flutter", 0.5), ("noise", 0.25)]
        let kernel = EffectKernel(effect: .whirltool, sampleRate: rate)
        for (identifier, value) in turned {
            guard let address = kernel.parameters.firstIndex(where: { $0.identifier == identifier }) else {
                return XCTFail("no parameter \(identifier)")
            }
            kernel.setParameter(address, value)
        }
        // The kernel holds every value as a Float; the expected unit gets the same.
        func held(_ value: Double) -> Double { Double(Float(value)) }
        var settings = Whirltool.Settings()
        settings.cutoff = 900
        settings.resonance = 3
        settings.filter = 1
        settings.curve = 4
        settings.cycle = 2
        settings.curveDepth = 2
        settings.attack = held(0.02) * 1_000
        settings.release = held(0.4) * 1_000
        settings.midiTracking = 0
        settings.voiceA = -5
        settings.harmony = 0.5
        settings.drive = 9
        settings.echo = 0.5
        settings.feedback = held(0.6)
        settings.mix = 1
        settings.halfSpeed = true
        settings.medium = 2
        settings.motionEffect = 1
        settings.texture = held(0.8)
        settings.stoneRoom = held(0.4)
        settings.voicing = 3
        settings.architecture = 2
        settings.wow = 150
        settings.flutter = 50
        settings.noise = 25
        let unit = Whirltool(sampleRate: rate, settings: settings)
        let tone: [Float] = (0..<9_600).map { (index: Int) -> Float in
            let t = Double(index) / 48_000
            return Float(0.5 * sin(2 * Double.pi * 90 * t) + 0.2 * sin(2 * Double.pi * 3_100 * t))
        }
        var left = tone, right = tone
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let lb = l.baseAddress, let rb = r.baseAddress else { return }
                unit.process(left: lb, right: rb, frames: l.count)
            }
        }
        XCTAssertEqual(process(kernel, tone), left)
        XCTAssertGreaterThan(left.reduce(0) { $0 + $1 * $1 }, 1, "the unit plays")
        XCTAssertEqual(EffectKernel.parameters(for: .whirltool).first { $0.identifier == "medium" }?.choices,
                       ["Direct", "Tape", "Video tape", "Vinyl playback"])
    }

    /// Whirltool keeps time with the host: its curve starts where the host's song is, and in a
    /// host that is stopped the curve stands, so the filter does not move.
    func testWhirltoolTakesTheHostsBeatAndStandsWithAStoppedHost() {
        let tone: [Float] = (0..<12_000).map { (index: Int) -> Float in
            let t = Double(index) / 48_000
            return Float(0.3 * sin(2 * Double.pi * 220 * t) + 0.3 * sin(2 * Double.pi * 2_600 * t))
        }
        func played(beat: Double, isPlaying: Bool, followed: Bool = true) -> [Float] {
            let kernel = EffectKernel(effect: .whirltool, sampleRate: rate)
            kernel.setParameter(5, 3) // curve depth, octaves
            kernel.setParameter(6, 0) // no envelope: only the curve moves the cutoff
            kernel.setParameter(13, 0) // no echo
            kernel.setParameter(15, 1) // all wet
            if followed { kernel.follow(beat: beat, tempo: 120, isPlaying: isPlaying) }
            return process(kernel, tone)
        }
        func distance(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).map { abs($0 - $1) }.max() ?? 0 }
        let fromTheStart = played(beat: 0, isPlaying: true)
        XCTAssertGreaterThan(distance(fromTheStart, played(beat: 0.5, isPlaying: true)), 0.05,
                             "half a beat in, the curve is half a cycle on")
        XCTAssertEqual(played(beat: 1, isPlaying: true), fromTheStart, "a whole cycle on, it is where it started")
        XCTAssertGreaterThan(distance(fromTheStart, played(beat: 0, isPlaying: false)), 0.05, "stopped, the curve stands")
        XCTAssertEqual(played(beat: 0, isPlaying: true, followed: false), fromTheStart,
                       "a host that tells nothing: the curve runs from its start at 120 BPM")
    }

    /// A host that says it plays while its beat stands (one with no transport state) tells no
    /// place: the curve runs on as after the first block, and goes to the host's place again when
    /// the beat moves. (It went back to the standing beat before every block: a curve that never
    /// got further than one block.)
    func testWhirltoolRunsOnWhileAPlayingHostsBeatStands() {
        let tone: [Float] = (0..<12_288).map { (index: Int) -> Float in
            let t = Double(index) / 48_000
            return Float(0.3 * sin(2 * Double.pi * 220 * t) + 0.3 * sin(2 * Double.pi * 2_600 * t))
        }
        // The beat the host tells before each block of 512 frames; nil: it tells nothing.
        func played(_ beat: (Int) -> Double?) -> [Float] {
            let kernel = EffectKernel(effect: .whirltool, sampleRate: rate)
            kernel.setParameter(5, 3) // curve depth, octaves
            kernel.setParameter(6, 0) // no envelope: only the curve moves the cutoff
            kernel.setParameter(13, 0) // no echo
            kernel.setParameter(15, 1) // all wet
            var left = tone, right = tone
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    for block in 0..<(l.count / 512) {
                        if let told = beat(block) { kernel.follow(beat: told, tempo: 120, isPlaying: true) }
                        kernel.process(left: lp + block * 512, right: rp + block * 512, frames: 512)
                    }
                }
            }
            return left
        }
        func distance(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).map { abs($0 - $1) }.max() ?? 0 }
        let runningOn = played { $0 == 0 ? 0 : nil }
        XCTAssertEqual(played { _ in 0 }, runningOn, "a beat that stands: the curve runs on from it")
        // From the 13th block on the beat moves, from half a beat in: the curve goes there.
        let movedOn = played { $0 < 12 ? 0 : 0.5 + Double($0 - 12) * 512 * 120 / 60 / 48_000 }
        XCTAssertEqual(Array(movedOn.prefix(12 * 512)), Array(runningOn.prefix(12 * 512)))
        XCTAssertGreaterThan(distance(Array(movedOn.suffix(12 * 512)), Array(runningOn.suffix(12 * 512))), 0.05,
                             "a beat that moves again is followed again")
    }

    /// Whirltool rings on after its input: the echo until its feedback has fallen, the chamber,
    /// and without end with a frozen loop or a medium's noise.
    func testWhirltoolReportsHowLongItRingsOn() {
        let kernel = EffectKernel(effect: .whirltool, sampleRate: rate)
        func set(_ identifier: String, _ value: Float) {
            guard let address = kernel.parameters.firstIndex(where: { $0.identifier == identifier }) else {
                return XCTFail("no parameter \(identifier)")
            }
            kernel.setParameter(address, value)
        }
        // The defaults: echo 0.15 with feedback 0.4 at 120 BPM: a dotted eighth, nine times. The
        // filter's ring: a quality of 0.8 at 550 Hz, where the curve and the envelope, an octave
        // each, carry the cutoff of 2 200 Hz at the lowest.
        let ring = 2.198_8 * 0.8 / 550
        XCTAssertEqual(kernel.tailSeconds, 0.09 + ring + 0.375 * 9, accuracy: 0.0005)
        set("echo", 0)
        XCTAssertEqual(kernel.tailSeconds, 0.09 + ring, accuracy: 0.0005)
        set("stoneRoom", 0.5)
        XCTAssertEqual(kernel.tailSeconds, 8.09 + ring, accuracy: 0.0005)
        set("halfSpeed", 1)
        XCTAssertEqual(kernel.tailSeconds, 9.09 + ring, accuracy: 0.0005)
        set("freeze", 1)
        XCTAssertEqual(kernel.tailSeconds, EffectKernel.longestTailSeconds)
        set("freeze", 0)
        set("medium", 1)
        XCTAssertEqual(kernel.tailSeconds, EffectKernel.longestTailSeconds, "a medium's noise sounds without an input")
        set("noise", 0)
        XCTAssertEqual(kernel.tailSeconds, 9.09 + ring, accuracy: 0.0005)
    }

    /// A resonant filter rings on at its cutoff long after its input, the longer the lower the
    /// cutoff: the tail covers it, so a host that stops rendering after the tail cuts off nothing
    /// that is heard.
    func testWhirltoolsTailCoversTheFiltersRingAtALowCutoff() {
        let kernel = EffectKernel(effect: .whirltool, sampleRate: rate)
        for (identifier, value) in [("echo", Float(0)), ("cutoff", 30), ("resonance", 9), ("curveDepth", 0),
                                    ("envelopeDepth", 0), ("mix", 1)] {
            guard let address = kernel.parameters.firstIndex(where: { $0.identifier == identifier }) else {
                return XCTFail("no parameter \(identifier)")
            }
            kernel.setParameter(address, value)
        }
        XCTAssertEqual(kernel.tailSeconds, 0.09 + 2.198_8 * 9 / 30, accuracy: 0.001)
        // A second of a 30 Hz tone, then silence for the tail and a tenth of a second more.
        let sounding = Int(rate), tail = Int((kernel.tailSeconds * rate).rounded(.up))
        var input = [Float](repeating: 0, count: sounding + tail + 4_800)
        for index in 0..<sounding { input[index] = Float(0.5 * sin(2 * Double.pi * 30 * Double(index) / rate)) }
        let out = process(kernel, input)
        let before = out[(sounding - 4_800)..<sounding].map { abs($0) }.max() ?? 0
        let after = out[(sounding + tail)...].map { abs($0) }.max() ?? 1
        XCTAssertGreaterThan(before, 0.1, "the tone comes through")
        XCTAssertLessThan(after, before * 0.002, "54 dB down or more once the tail has passed")
        // Moved by the curve and the envelope, the cutoff can stand octaves lower: the tail counts
        // from there, and from 20 Hz at the lowest.
        guard let curveDepth = kernel.parameters.firstIndex(where: { $0.identifier == "curveDepth" }) else {
            return XCTFail("no parameter curveDepth")
        }
        kernel.setParameter(curveDepth, -5)
        XCTAssertEqual(kernel.tailSeconds, 0.09 + 2.198_8 * 9 / 20, accuracy: 0.001)
    }

    /// Deepmaster reports its chain's delay, so a host lines the track up and the bypass waits as
    /// long; the tail is that delay, and an impulse comes out exactly that late.
    func testDeepmasterReportsTheDelayOfItsChain() {
        for sampleRate in [44_100.0, 48_000, 96_000] {
            let kernel = EffectKernel(effect: .deepmaster, sampleRate: sampleRate)
            let frames = Deepmaster(sampleRate: sampleRate).latency
            XCTAssertEqual(kernel.latencySeconds * sampleRate, Double(frames), accuracy: 1e-6)
            XCTAssertEqual(kernel.tailSeconds, kernel.latencySeconds, accuracy: 1e-9)
        }
        let kernel = EffectKernel(effect: .deepmaster, sampleRate: rate)
        var impulse = [Float](repeating: 0, count: 4_096)
        impulse[0] = 0.5
        let out = process(kernel, impulse)
        // The impulse's peak lands within a few samples of the delay: the oversampling filters and
        // the high-pass smear it, so its loudest sample is not exactly the delay.
        let loudest = out.indices.max { abs(out[$0]) < abs(out[$1]) } ?? -1
        XCTAssertEqual(Double(loudest), kernel.latencySeconds * rate, accuracy: 4)
        XCTAssertTrue(out[..<(loudest - 48)].allSatisfy { abs($0) < 1e-3 }, "nothing comes out early")
    }

    /// Squish rings after the input stops only through what makes a tail: the Foundation resonator
    /// for its Ring time, the wash for its decay. Neutral, it reports none.
    func testSquishReportsTheRingOfItsFoundationAsATail() {
        let squish = EffectKernel(effect: .squish, sampleRate: rate)
        XCTAssertEqual(squish.tailSeconds, 0, accuracy: 1e-9, "neither Foundation nor Wash: no tail")
        squish.setParameter(12, 0.5) // Foundation
        squish.setParameter(11, 0.6) // Ring
        XCTAssertEqual(squish.tailSeconds, 0.6, accuracy: 1e-6, "the resonator rings for Ring, without wash")
    }

    /// An EQ, a compressor or a limiter stops with its input; no effect reports a tail that is
    /// negative, past the cap or not a number, at either end of any parameter.
    func testEveryTailIsFiniteAndOnlyTheRingingEffectsHaveOne() {
        for effect in [StandardEffect.equalizer, .compressor, .limiter, .saturation, .stereoWidth] {
            XCTAssertEqual(EffectKernel(effect: effect, sampleRate: rate).tailSeconds, 0, effect.rawValue)
        }
        for effect in [StandardEffect.chorus, .flanger, .phaser, .tape, .granular, .pitchCorrection, .harmonizer, .harmonics] {
            XCTAssertGreaterThan(EffectKernel(effect: effect, sampleRate: rate).tailSeconds, 0, effect.rawValue)
        }
        for effect in StandardEffect.allCases {
            for edge in [false, true] {
                let kernel = EffectKernel(effect: effect, sampleRate: rate)
                for p in kernel.parameters { kernel.setParameter(p.address, edge ? p.range.upperBound : p.range.lowerBound) }
                let tail = kernel.tailSeconds
                XCTAssertTrue(tail.isFinite, "\(effect)")
                XCTAssertTrue((0...EffectKernel.longestTailSeconds).contains(tail), "\(effect) \(tail)")
            }
        }
    }

    /// Harmonics hands its eight controls to the generators in their order, and its choice has the
    /// generators' names: the kernel plays what a `Harmonics` with those settings plays.
    func testHarmonicsHandsItsControlsToTheGeneratorsInTheirOrder() {
        let values: [Float] = [0.9, 300, 0.8, 0.7, 2_000, 0.6, 1, -3]
        let kernel = EffectKernel(effect: .harmonics, sampleRate: rate, values: values)
        XCTAssertEqual(kernel.parameters.first { $0.identifier == "channels" }?.choices, Harmonics.channelNames)
        // The kernel holds its controls as `Float`: the same numbers, as wide.
        let v = values.map(Double.init)
        let direct = Harmonics(sampleRate: rate, settings: .init(evenDrive: v[0], evenFrequency: v[1], evenLevel: v[2],
                                                                 oddDrive: v[3], oddFrequency: v[4], oddLevel: v[5],
                                                                 channels: 1, output: v[7]))
        let left = (0..<4_800).map { (i: Int) -> Float in Float(0.4 * sin(2 * Double.pi * 500 * Double(i) / 48_000)) }
        let right = (0..<4_800).map { (i: Int) -> Float in Float(0.3 * sin(2 * Double.pi * 1_300 * Double(i) / 48_000)) }
        var kl = left, kr = right, dl = left, dr = right
        kl.withUnsafeMutableBufferPointer { a in
            kr.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                kernel.process(left: x, right: y, frames: a.count)
            }
        }
        dl.withUnsafeMutableBufferPointer { a in
            dr.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                direct.process(left: x, right: y, frames: a.count)
            }
        }
        XCTAssertEqual(kl, dl)
        XCTAssertEqual(kr, dr)
        XCTAssertNotEqual(kl, left, "and the generators are heard")
    }

    /// The tail is what the delay plays: after it, an impulse's repeats have fallen below −60 dB.
    func testTheDelayIsSilentAfterTheTailItReports() {
        let delay = EffectKernel(effect: .delay, sampleRate: rate, values: [0.01, 0.5, 1, 6_000, 0])
        let tailFrames = Int(delay.tailSeconds * rate)
        XCTAssertGreaterThan(tailFrames, 480)
        var impulse = [Float](repeating: 0, count: tailFrames + 4_800)
        impulse[0] = 1
        let out = process(delay, impulse)
        XCTAssertGreaterThan(out[300..<700].map { abs($0) }.max() ?? 0, 0.5, "the first repeat")
        XCTAssertLessThan(out[(tailFrames + 50)...].map { abs($0) }.max() ?? 1, 0.001)
    }

    /// A host's ramp runs over its frames exactly where the kernel says it can: a number moves in a
    /// straight line — a tenth of the way after a tenth of a ramp of a tenth of a second — and a
    /// named choice, a switch and the delay's time (which glides itself) take the end value at
    /// once. Each parameter has a kernel of its own, and they run side by side (`sideBySide`).
    func testAHostsRampRunsOverItsFramesExactlyWhereTheKernelCanRamp() {
        var all: [(effect: StandardEffect, parameter: EffectParameter)] = []
        for effect in StandardEffect.allCases {
            for parameter in EffectKernel.parameters(for: effect) { all.append((effect, parameter)) }
        }
        let ramped = all
        // The test case is only read by the work: the rate.
        let test = Apart(value: self)
        let wrong = sideBySide(ramped.count) { index -> [String] in
            test.value.rampGoesWrong(ramped[index].effect, ramped[index].parameter)
        }.flatMap { $0 }
        XCTAssertEqual(wrong, [], wrong.joined(separator: "\n"))
        XCTAssertFalse(EffectKernel.canRamp(.delay, 0), "the delay's time glides itself")
        XCTAssertTrue(EffectKernel.canRamp(.reverb, 1))
        XCTAssertFalse(EffectKernel.canRamp(.reverb, 99))
    }

    /// What a ramp of `p` over 4,800 frames does that it should not, 480 frames in, as text —
    /// empty when it runs as the test above says.
    private func rampGoesWrong(_ effect: StandardEffect, _ p: EffectParameter) -> [String] {
        var wrong: [String] = []
        let label = "\(effect) \(p.identifier)"
        let kernel = EffectKernel(effect: effect, sampleRate: rate)
        _ = process(kernel, [Float](repeating: 0, count: 256))
        let start = kernel.playingValue(p.address)
        let end = p.defaultValue - p.range.lowerBound > p.range.upperBound - p.defaultValue
            ? p.range.lowerBound : p.range.upperBound
        kernel.rampParameter(p.address, to: end, frames: 4_800)
        if kernel.parameter(p.address) != end { wrong.append("\(label) is not set to its end") }
        _ = process(kernel, [Float](repeating: 0, count: 480))
        let now = kernel.playingValue(p.address)
        if EffectKernel.canRamp(effect, p.address) {
            let tenth = start + (end - start) * 0.1
            if !(abs(now - tenth) <= abs(end - start) * 1e-3) {
                wrong.append("\(label) is at \(now), not a tenth of the way at \(tenth)")
            }
        } else if now != end {
            wrong.append("\(label) is at \(now), not at its end \(end)")
        }
        if p.unit == .choice || p.unit == .boolean, EffectKernel.canRamp(effect, p.address) {
            wrong.append("\(label) ramps, and a choice or a switch never does")
        }
        return wrong
    }

    /// A ramp shorter than a glide is stretched to one, so a host's 32-frame step still glides; a
    /// value set during a ramp replaces it; a ramp before the first block is taken at once.
    func testAShortRampGlidesAndANewValueReplacesARamp() {
        let kernel = EffectKernel(effect: .equalizer, sampleRate: rate)
        kernel.rampParameter(10, to: 12, frames: 4_800)
        _ = process(kernel, [Float](repeating: 0, count: 32))
        XCTAssertEqual(kernel.playingValue(10), 12, "before the first block the song's value is taken at once")

        kernel.rampParameter(10, to: -12, frames: 32)
        _ = process(kernel, [Float](repeating: 0, count: 64))
        XCTAssertGreaterThan(kernel.playingValue(10), 0, "64 frames into a 32-frame ramp of 24 dB it is still on its way")
        _ = process(kernel, [Float](repeating: 0, count: 960))
        XCTAssertEqual(kernel.playingValue(10), -12, "after the glide it is there")

        kernel.rampParameter(10, to: 12, frames: 48_000)
        _ = process(kernel, [Float](repeating: 0, count: 480))
        kernel.setParameter(10, -6)
        _ = process(kernel, [Float](repeating: 0, count: 9_600))
        XCTAssertEqual(kernel.playingValue(10), -6, accuracy: 1e-3, "the newer value wins over the ramp")
    }

    /// A delay's time and the modulation rates keep time with the song; a reverb's times, a
    /// compressor's and every frequency do not.
    func testTheParametersThatKeepTimeAreTheDelayTimeAndTheModulationRates() {
        var rhythmic: [String] = []
        for effect in StandardEffect.allCases {
            for parameter in EffectKernel.parameters(for: effect) where parameter.isRhythmic {
                rhythmic.append("\(effect).\(parameter.identifier)")
            }
        }
        XCTAssertEqual(Set(rhythmic), ["delay.time", "chorus.rate", "phaser.rate", "flanger.rate", "tremolo.rate"])
    }
}
