import XCTest
import EchoelCore
import EchoelDSP
import EchoelKernels
@testable import EchoelEngine

final class GenesisAudioTests: XCTestCase {
    private func fixture(inverted: Bool = true) throws -> (MediaFile, SampleBuffer) {
        let rate = 24_000.0
        var samples = [Float](repeating: 0, count: 76_800)
        for (index, frequency) in [70.0, 960.0, 7300.0, 90.0].enumerated() {
            let start = 19_200 * index + (index == 1 ? 480 : 0)
            for i in 0..<2400 {
                let t = Double(i) / rate
                let envelope = exp(-40 * t) * (index == 1 ? 0.3 : 0.9)
                samples[start + i] = Float(envelope * sin(2 * Double.pi * frequency * t))
            }
        }
        let audio = try XCTUnwrap(SampleBuffer(left: samples, right: samples.map { inverted ? -$0 : 0.8 * $0 }, sampleRate: rate))
        return (MediaFile(name: "75 BPM", path: "Media/hits.wav", frameCount: samples.count, sampleRate: rate), audio)
    }

    func testRealTransientTimingVelocityAndThreeKitVoices() throws {
        let (file, audio) = try fixture()
        let shape = try XCTUnwrap(SoundFingerprint.measure(audio))
        let point = GenesisAudio.point(file: file, fingerprint: shape, bpm: nil)
        XCTAssertEqual(point.bpm, 75)
        let loop = try GenesisAudio.analyze(file: file, buffer: audio, bpm: point.bpm)
        XCTAssertFalse(loop.audibleInMono)
        XCTAssertEqual(loop.hits.map(\.pitch), [36, 38, 42, 36])
        let snare = try XCTUnwrap(loop.hits.first { $0.pitch == 38 })
        XCTAssertLessThan(abs(snare.frame - 19680), 120)
        XCTAssertLessThan(snare.velocity, loop.hits.first?.velocity ?? 0)
        var changed = file
        changed.frameCount -= 1
        XCTAssertThrowsError(try GenesisAudio.analyze(file: changed, buffer: audio, bpm: 75))
        let empty = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 0, count: file.frameCount), sampleRate: file.sampleRate))
        XCTAssertThrowsError(try GenesisAudio.analyze(file: file, buffer: empty, bpm: 75))
    }

    func testPhaseCancelledMaterialStillMakesMIDIAndCannotCommitSilentSlices() async throws {
        let (file, audio) = try fixture()
        let loop = try GenesisAudio.analyze(file: file, buffer: audio, bpm: 75)
        try await MainActor.run {
            let store = ProjectStore()
            try store.perform(.addMedia(file))
            var scene = GenesisLandscape.Scene(part: .bass)
            scene.rhythm = .slices(loop)
            let dna = GenesisDNA(seed: 2, bars: 2)
            XCTAssertThrowsError(try Genesis.preview(in: store, dna: dna, parts: [.bass], landscape: scene)) {
                XCTAssertEqual($0 as? Genesis.Failure, .silentSlices)
            }
            scene.rhythm = .drums(loop)
            let plan = try Genesis.preview(in: store, dna: dna, parts: [.bass], landscape: scene)
            XCTAssertEqual(plan.isolatedSong.tracks.last?.instrument.device, .drums)
            XCTAssertTrue(plan.isolatedSong.media.isEmpty)
        }
    }

    func testEachRackRendersAndChangesTheSignal() async throws {
        let song = try await MainActor.run {
            let store = ProjectStore()
            let request = GenesisDNA(seed: 2, bars: 2)
            return try GenesisAudio.Colour.allCases.map { colour in
                var scene = GenesisLandscape.Scene(part: .chords)
                scene.effects = try GenesisAudio.rack(colour, amount: 0.8, space: colour == .clean ? 0 : 0.7)
                return try Genesis.preview(in: store, dna: request, parts: [.chords], landscape: scene).isolatedSong
            }
        }
        let dry = try XCTUnwrap(SketchAudition.landscape(song[0], sample: nil, origin: 0)).copyFrames()
        for mix in song.dropFirst() {
            let wet = try XCTUnwrap(SketchAudition.landscape(mix, sample: nil, origin: 0)).copyFrames()
            XCTAssertEqual(dry.count, wet.count)
            XCTAssertTrue(wet.allSatisfy { $0.isFinite && abs($0) <= 0.850001 })
            XCTAssertTrue(zip(dry, wet).contains { abs($0 - $1) > 0.001 })
            XCTAssertNil(SketchAudition.render(mix))
        }
        XCTAssertThrowsError(try GenesisAudio.rack(.digital, amount: .infinity, space: 0))
    }

    func testEightLayersAndSlicedAudioPreviewCommitAndUndo() async throws {
        let (file, audio) = try fixture(inverted: false)
        let loop = try GenesisAudio.analyze(file: file, buffer: audio, bpm: 75)
        let song = try await MainActor.run {
            let store = ProjectStore(project: Project(tempo: 150))
            try store.perform(.addMedia(file))
            let before = store.project
            var scene = GenesisLandscape.Scene(part: .melody)
            scene.preset = "Pluck"
            scene.rhythm = .slices(loop)
            scene.speed = .half
            scene.fill = true
            scene.effects = try GenesisAudio.rack(.tape, amount: 0.7, space: 0.3)
            let preview = try Genesis.preview(in: store, dna: .init(seed: 4, bars: 2), parts: Set(Genesis.Part.allCases),
                                              sound: .init(seed: 5), landscape: scene)
            try preview.apply(to: store)
            XCTAssertEqual(store.project.tracks.count, 9)
            XCTAssertEqual(store.project.tracks, preview.isolatedSong.tracks)
            XCTAssertEqual(store.project.media.count, 1)
            store.undo()
            XCTAssertEqual(store.project, before)
            return preview.isolatedSong
        }
        XCTAssertNil(SketchAudition.landscape(song, sample: nil, origin: 0))
        let rendered = try XCTUnwrap(SketchAudition.landscape(song, sample: audio, origin: 0))
        XCTAssertLessThanOrEqual(rendered.frameCount, SketchAudition.maximumFrames)
        let onlySample = try XCTUnwrap(song.tracks.last)
        let solo = OfflineRender.render(song, tailSeconds: 0, ringOutSeconds: 0,
                                         samples: [file.id: audio], isolating: onlySample.id)
        XCTAssertGreaterThan(solo.peak, 0.001)
    }
}
