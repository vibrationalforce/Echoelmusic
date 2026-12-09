import EchoelCore
import EchoelDSP
import EchoelEngine
import EchoelKernels
import XCTest

/// Provides the same one-block borrow as the app's KeyInputHearing AU. The Apple host
/// suite separately renders through that actual AU and its HostedEffect wrapper.
private final class VocoderInsert: HostedProcessor, @unchecked Sendable {
    let sampleRate: Double
    let insert: InsertID?
    let isBypassed: Bool
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    private let vocoder: StudioVocoder
    private var carrierLeft: UnsafePointer<Float>?
    private var carrierRight: UnsafePointer<Float>?

    init(_ insert: Insert, sampleRate: Double) {
        self.sampleRate = sampleRate
        self.insert = insert.id
        isBypassed = insert.isBypassed
        vocoder = StudioVocoder(sampleRate: sampleRate)
        vocoder.setRelease(.init(data: insert.state))
    }
    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}
    func hear(keyLeft: UnsafePointer<Float>?, keyRight: UnsafePointer<Float>?) {
        carrierLeft = keyLeft
        carrierRight = keyRight
    }
    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        guard !isBypassed else { return }
        vocoder.process(left: left, right: right, carrierLeft: carrierLeft, carrierRight: carrierRight, frames: frames)
    }
}

