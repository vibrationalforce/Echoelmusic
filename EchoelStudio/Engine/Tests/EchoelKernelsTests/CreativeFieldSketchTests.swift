import XCTest
import EchoelCore
@testable import EchoelKernels

final class CreativeFieldSketchTests: XCTestCase {
    func testFieldPreviewAppliesExactEditableStateAndReopens() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let before = store.project
            let proposal = try CreativeFieldSketch.preview(in: store, bars: 4, seed: 9, feel: .balanced,
                fallback: .minor, interferencePulse: false, distance: 30, targetSeconds: 0.0731, targetInterval: 5)
            XCTAssertEqual(store.project, before)
            XCTAssertFalse(store.canUndo)
            XCTAssertEqual(proposal.isolatedSong.tracks.count, 5)
            try proposal.apply(to: store)
            let after = store.project
            XCTAssertEqual(after.tracks.count, 5)
            let l = after.tracks[2], r = after.tracks[3]
            XCTAssertEqual(l.mixer.pan, -1)
            XCTAssertEqual(r.mixer.pan, 1)
            let leftNotes = try XCTUnwrap(l.clips.first).notes
            let rightNotes = try XCTUnwrap(r.clips.first).notes
            XCTAssertEqual(leftNotes.map(\.pitch), rightNotes.map(\.pitch))
            XCTAssertEqual(leftNotes.map(\.start), rightNotes.map(\.start))
            XCTAssertTrue(Set(leftNotes.map(\.id)).isDisjoint(with: Set(rightNotes.map(\.id))))
            let selected = try XCTUnwrap(CreativeFieldSearch.search(distance: 30, targetSeconds: 0.0731))
            // Both paths are wet delays, so the lead trails the beat by the nearer path; the
            // proposal says by how much instead of hiding it.
            let lag = 1000 * Swift.min(selected.leftSeconds, selected.rightSeconds)
            XCTAssertGreaterThan(lag, 1)
            XCTAssertTrue(proposal.detail.contains(String(format: "The lead sounds %.1f ms after the beat", lag)),
                          proposal.detail)
            for (track, seconds) in [(l, selected.leftSeconds), (r, selected.rightSeconds)] {
                let insert = try XCTUnwrap(track.inserts.first)
                XCTAssertEqual(insert.plugin, StandardEffect.delay.component)
                let data = try XCTUnwrap(insert.state)
                let values = Dictionary(uniqueKeysWithValues: StandardEffectSettings.values(in: data, for: .delay).map { ($0.address, $0.value) })
                XCTAssertEqual(Double(try XCTUnwrap(values[0])), seconds, accuracy: 1e-7)
                XCTAssertEqual(values[1], 0); XCTAssertEqual(values[2], 1); XCTAssertEqual(values[4], 0)
            }
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(after)), after)
            XCTAssertEqual(store.undoStack.count, 1)
            store.undo(); XCTAssertEqual(store.project, before)
        }
    }

    func testEchoelAIFieldIntentCannotChangeSongBeforeApplyOrMixWithOtherSteps() async throws {
        try await MainActor.run {
            let store = ProjectStore(), before = store.project
            let request = try EchoelAIRequest(request: "Create a field sketch", store: store)
            let response = #"{"operation":"Create Field Sketch","arguments":[{"field":"Bars","value":"2"},{"field":"Seed","value":"42"},{"field":"Rhythm Feel","value":"Balanced"},{"field":"Sketch Scale","value":"Minor"},{"field":"Virtual Distance","value":"30"},{"field":"Arrival Difference MS","value":"73.1"},{"field":"Melody Interval","value":"5"},{"field":"Interference Pulse","value":"off"}]}"#
            @MainActor func plan(_ i: EchoelAIFieldIntent, _ target: ProjectStore) throws -> CreativeSketch.Proposal {
                try CreativeFieldSketch.preview(in: target, bars: i.bars, seed: i.seed, feel: i.feel,
                    fallback: i.fallbackMinor ? .minor : .major, interferencePulse: i.interferencePulse,
                    distance: i.distance, targetSeconds: i.targetSeconds, targetInterval: i.targetInterval)
            }
            let result = try request.prepareWithField(response: response, in: store, planner: plan)
            XCTAssertEqual(store.project, before)
            XCTAssertFalse(store.canUndo)
            XCTAssertThrowsError(try request.prepareWithField(response: "{\"steps\":[" + response + "," + response + "]}", in: store, planner: plan))
            try result.preview.apply(to: store)
            XCTAssertEqual(store.project.tracks.count, 5)
            XCTAssertThrowsError(try request.prepareWithField(response: response, in: store, planner: plan))
            store.undo(); XCTAssertEqual(store.project, before)
        }
    }
}
