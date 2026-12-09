import EchoelCore
import EchoelDSP
import Foundation
import XCTest
@testable import EchoelEngine

final class RecordedMotionExportTests: XCTestCase {
    private static let rate = 48_000.0
    private static let length = 24_000

    private static func fixture() throws -> (Project, TrackID, MediaID) {
        let media = MediaFile(name: "Reference", path: "Media/reference.wav", frameCount: length, sampleRate: rate)
        let track = Track(name: "Reference", kind: .audio, regions: [AudioRegion(media: media.id, start: 0, length: length)])
        var song = Project(tempo: 120, tracks: [track], media: [media])
        try Command.setModRoute(ModulationRoute(source: .motionTiltX, target: .pan(track.id), depth: 1,
                                                polarity: .bipolar)).apply(to: &song)
        return (song, track.id, media.id)
    }

    private static func take(enabled: Bool = true) -> BodyTake {
        BodyTake(source: .motionTiltX, enabled: enabled, runs: [
            .init(points: [.init(tick: 0, value: 0), .init(tick: 160, value: 0)]),
            .init(points: [.init(tick: 320, value: 1), .init(tick: 480, value: 1)])
        ])
    }

    func testCaptureSaveReopenProducesTheSameWAVWithLeftGapAndRight() async throws {
        let (song, _, media) = try Self.fixture()
        let recorded = try await MainActor.run {
            let store = ProjectStore(project: song)
            var capture = PhoneMotionRecording()
            for (tick, reading) in [(0.0, 0.0 as Double?), (160, 0), (161, nil), (320, 1), (480, 1)] {
                capture.record(at: tick) { $0 == .motionTiltX ? reading : nil }
            }
            XCTAssertEqual(try capture.commit(to: store).channels, 1)
            let saved = store.project
            store.undo()
            XCTAssertEqual(store.project, song)
            return saved
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = ProjectLibrary(directory: directory)
        let package = library.newURL(for: "Movement")
        try library.write(recorded, to: package)
        let mediaURL = try XCTUnwrap(recorded.mediaFile(media)?.url(in: package))
        try FileManager.default.createDirectory(at: mediaURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let reference = [Float](repeating: 0.25, count: Self.length)
        let mediaBytes = WAVFile.data(left: reference, right: reference, sampleRate: Self.rate)
        try mediaBytes.write(to: mediaURL, options: .atomic)
        let opened = try library.read(package)
        XCTAssertEqual(opened, recorded)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(opened.mediaFile(media)?.url(in: package))), mediaBytes)
        let sample = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 0.25, count: Self.length), sampleRate: Self.rate))
        let rendered = OfflineRender.render(opened, sampleRate: Self.rate, samples: [media: sample], frameCount: Self.length)
        let first = WAVFile.data(left: rendered.left, right: rendered.right, sampleRate: Self.rate)
        let second = OfflineRender.render(opened, sampleRate: Self.rate, samples: [media: sample], frameCount: Self.length)
        XCTAssertEqual(first, WAVFile.data(left: second.left, right: second.right, sampleRate: Self.rate))
        XCTAssertGreaterThan(rendered.left[2000], 0.1)
        XCTAssertEqual(rendered.right[2000], 0, accuracy: 0.00001)
        XCTAssertGreaterThan(rendered.left[6000], 0.1)
        XCTAssertEqual(rendered.left[6000], rendered.right[6000], accuracy: 0.00001)
        XCTAssertGreaterThan(rendered.right[10000], 0.1)
        XCTAssertEqual(rendered.left[10000], 0, accuracy: 0.00001)
    }

    func testOfflineGainGridUsesAbsoluteSongTimeAcrossBufferSizesAndTempoRamps() throws {
        let sample = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 0.25, count: Self.length), sampleRate: Self.rate))
        for ramp in [false, true] {
            var (song, _, media) = try Self.fixture()
            var take = Self.take()
            if ramp {
                song.tempoChanges = [TempoChange(tick: 720, bpm: 180, curve: .linear)]
                take.runs[0].points[1].value = 0.8
            }
            try Command.setBodyTake(take).apply(to: &song)
            let samples = [media: sample]
            let offline = OfflineRender.render(song, sampleRate: Self.rate, samples: samples, frameCount: Self.length)
            for block in [64, 127, 512, 1024] {
                let input = ModulationInputs()
                input.set(.motionTiltX, 1)
                let core = EngineCore(sampleRate: Self.rate)
                var slots = SlotAssigner(capacity: core.slotCapacity)
                slots.update(for: song)
                core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: song), project: song, slots: slots.slots,
                                            sampleRate: Self.rate, generation: 1, samples: samples, modulation: input, renderRecordedMotion: true))
                core.play()
                var left = [Float](repeating: 0, count: Self.length)
                var right = left
                left.withUnsafeMutableBufferPointer { leftBuffer in
                    right.withUnsafeMutableBufferPointer { rightBuffer in
                        guard let l = leftBuffer.baseAddress, let r = rightBuffer.baseAddress else { return }
                        for offset in stride(from: 0, to: Self.length, by: block) {
                            core.render(frameCount: min(block, Self.length - offset), left: l + offset, right: r + offset)
                        }
                    }
                }
                // Splitting a Float stereo gain ramp at sample 127 can round a sample differently.
                // Its largest allowed error here is a single 24-bit PCM sample unit.
                var error: Float = 0
                for i in left.indices {
                    error = max(error, abs(left[i] - offline.left[i]), abs(right[i] - offline.right[i]))
                }
                XCTAssertLessThanOrEqual(error, ramp ? 1.0 / 8388608 : 0, "ramp=\(ramp) frames=\(block)")
                XCTAssertEqual(left[6000], right[6000], accuracy: 1.0 / 8388608)
                XCTAssertEqual(left[6000], offline.left[6000])
            }
        }
    }

    /// The independent receiver interpolates from the preceding ADM block's endpoint.
    private func azimuth(in blocks: [ADMBWF.Block], at units: Int64) throws -> Float {
        let i = try XCTUnwrap(blocks.firstIndex { units >= $0.start && units < $0.start + $0.duration })
        let block = blocks[i]
        guard i > 0, !block.jumps else { return block.azimuth }
        let previous = blocks[i - 1].azimuth
        return previous + (block.azimuth - previous) * Float(units - block.start) / Float(block.duration)
    }

    func testADMFilePlacesRecordedPanAtTheSameTimeAsTheStereoRender() throws {
        var (song, track, media) = try Self.fixture()
        try Command.setPan(.track(track), pan: 0.25).apply(to: &song)
        // A 60-tick run crosses a 20 ms ADM grid line. The second run is entirely between grid lines.
        let motion = BodyTake(source: .motionTiltX, runs: [
            .init(points: [.init(tick: 107, value: 0), .init(tick: 167, value: 0)]),
            .init(points: [.init(tick: 260, value: 1), .init(tick: 265, value: 1)])
        ])
        try Command.setBodyTake(motion).apply(to: &song)
        let signal = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 0.25, count: Self.length),
                                                sampleRate: Self.rate))
        let samples = [media: signal]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("motion.wav")
        let layout = try XCTUnwrap(ADMExport.export(song, title: "Motion", samples: samples,
                                                    scratch: folder.appendingPathComponent("parts"), to: file))
        let blocks = try XCTUnwrap(layout.objects.first?.blocks)
        let riff = try XCTUnwrap(RIFFChunks(Data(contentsOf: file)))
        XCTAssertEqual(riff.chunk("axml"), ADMBWF.axml(layout))

        let rendered = OfflineRender.render(song, sampleRate: Self.rate, samples: samples, frameCount: Self.length)
        for (tick, expected) in [(70, -22.5), (140, 90.0), (200, -22.5), (262, -90.0), (320, -22.5)] {
            let seconds = song.tempoMap.seconds(at: Tick(tick))
            let time = Int64((seconds * Double(ADMBWF.unitsPerSecond)).rounded())
            XCTAssertEqual(try azimuth(in: blocks, at: time), Float(expected), accuracy: ADMBWF.toleranceDegrees,
                           "saved position at tick \(tick)")
            // The stereo gain grid interpolates over 64 samples. Compare the long held poses.
            if tick != 262 {
                let frame = Int((seconds * Self.rate).rounded())
                let angle = atan2(Double(rendered.right[frame]), Double(rendered.left[frame]))
                let audibleAzimuth = 90 - 360 * angle / .pi
                XCTAssertEqual(Double(try azimuth(in: blocks, at: time)), audibleAzimuth, accuracy: 0.51)
            }
        }
        for tick in [107, 167, 260, 265] {
            let time = Int64((song.tempoMap.seconds(at: Tick(tick)) * Double(ADMBWF.unitsPerSecond)).rounded())
            let starts = tick == 107 || tick == 260
            let inside = try azimuth(in: blocks, at: time + (starts ? 2 : -2))
            let outside = try azimuth(in: blocks, at: time + (starts ? -2 : 2))
            XCTAssertEqual(inside, tick < 200 ? 90 : -90, accuracy: ADMBWF.toleranceDegrees)
            XCTAssertEqual(outside, -22.5, accuracy: ADMBWF.toleranceDegrees)
        }

        var muted = motion
        muted.enabled = false
        try Command.setBodyTake(muted).apply(to: &song)
        let disabled = try XCTUnwrap(ADMExport.plan(for: song, samples: samples))
        let base = ADMExport.layout(disabled, title: "Motion", frameCount: Self.length, sampleRate: Self.rate)
        XCTAssertEqual(base.objects.first?.blocks.map(\.azimuth), [-22.5])
    }

    func testPrintedPanIsHeardLiveAndMatchesOfflineAndADMOSCWithTheSensorStillActive() async throws {
        var (song, track, media) = try Self.fixture()
        // Avoid the extremes: a mistakenly doubled route must change the observed pan.
        let original = try XCTUnwrap(song.modRoutes.first)
        var route = original
        route.depth = 0.25
        try Command.setModRoute(route).apply(to: &song)
        try Command.setBodyTake(Self.take()).apply(to: &song)
        let source = song
        let printed = try await MainActor.run {
            let store = ProjectStore(project: source)
            try RecordedPanAutomation.preview(in: store, track: track).edit.apply(to: store)
            return try ProjectCodec.decode(ProjectCodec.encode(store.project))
        }
        let signal = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 0.25, count: Self.length),
                                                sampleRate: Self.rate))
        let samples = [media: signal]
        let offline = OfflineRender.render(printed, sampleRate: Self.rate, samples: samples, frameCount: Self.length)
        let inputs = ModulationInputs()
        inputs.set(.motionTiltX, 1)
        let core = EngineCore(sampleRate: Self.rate)
        var slots = SlotAssigner(capacity: core.slotCapacity)
        slots.update(for: printed)
        // This is the ordinary live snapshot. It has a contradictory live sensor, no recorded replay option.
        core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: printed), project: printed, slots: slots.slots,
                                    sampleRate: Self.rate, generation: 1, samples: samples, modulation: inputs))
        core.play()
        var left = [Float](repeating: 0, count: Self.length)
        var right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let l = l.baseAddress, let r = r.baseAddress else { return }
                for start in stride(from: 0, to: Self.length, by: 128) {
                    core.render(frameCount: min(128, Self.length - start), left: l + start, right: r + start)
                }
            }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("printed.wav")
        let adm = try XCTUnwrap(ADMExport.export(printed, title: "Printed", samples: samples,
                                                 scratch: folder.appendingPathComponent("parts"), to: file))
        let blocks = try XCTUnwrap(adm.objects.first?.blocks)
        let riff = try XCTUnwrap(RIFFChunks(Data(contentsOf: file)))
        XCTAssertEqual(riff.chunk("axml"), ADMBWF.axml(adm))
        for (tick, pan) in [(80, -0.5), (240, 0.0), (400, 0.5), (650, 0.0)] {
            let frame = Int((printed.tempoMap.seconds(at: Tick(tick)) * Self.rate).rounded())
            XCTAssertGreaterThan(left[frame] + right[frame], 0.1)
            let heard = atan2(Double(right[frame]), Double(left[frame])) * 4 / .pi - 1
            XCTAssertEqual(heard, pan, accuracy: 1e-5)
            XCTAssertEqual(left[frame], offline.left[frame], accuracy: 1e-7)
            XCTAssertEqual(right[frame], offline.right[frame], accuracy: 1e-7)
            let position = try XCTUnwrap(ADMObject.tracks(in: printed, atPosition: Double(tick)) { _ in 1 }.first)
            XCTAssertEqual(position.positionMessage, OSCMessage("/adm/obj/1/aed", [Float(-90 * pan), 0, 1]))
            let packet = position.positionMessage.encoded
            let bits = packet.suffix(12).prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let fromWire = Float(bitPattern: bits)
            let units = Int64((printed.tempoMap.seconds(at: Tick(tick)) * Double(ADMBWF.unitsPerSecond)).rounded())
            XCTAssertEqual(fromWire, Float(-90 * heard), accuracy: 1e-4)
            XCTAssertEqual(try azimuth(in: blocks, at: units), fromWire, accuracy: ADMBWF.toleranceDegrees)
        }
    }

    func testOnlyExplicitOfflineSnapshotsReadRecordedMotionAndDisabledTakesStayNeutral() throws {
        var (song, track, _) = try Self.fixture()
        try Command.setBodyTake(Self.take()).apply(to: &song)
        let inputs = ModulationInputs()
        inputs.set(.motionTiltX, 1)
        let cells = try XCTUnwrap(MixModulation(.pan(track), in: song, inputs: inputs))
        XCTAssertGreaterThan(cells.value(0, at: 0), 0, "live monitoring keeps the current sensor reading")
        XCTAssertNil(MixModulation(.pan(track), in: song, inputs: nil))
        try Command.setBodyTake(Self.take(enabled: false)).apply(to: &song)
        let muted = MixModulation(.pan(track), in: song, inputs: nil, follower: nil, recordings: .init(song))
        XCTAssertNil(muted)
    }
}
