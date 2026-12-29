import EchoelCore
import EchoelDSP
import EchoelKernels
import Foundation
import XCTest
@testable import EchoelEngine

final class VoiceAuditionTests: XCTestCase {
    func testHumMakesFiniteAudiblePreviewAndRejectsRoutedSong() async throws {
        let dry = try await MainActor.run {
            let take = [VoiceTone(pitch: 64, velocity: 96, start: 0, duration: 0.4)]
            let proposal = try VoiceCue().preview(in: ProjectStore(), selected: nil, bar: 3, tones: take, snap: false)
            return try XCTUnwrap(proposal.audition)
        }
        let output = await SketchAudition.worker.renderVoice(dry)
        let sample = try XCTUnwrap(output)
        XCTAssertTrue(sample.copyFrames().allSatisfy { $0.isFinite && abs($0) < 0.851 })
        XCTAssertTrue(sample.copyFrames().contains { abs($0) > 0.0001 })
        var routed = dry
        routed.tracks[0].output = 2
        let rejected = await SketchAudition.worker.renderVoice(routed)
        XCTAssertNil(rejected)
    }

    func testInputOneToHummedBassAndReactiveSceneInOneUndo() async throws {
        let input = VoiceInputBuffer(capacity: 1_024)
        XCTAssertTrue(input.start())
        let rate = 48_000.0
        let tracker = HumTracker(sampleRate: rate)
        // Each note occupies 200 ms, followed by 100 ms of silence. Input 2 is a loud distractor.
        for hertz in [220.0, 330.0] {
            for offset in stride(from: 0, to: 14_400, by: 256) {
                let count = min(256, 14_400 - offset)
                var channels = [Float]()
                for index in offset..<(offset + count) {
                    let phase = Double(index) * 2 * Double.pi / rate
                    channels.append(index < 9_600 ? Float(0.25 * sin(hertz * phase)) : 0)
                    channels.append(Float(0.7 * sin(440 * phase)))
                }
                channels.withUnsafeBufferPointer { block in
                    input.receive(frames: count) { (block, 2) }
                }
                tracker.append(try XCTUnwrap(input.drain()))
            }
        }
        input.stop()
        let tones = tracker.finish().map {
            VoiceTone(pitch: $0.pitch, velocity: $0.velocity, start: $0.startSeconds, duration: $0.durationSeconds)
        }
        XCTAssertEqual(tones.map(\.pitch), [57, 64])
        let preview = try await MainActor.run {
            let store = ProjectStore()
            let before = store.project
            let text = "4 Takte Deep Techno Groove, 150 BPM, gesummte Melodie als Bass, Puls auf Filter, 35 Grad links, Atem für Visuals"
            let cue = try VoiceCue.parse(text, hasHum: true)
            let plan = try cue.preview(in: store, selected: nil, bar: 2, tones: tones, snap: true)
            XCTAssertTrue(plan.scene.visuals)
            XCTAssertEqual(store.project, before)
            try plan.edit.apply(to: store)
            let bass = try XCTUnwrap(store.project.tracks.last)
            let clip = try XCTUnwrap(bass.clips.first)
            XCTAssertEqual(clip.notes.map(\.pitch), [33, 40])
            XCTAssertEqual(clip.notes.map(\.start), [0, 720])
            XCTAssertEqual(bass.spatialObject?.position.azimuth, 35)
            XCTAssertEqual(store.project.modRoutes.map(\.source), [.heartRate])
            XCTAssertEqual(store.undoStack.count, 1)
            store.undo()
            XCTAssertEqual(store.project, before)
            return try XCTUnwrap(plan.audition)
        }
        XCTAssertEqual(preview.tracks.count, 3)
        let rendered = await SketchAudition.worker.renderVoice(preview)
        let wave = try XCTUnwrap(rendered).copyFrames()
        XCTAssertTrue(wave.allSatisfy { $0.isFinite && abs($0) < 0.851 })
        XCTAssertTrue(wave.contains { abs($0) > 0.0001 })
    }
}