final class StudioVocoderTests: XCTestCase {
    @MainActor
    func testArticulationReleaseSurvivesSavedInsertStateAndOneUndo() async throws {
        let track = TrackID(), insert = InsertID()
        var project = Project()
        try Command.addTrack(id: track, name: "Vocal", kind: .audio, index: nil).apply(to: &project)
        try Command.addInsert(track: track, id: insert, plugin: StudioVocoder.component, index: nil).apply(to: &project)
        func data(_ release: StudioVocoder.Release) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: release.state, format: .binary, options: 0)
        }
        try Command.setInsertState(track: track, insert, try data(.tight)).apply(to: &project)
        let store = ProjectStore(project: project)
        try store.perform([.setInsertState(track: track, insert, try data(.sustained))], title: "Vocoder Release")
        let recalled = try ProjectCodec.decode(ProjectCodec.encode(store.project))
        let saved = try XCTUnwrap(recalled.track(track)?.inserts.first)
        XCTAssertEqual(StudioVocoder.Release(data: saved.state), .sustained)
        XCTAssertEqual(store.undoTitle, "Vocoder Release")
        store.undo()
        XCTAssertEqual(store.project, project)

        let frames = 16_384
        var voice = [Float](repeating: 0, count: frames)
        let carrier = (0..<frames).map { Float(0.5 * sin(Double($0) * 0.11)) }
        for i in 0..<4096 { voice[i] = carrier[i] }
        func tail(_ release: StudioVocoder.Release) -> Double {
            let unit = StudioVocoder(sampleRate: 48_000)
            unit.setRelease(release)
            var left = voice, right = voice
            unit.process(left: &left, right: &right, carrierLeft: carrier, carrierRight: carrier, frames: frames)
            return left[9500..<12000].reduce(0) { $0 + Double($1 * $1) }
        }
        XCTAssertGreaterThan(tail(.init(data: saved.state)), 100 * tail(.tight))
    }

    func testIndependentCarrierChannelsAndReconnectionStartFromSilence() {
        let frames = 1024
        let voice = (0..<frames).map { Float(0.3 * sin(Double($0) * 0.04)) }
        let carrier = (0..<frames).map { Float(0.4 * sin(Double($0) * 0.06)) }
        let silence = [Float](repeating: 0, count: frames)
        let vocoder = StudioVocoder(sampleRate: 48_000)
        var left = voice, right = voice
        vocoder.process(left: &left, right: &right, carrierLeft: carrier, carrierRight: silence, frames: frames)
        let original = left
        XCTAssertGreaterThan(original.map(abs).max() ?? 0, 0.001)
        XCTAssertEqual(right, silence)
        left = voice
        right = voice
        vocoder.process(left: &left, right: &right, carrierLeft: nil, carrierRight: nil, frames: frames)
        XCTAssertEqual(left, voice)
        XCTAssertEqual(right, voice)
        vocoder.process(left: &left, right: &right, carrierLeft: silence, carrierRight: carrier, frames: frames)
        XCTAssertEqual(left, silence)
        XCTAssertEqual(right, original)
    }

    func testAssignedCarrierShapesRecordedVoiceAndSurvivesReopenAndExport() throws {
        let rate = 48_000.0, frames = 24_001
        let modulator: [Float] = (0..<frames).map { i in
            if i < 4_800 || (12_000..<19_200).contains(i) { return 0 }
            let phase = 2 * Double.pi * 220 * Double(i) / rate
            return Float(0.15 * sin(phase) + 0.1 * sin(phase * 5))
        }
        let media = MediaFile(name: "Voice", path: "Media/Voice.wav", frameCount: frames, sampleRate: rate)
        let buffers = [media.id: try XCTUnwrap(SampleBuffer(samples: modulator, sampleRate: rate))]
        let voice = TrackID(), carrier = TrackID(), insert = InsertID(), clip = ClipID()
        var project = Project(tempo: 120)
        let commands: [Command] = [
            .addTrack(id: voice, name: "Vocal", kind: .audio, index: nil),
            .addMedia(media), .placeAudio(track: voice, id: RegionID(), media: media.id, start: 0),
            .addTrack(id: carrier, name: "Carrier", kind: .instrument, index: nil),
            .createClip(track: carrier, id: clip, name: "Chord", length: 960),
            .addNotes(clip, [Note(pitch: 57, start: 0, length: 960), Note(pitch: 64, start: 0, length: 960)]),
            .placeClip(track: carrier, id: PlacementID(), clip: clip, start: 0), .setMute(carrier, true),
            .addInsert(track: voice, id: insert, plugin: StudioVocoder.component, index: nil),
            .setInsertKeyInput(track: voice, insert, key: carrier)
        ]
        for command in commands { try command.apply(to: &project) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = ProjectLibrary(directory: directory)
        let package = library.newURL(for: "Carrier assignment")
        try library.write(project, to: package)
        let voiceFile = try XCTUnwrap(media.url(in: package))
        try FileManager.default.createDirectory(at: voiceFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let recorded = WAVFile.data(left: modulator, right: modulator, sampleRate: rate, bitDepth: .float32)
        try recorded.write(to: voiceFile)
        let recalled = try library.read(package)
        let recalledFile = try XCTUnwrap(recalled.media.first?.url(in: package))
        XCTAssertEqual(try Data(contentsOf: recalledFile), recorded)
        XCTAssertEqual(recalled.track(voice)?.inserts.first?.keyInput?.track, carrier)

        func unit(_ song: Project) throws -> [TrackID: [any HostedProcessor]] {
            [voice: [VocoderInsert(try XCTUnwrap(song.track(voice)?.inserts.first), sampleRate: rate)]]
        }
        func export(_ song: Project) throws -> OfflineRender.Result {
            OfflineRender.render(song, sampleRate: rate, samples: buffers, effects: try unit(song), frameCount: frames)
        }
        let wet = try export(recalled)
        let dry = OfflineRender.render(recalled, sampleRate: rate, samples: buffers, frameCount: frames)
        let live = EngineCore(sampleRate: rate)
        live.setClickEnabled(false)
        var slots = SlotAssigner(capacity: live.slotCapacity)
        slots.update(for: project)
        live.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                    sampleRate: rate, generation: 1, samples: buffers, effects: try unit(project)))
        live.play()
        var left = [Float](repeating: 0, count: frames), right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let left = l.baseAddress, let right = r.baseAddress else { return XCTFail("Missing sample buffers") }
                for start in stride(from: 0, to: frames, by: 127) {
                    live.render(frameCount: min(127, frames - start), left: left + start, right: right + start)
                }
            }
        }
        func maximumDifference(_ a: [Float], _ b: [Float]) -> Float {
            guard a.count == b.count else { return .infinity }
            return zip(a, b).reduce(0) { max($0, abs($1.0 - $1.1)) }
        }
        XCTAssertEqual(maximumDifference(left, wet.left), 0)
        XCTAssertEqual(maximumDifference(right, wet.right), 0)
        XCTAssertGreaterThan(maximumDifference(wet.left, dry.left), 0.001)
        let articulatedPeak = wet.left[8_000..<12_000].map(abs).max() ?? 0
        let restPeak = wet.left[17_000..<19_200].map(abs).max() ?? 1
        XCTAssertGreaterThan(articulatedPeak, 0.001)
        XCTAssertLessThan(restPeak, articulatedPeak * 0.01, "the held carrier drops at least 40 dB during the syllable gap")
        XCTAssertEqual(wet.left[0..<4_800].map(abs).max(), 0)

        var bypass = recalled, loss = recalled
        try Command.setInsertBypass(track: voice, insert, true).apply(to: &bypass)
        try Command.removeTrack(carrier).apply(to: &loss)
        XCTAssertNil(loss.track(voice)?.inserts.first?.keyInput)
        XCTAssertEqual(try maximumDifference(export(bypass).left, dry.left), 0)
        XCTAssertEqual(try maximumDifference(export(loss).left, dry.left), 0)

        var sampler = recalled
        try Command.setInstrumentDevice(carrier, .sampler).apply(to: &sampler)
        XCTAssertEqual(try maximumDifference(export(sampler).left, dry.left), 0, "An empty sampler leaves the voice dry")
        let unloaded = MediaFile(name: "Unloaded", path: "Media/Unloaded.wav", frameCount: frames, sampleRate: rate)
        try Command.addMedia(unloaded).apply(to: &sampler)
        try Command.setInstrumentSample(carrier, unloaded.id).apply(to: &sampler)
        XCTAssertEqual(try maximumDifference(export(sampler).right, dry.right), 0, "An assigned sample is still unavailable until loaded")
        try Command.setInstrumentSample(carrier, media.id).apply(to: &sampler)
        XCTAssertGreaterThan(try maximumDifference(export(sampler).left, dry.left), 0.001)
        XCTAssertGreaterThan(try export(sampler).left.map(abs).max() ?? 0, 0.001)

        let missing = PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("Test"),
                                      manufacturer: PluginComponent.code("Test"), name: "Missing carrier", manufacturerName: "Test")
        var hosted = recalled
        try Command.setInstrumentPlugin(carrier, missing).apply(to: &hosted)
        XCTAssertEqual(try maximumDifference(export(hosted).left, dry.left), 0, "An absent instrument leaves the voice dry")
        var silent = recalled
        let placement = try XCTUnwrap(silent.track(carrier)?.placements.first)
        try Command.removePlacement(track: carrier, placement.id).apply(to: &silent)
        XCTAssertEqual(try export(silent).left.map(abs).max(), 0, "A ready carrier without notes is intentionally silent")
    }
}
