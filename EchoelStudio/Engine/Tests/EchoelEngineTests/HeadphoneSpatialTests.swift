import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelEngine

/// Headphone Spatial monitoring (Recovery 5): the engine places each track at its pan's place for
/// headphones, live and in the Spatial Headphone Mix alike, and the stereo export stays as it was.
final class HeadphoneSpatialTests: XCTestCase {
    private let rate = 48_000.0
    private let bar = MusicalTime.ticksPerBar(.common)

    /// One synth track playing a chord for two bars, panned `pan`.
    private func song(pan: Double, panLane: [AutomationPoint]? = nil) throws -> Project {
        var project = Project(tempo: 120)
        let track = TrackID(), clip = ClipID()
        try Command.addTrack(id: track, name: "S", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: track, id: clip, name: "C", length: 2 * bar).apply(to: &project)
        try Command.addNotes(clip, [Note(pitch: 60, start: 0, length: 2 * bar - 240),
                                    Note(pitch: 67, start: 480, length: bar)]).apply(to: &project)
        try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        try Command.setPan(.track(track), pan: pan).apply(to: &project)
        if let panLane { try Command.setAutomation(.pan(track), points: panLane).apply(to: &project) }
        return project
    }

    private func live(_ project: Project, frames: Int, block: Int, spatial: Bool,
                      switchAt: Int? = nil, samples: [MediaID: SampleBuffer] = [:]) -> (left: [Float], right: [Float]) {
        let core = EngineCore(sampleRate: rate)
        core.setClickEnabled(false)
        core.setHeadphoneSpatial(spatial)
        var slots = SlotAssigner(capacity: core.slotCapacity)
        slots.update(for: project)
        core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                    sampleRate: rate, generation: 1, samples: samples))
        core.play()
        var left = [Float](repeating: 0, count: frames), right = left
        let l = UnsafeMutablePointer<Float>.allocate(capacity: block)
        let r = UnsafeMutablePointer<Float>.allocate(capacity: block)
        defer { l.deallocate(); r.deallocate() }
        var done = 0
        while done < frames {
            if let switchAt, done >= switchAt { core.setHeadphoneSpatial(!spatial) }
            let count = Swift.min(block, frames - done)
            core.render(frameCount: count, left: l, right: r)
            for i in 0..<count {
                left[done + i] = l[i]
                right[done + i] = r[i]
            }
            done += count
        }
        return (left, right)
    }

    private func rms(_ x: ArraySlice<Float>) -> Double {
        let sum = x.reduce(0.0) { (total: Double, value: Float) -> Double in total + Double(value) * Double(value) }
        return (sum / Double(Swift.max(x.count, 1))).squareRoot()
    }

    private func export(_ project: Project, spatial: Bool, frames: Int) -> OfflineRender.Result {
        OfflineRender.render(project, sampleRate: rate, tailSeconds: 0, ringOutSeconds: 0, frameCount: frames,
                             headphoneSpatial: spatial)
    }

    func testTheSpatialHeadphoneMixIsWhatTheMonitorPlaysAtEveryBlockSize() throws {
        let project = try song(pan: 0.7)
        let frames = 96_000
        let mix = export(project, spatial: true, frames: frames)
        XCTAssertGreaterThan(rms(mix.left[...]), 0.001, "the mix sounds")
        for block in [64, 256, 4_096] {
            let out = live(project, frames: frames, block: block, spatial: true)
            XCTAssertEqual(out.left, mix.left, "block \(block)")
            XCTAssertEqual(out.right, mix.right, "block \(block)")
        }
    }

    func testZetaCharacterAutomationReopensInStereoAndOnTheHeadphoneStage() throws {
        var project = try song(pan: 0)
        let id = try XCTUnwrap(project.tracks.first?.id)
        try Command.loadInstrumentPreset(id, name: InstrumentPreset.zeta.name).apply(to: &project)
        let pose = SpatialPosition(azimuth: 70, elevation: 25, distance: 0.8)
        try Command.setSpatialPosition(track: id, position: pose).apply(to: &project)
        let frames = 18_432
        let still = export(project, spatial: false, frames: frames)
        let character = ParameterAddress(.track(id), SynthParameter.character.key)
        try Command.setAutomation(character, points: [
            AutomationPoint(tick: 0, value: 1), AutomationPoint(tick: 120, value: 1),
            AutomationPoint(tick: 480, value: 0)
        ]).apply(to: &project)
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(project))
        let stereo = export(reopened, spatial: false, frames: frames)
        XCTAssertEqual(stereo.frameCount, frames)
        XCTAssertGreaterThan(peakDifference(stereo.left, stereo.right), 0.001)
        XCTAssertTrue(stereo.left.prefix(2_000).elementsEqual(still.left.prefix(2_000)))
        XCTAssertGreaterThan(peakDifference(stereo.left, still.left, from: 6_000), 0.001)
        let headphones = export(reopened, spatial: true, frames: frames)
        XCTAssertGreaterThan(peakDifference(headphones.right, stereo.right, from: 1_024), 0.001)
        for (spatial, mix) in [(false, stereo), (true, headphones)] {
            let monitor = live(reopened, frames: frames, block: 137, spatial: spatial)
            XCTAssertTrue(mix.left.allSatisfy(\.isFinite) && mix.right.allSatisfy(\.isFinite))
            XCTAssertGreaterThan(mix.peak, 0.001)
            XCTAssertLessThan(mix.peak, 1)
            XCTAssertLessThan(peakDifference(monitor.left, mix.left), 0.000002)
            XCTAssertLessThan(peakDifference(monitor.right, mix.right), 0.000002)
        }
    }

    func testWithTheSwitchOffTheExportIsTheStereoMix() throws {
        let project = try song(pan: 1)
        let frames = 48_000
        let plain = OfflineRender.render(project, sampleRate: rate, tailSeconds: 0, ringOutSeconds: 0, frameCount: frames)
        let off = export(project, spatial: false, frames: frames)
        XCTAssertEqual(off.left, plain.left)
        XCTAssertEqual(off.right, plain.right)
        // Hard right in the stereo mix: nothing on the left but the pan law's rounding.
        XCTAssertLessThan(rms(plain.left[...]), rms(plain.right[...]) * 1e-5)
        XCTAssertEqual(live(project, frames: frames, block: 256, spatial: false).right, plain.right)
        // Placed for headphones, the left ear hears it too — later and darker, but it hears it.
        let spatial = export(project, spatial: true, frames: frames)
        XCTAssertGreaterThan(rms(spatial.left[...]), 0.001)
        XCTAssertGreaterThan(rms(spatial.right[...]), rms(spatial.left[...]))
    }

    func testACentredTrackIsTheSameInBothEars() throws {
        let out = export(try song(pan: 0), spatial: true, frames: 48_000)
        XCTAssertEqual(out.left, out.right)
        XCTAssertGreaterThan(rms(out.left[...]), 0.001)
    }

    /// The switch flipped mid-song crossfades: no sample jumps further than the music itself does.
    func testSwitchingTheMonitorDoesNotClick() throws {
        let project = try song(pan: -0.9)
        let frames = 48_000
        let plain = live(project, frames: frames, block: 256, spatial: false)
        let worstMusic = zip(plain.left, plain.left.dropFirst()).map { Swift.abs($1 - $0) }.max() ?? 0
        for start in [false, true] {
            let out = live(project, frames: frames, block: 256, spatial: start, switchAt: 24_064)
            for ear in [out.left, out.right] {
                let jumps = zip(ear[23_000..<26_000], ear[23_001..<26_001]).map { Swift.abs($1 - $0) }
                XCTAssertLessThan(jumps.max() ?? 0, worstMusic * 1.5 + 0.005, "turning it \(start ? "off" : "on")")
            }
        }
    }

    /// A pan ride moves the object: it glides, never steps.
    func testAPanRideMovesTheObjectWithoutAStep() throws {
        let project = try song(pan: 0, panLane: [AutomationPoint(tick: 0, value: -1), AutomationPoint(tick: bar / 2, value: 1),
                                                 AutomationPoint(tick: bar, value: -1)])
        let out = export(project, spatial: true, frames: 96_000)
        // The steepest the music itself moves in either ear, held at either side.
        var worstMusic: Float = 0
        for side in [-1.0, 1] {
            let held = export(try song(pan: side), spatial: true, frames: 96_000)
            for ear in [held.left, held.right] {
                worstMusic = Swift.max(worstMusic, zip(ear, ear.dropFirst()).map { Swift.abs($1 - $0) }.max() ?? 0)
            }
        }
        for ear in [out.left, out.right] {
            XCTAssertTrue(ear.allSatisfy(\.isFinite))
            let jumps = zip(ear, ear.dropFirst()).map { Swift.abs($1 - $0) }
            XCTAssertLessThan(jumps.max() ?? 0, worstMusic * 1.2 + 0.005)
        }
        // Early in the first half the object is on the left, early in the second half on the right.
        XCTAssertGreaterThan(rms(out.left[2_000..<6_000]), rms(out.right[2_000..<6_000]))
        XCTAssertGreaterThan(rms(out.right[25_000..<29_000]), rms(out.left[25_000..<29_000]))
    }

    func testTheGainsPanIsTheStripsPan() {
        for pan in [-1.0, -0.4, 0, 0.3, 1] {
            let gains = EngineSnapshot.gains(track: MixerStrip(volumeDB: -6, pan: pan), master: MixerStrip())
            XCTAssertEqual(EngineCore.pan(of: gains), pan, accuracy: 1e-6)
            XCTAssertEqual(EngineCore.centre(gains), EngineSnapshot.linear(-6) * Float(0.5.squareRoot()), accuracy: 1e-6)
        }
        XCTAssertEqual(EngineCore.pan(of: (.nan, .infinity)), 0)
        XCTAssertEqual(EngineCore.centre((.nan, 1)), 0)
    }

    private func peakDifference(_ a: [Float], _ b: [Float], from start: Int = 0) -> Float {
        var peak: Float = 0
        for frame in start..<a.count { peak = max(peak, abs(a[frame] - b[frame])) }
        return peak
    }

    /// Direct DSP oracle from the ordinary dry mix of a centred mono source. The monitor's
    /// intentional 10 ms fade at startup is compared only after it has finished.
    private func reference(_ project: Project, track: Track, dry: OfflineRender.Result) -> ([Float], [Float]) {
        let unit = HeadphoneSpatializer(sampleRate: rate)
        let time = TimeConversion(tempoMap: project.tempoMap, sampleRate: rate)
        var left = [Float](repeating: 0, count: dry.left.count), right = left
        dry.left.withUnsafeBufferPointer { sourceL in
            dry.right.withUnsafeBufferPointer { sourceR in
                left.withUnsafeMutableBufferPointer { outputL in
                    right.withUnsafeMutableBufferPointer { outputR in
                        guard let l = sourceL.baseAddress, let r = sourceR.baseAddress,
                              let ol = outputL.baseAddress, let or = outputR.baseAddress else { return }
                        for frame in stride(from: 0, to: dry.left.count, by: 64) {
                            let pose = project.spatialPosition(of: track, at: time.position(atSample: Int64(frame)))
                            unit.setPosition(.init(azimuth: pose.azimuth, elevation: pose.elevation, distance: pose.distance))
                            unit.process(left: l + frame, right: r + frame, outLeft: ol + frame, outRight: or + frame,
                                         frames: min(64, dry.left.count - frame))
                        }
                    }
                }
            }
        }
        return (left, right)
    }

    func testExplicitAudioObjectsAtSixDirectionsAndTwoNormalizedRadii() throws {
        let frames = 8192
        let media = MediaFile(name: "Tones", path: "Media/tones.wav", frameCount: frames, sampleRate: rate)
        let track = Track(name: "Centred tones", kind: .audio, regions: [.init(media: media.id, start: 0, length: frames)])
        let plain = Project(tempo: 120, tracks: [track], media: [media])
        let tones = (0..<frames).map { index in
            Float(0.13 * sin(Double(index) * 2.41) + 0.05 * cos(Double(index) * 0.064))
        }
        let samples = [media.id: try XCTUnwrap(SampleBuffer(samples: tones, sampleRate: rate))]
        let dry = OfflineRender.render(plain, sampleRate: rate, samples: samples, frameCount: frames)
        var directions = [[Float]]()
        for (azimuth, elevation) in [(0.0, 0.0), (90, 0), (-90, 0), (180, 0), (0, 90), (0, -90)] {
            var inner: [Float]?
            for distance in [0.25, 1.0] {
                var project = plain
                let pose = SpatialPosition(azimuth: azimuth, elevation: elevation, distance: distance)
                try Command.setSpatialPosition(track: track.id, position: pose).apply(to: &project)
                let encodedTrack = try XCTUnwrap(project.track(track.id))
                let expected = reference(project, track: encodedTrack, dry: dry)
                let mix = OfflineRender.render(project, sampleRate: rate, samples: samples, frameCount: frames, headphoneSpatial: true)
                let monitor = live(project, frames: frames, block: 137, spatial: true, samples: samples)
                XCTAssertLessThan(peakDifference(mix.left, expected.0, from: 1024), 0.000002)
                XCTAssertLessThan(peakDifference(mix.right, expected.1, from: 1024), 0.000002)
                XCTAssertLessThan(peakDifference(mix.left, monitor.left), 0.000002)
                XCTAssertLessThan(peakDifference(mix.right, monitor.right), 0.000002)
                let off = OfflineRender.render(project, sampleRate: rate, samples: samples, frameCount: frames)
                XCTAssertTrue(off.left == dry.left && off.right == dry.right)
                if let inner {
                    XCTAssertTrue(inner == mix.left, "The model has unity gain through normalized radius one")
                } else { inner = mix.left }
            }
            let signal = try XCTUnwrap(inner)
            for previous in directions {
                XCTAssertGreaterThan(peakDifference(signal, previous, from: 1024), 0.0001, "Different directional cues")
            }
            directions.append(signal)
        }
    }

    func testInstrumentAutomationUsesAllThreeAxesAndTheSongGridAcrossCallbacks() throws {
        let plain = try song(pan: 0)
        let frames = 48_000
        let id = try XCTUnwrap(plain.tracks.first?.id)
        var project = plain
        for (tick, azimuth, elevation, distance) in [(0, 90.0, 0.0, 0.1), (300, -47, 80, 0.7),
                                                   (600, 175, -52, 0.4), (960, 0, -90, 1)] {
            let pose = SpatialPosition(azimuth: azimuth, elevation: elevation, distance: distance)
            for command in project.spatialCommands(track: id, position: pose, at: Tick(tick)) {
                try command.apply(to: &project)
            }
        }
        let track = try XCTUnwrap(project.track(id))
        let path = try XCTUnwrap(SpatialObjectPath(track: track, automation: project.automation(for:)))
        for tick in [0.0, 115.5, 300, 440.25, 600, 960, 1_200] {
            XCTAssertEqual(path.value(at: tick), project.spatialPosition(of: track, at: tick))
        }
        let dry = export(plain, spatial: false, frames: frames)
        let expected = reference(project, track: track, dry: dry)
        let mix = export(project, spatial: true, frames: frames)
        for block in [64, 137, 511] {
            let monitor = live(project, frames: frames, block: block, spatial: true)
            XCTAssertLessThan(peakDifference(mix.left, monitor.left), 0.000002)
            XCTAssertLessThan(peakDifference(mix.right, monitor.right), 0.000002)
        }
        XCTAssertLessThan(peakDifference(mix.left, expected.0, from: 1024), 0.000002)
        XCTAssertLessThan(peakDifference(mix.right, expected.1, from: 1024), 0.000002)
        XCTAssertGreaterThan(peakDifference(mix.left, dry.left, from: 1024), 0.005)
    }
}
