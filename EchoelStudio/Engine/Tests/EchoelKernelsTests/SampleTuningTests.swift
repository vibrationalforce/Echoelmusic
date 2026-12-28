import EchoelCore
import EchoelDSP
import Foundation
import XCTest
@testable import EchoelKernels

final class SampleTuningTests: XCTestCase {
    private func fixture() throws -> (Track, Project, SampleBuffer) {
        let rate = 48_000.0
        let frequency = 220 * exp2(24.0 / 1_200)
        let signal = (0..<48_000).map { (index: Int) -> Float in
            let phase = Double(index) * 2 * Double.pi * frequency / rate
            return Float(sin(phase)) * 0.4
        }
        let audio = try XCTUnwrap(SampleBuffer(samples: signal, sampleRate: rate))
        let file = MediaFile(name: "Bass", path: "Media/Bass.wav", frameCount: signal.count, sampleRate: rate)
        let sampler = InstrumentSettings(device: .sampler, sample: file.id)
        let track = Track(name: "Keys", kind: .instrument, instrument: sampler)
        let project = Project(tracks: [track], media: [file], context: MusicalContext(concertPitch: 432))
        return (track, project, audio)
    }

    func testAuditionAndApplyCalibrateOnceAtTheSongsPitchAndUndoTogether() async throws {
        let (track, project, audio) = try fixture()
        let suggestion = try XCTUnwrap(SampleTuning.measure(audio, track: track, context: project.context, generation: 0))
        XCTAssertEqual(suggestion.reading.note, 57)
        XCTAssertEqual(suggestion.correction, -24, accuracy: 3)
        let first = try XCTUnwrap(SamplePitch.reading(of: suggestion.before))
        let second = try XCTUnwrap(SamplePitch.reading(of: suggestion.after))
        XCTAssertEqual(first.hertz, 216 * exp2((24.0 - 300) / 1_200), accuracy: 0.6)
        XCTAssertEqual(second.hertz, 216, accuracy: 0.5)
        let edit = suggestion.commands(in: project, generation: 0, buffer: audio)
        XCTAssertEqual(edit.count, 2)
        try await MainActor.run {
            let store = ProjectStore(project: project)
            try store.perform(edit, title: "Tune Sample")
            XCTAssertEqual(store.undoStack.count, 1)
            let tuned = store.project
            XCTAssertEqual(tuned.context, project.context)
            XCTAssertEqual(tuned.tracks[0].instrument.value(.samplerRoot), 57)
            XCTAssertEqual(tuned.tracks[0].instrument.value(.samplerFine), suggestion.correction)
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(tuned)), tuned)
            XCTAssertTrue(suggestion.commands(in: tuned, generation: 0, buffer: audio).isEmpty)
            store.undo()
            XCTAssertEqual(store.project, project)
            store.redo()
            XCTAssertEqual(store.project, tuned)
            try store.perform(.setInstrumentSample(track.id, nil))
            XCTAssertEqual(store.project.tracks[0].instrument.value(.samplerFine), 0)
            store.undo()
            XCTAssertEqual(store.project, tuned)
        }
    }

    func testAStaleOrAutomatedTargetCannotAcceptTheProposal() throws {
        let (track, project, audio) = try fixture()
        let suggestion = try XCTUnwrap(SampleTuning.measure(audio, track: track, context: project.context, generation: 2))
        XCTAssertTrue(suggestion.commands(in: project, generation: 3, buffer: audio).isEmpty)
        XCTAssertTrue(suggestion.commands(in: project, generation: 2, buffer: nil).isEmpty)
        var changed = project
        try Command.setConcertPitch(hertz: 440).apply(to: &changed)
        XCTAssertTrue(suggestion.commands(in: changed, generation: 2, buffer: audio).isEmpty)
        changed = project
        let address = ParameterAddress(.track(track.id), SynthParameter.samplerFine.key)
        try Command.setAutomation(address, points: [AutomationPoint(tick: 0, value: 15)]).apply(to: &changed)
        XCTAssertTrue(suggestion.commands(in: changed, generation: 2, buffer: audio).isEmpty)
        let silence = try XCTUnwrap(SampleBuffer(samples: Array(repeating: 0, count: 48_000), sampleRate: 48_000))
        XCTAssertNil(SampleTuning.measure(silence, track: track, context: project.context, generation: 2))
        var pad = track
        pad.instrument.slices = [SampleSlice(start: 0)]
        XCTAssertNil(SampleTuning.measure(audio, track: pad, context: project.context, generation: 2))
    }
}
