import Foundation
import XCTest
@testable import EchoelCore

final class VoiceReviewTests: XCTestCase {
    @MainActor private static func mixer(_ text: String, _ store: ProjectStore) throws -> VoiceReview {
        guard case let .review(proposal) = try VoiceReview.quick(text, in: store, hasHum: false) else {
            throw AgentError.invalid("Expected a mixer preview.")
        }
        return proposal
    }

    private static let song = Project(tracks: [
        Track(name: "Bass", kind: .instrument),
        Track(name: "Bass", kind: .audio),
        Track(name: "4", kind: .instrument)
    ])

    func testSpokenAndTypedRequestsAlwaysPreviewOneExplicitFlagOnTheNumberedTrack() async throws {
        try await MainActor.run {
            for request in ["Spur zwei stumm.", "Mute track 2", "track 2 mute on", "SPUR 2 STUMM AN"] {
                let store = ProjectStore(project: Self.song)
                let review = try Self.mixer(request, store)
                XCTAssertEqual(store.project, Self.song)
                XCTAssertFalse(store.canUndo)
                XCTAssertTrue(review.detail.contains("Track 2"))
                XCTAssertTrue(review.changesSong)
                try review.apply(to: store)
                XCTAssertEqual(store.project.tracks.map(\.mixer.isMuted), [false, true, false])
                XCTAssertEqual(store.undoStack.count, 1)
                let duplicate = try Self.mixer(request, store)
                XCTAssertFalse(duplicate.changesSong)
                XCTAssertThrowsError(try duplicate.apply(to: store))
                XCTAssertEqual(store.undoStack.count, 1)
                store.undo()
                XCTAssertEqual(store.project, Self.song)
                XCTAssertThrowsError(try review.apply(to: store), "Undo must not revive an old approval.")
                XCTAssertTrue(store.canRedo)
            }
        }
    }

    func testMuteAndSoloAreIndependentAndHaveExplicitOffCommands() async throws {
        try await MainActor.run {
            let store = ProjectStore(project: Self.song)
            for request in ["Mute track one", "Spur eins Solo an", "Unmute track 1"] {
                try Self.mixer(request, store).apply(to: store)
            }
            XCTAssertTrue(store.project.tracks[0].mixer.isSoloed)
            XCTAssertFalse(store.project.tracks[0].mixer.isMuted)
            for request in ["Track 1 solo off.", "Spur 2 stumm", "Spur 2 stumm aus"] {
                try Self.mixer(request, store).apply(to: store)
            }
            XCTAssertEqual(store.project, Self.song)
            XCTAssertEqual(store.undoStack.count, 6)
        }
    }

    func testCancelledExpiredAndRetargetedPreviewsCannotWrite() async throws {
        try await MainActor.run {
            let store = ProjectStore(project: Self.song)
            let cancelled = try Self.mixer("Mute track 2", store)
            cancelled.cancel()
            XCTAssertThrowsError(try cancelled.apply(to: store))
            let start = ContinuousClock.now
            let timed = try Self.mixer("Mute track 2", store)
            let expiry = try XCTUnwrap(timed.deadline)
            XCTAssertGreaterThanOrEqual(expiry, start.advanced(by: .seconds(60)))
            XCTAssertLessThanOrEqual(expiry, ContinuousClock.now.advanced(by: .seconds(60)))
            XCTAssertThrowsError(try timed.apply(to: store, at: expiry))
            XCTAssertThrowsError(try timed.apply(to: store))
            let other = ProjectStore(project: Self.song)
            let preview = try Self.mixer("Track 2 solo on", store)
            XCTAssertThrowsError(try preview.apply(to: other))
            XCTAssertThrowsError(try preview.apply(to: store))
            let opened = try Self.mixer("Mute track 2", store)
            store.open(Self.song)
            XCTAssertThrowsError(try opened.apply(to: store))
            XCTAssertEqual(store.project, Self.song)
            XCTAssertFalse(store.canUndo)
            XCTAssertFalse(other.canUndo)
            let edited = try Self.mixer("Mute track 2", store)
            try store.perform(.removeTrack(Self.song.tracks[0].id))
            XCTAssertThrowsError(try edited.apply(to: store))
            XCTAssertEqual(store.undoStack.count, 1)
            XCTAssertFalse(store.project.tracks.contains { $0.mixer.isMuted })
        }
    }

    func testUnknownNumbersDoNotResolveByNameAndAmbiguousCommandsNeverFallThrough() async throws {
        try await MainActor.run {
            let store = ProjectStore(project: Self.song)
            for request in ["Spur 2 nicht stumm", "Mute track 2 and unmute track 1", "Spur 0 Solo an",
                            "Spur 4 stumm", "Mute track -1", "Mute track 01", "Mute track 2.0", "Mute track +1",
                            "Mute track master", "Mute track Bass", "Spur 2 solo?", "Mute track 1\nSend email",
                            "Mute track 1, 150 BPM", "Mute track 1; delete", "Mute track 1\u{202e}",
                            "Solo track 99999999999999999999999999", "Renderlast und 4 Takte Drums",
                            String(repeating: " ", count: EchoelAIWire.maximumRequestBytes) + "Mute track 2"] {
                XCTAssertThrowsError(try VoiceReview.quick(request, in: store, hasHum: false), request)
            }
            XCTAssertThrowsError(try VoiceReview.quick("Spur 1 stumm", in: store, hasHum: true))
            XCTAssertEqual(store.project, Self.song)
            XCTAssertFalse(store.canUndo)
        }
    }

    func testWrongFlagIsRejectedBeforeWritingAndNoUndoMeansNoWrite() async throws {
        try await MainActor.run {
            let store = ProjectStore(project: Self.song)
            try store.perform(.setTempo(bpm: 142))
            let before = store.project
            let target = Self.song.tracks[0].id
            let mismatched = try CreativeSongTool.Preview([.setSolo(target, true)], title: "Mismatch",
                                                         detail: "Mismatch", store: store)
            let expected = VoiceReview.MixerChange(id: target, mute: true, enabled: true)
            let review = VoiceReview(mismatched, change: expected)
            XCTAssertThrowsError(try review.apply(to: store))
            XCTAssertEqual(store.project, before)
            XCTAssertEqual(store.undoStack.count, 1)
            XCTAssertFalse(store.canRedo)
            XCTAssertThrowsError(try review.apply(to: store))
            let extra = try CreativeSongTool.Preview([.setMute(target, true), .setTempo(bpm: 75)],
                                                    title: "Mismatch", detail: "Mismatch", store: store)
            XCTAssertThrowsError(try VoiceReview(extra, change: expected).apply(to: store))
            XCTAssertEqual(store.project, before)
            XCTAssertFalse(store.canRedo)
            store.undoLimit = 0
            XCTAssertThrowsError(try Self.mixer("Spur 2 stumm", store).apply(to: store))
            XCTAssertEqual(store.project, before)
        }
    }

    func testReadoutDoesNotMutateOrStealMusicalCues() async throws {
        try await MainActor.run {
            let store = ProjectStore(project: Self.song)
            for request in ["Renderlast", "Zeige mir die aktuelle Renderlast.", "Show render load", "Render load"] {
                guard case .renderLoad = try VoiceReview.quick(request, in: store, hasHum: false) else {
                    return XCTFail(request)
                }
            }
            for request in ["Tempo 126,5", "4 Takte Drums", "Track 1, 45 degrees left", "Visuals", ""] {
                XCTAssertNil(try VoiceReview.quick(request, in: store, hasHum: false))
            }
            XCTAssertEqual(store.project, Self.song)
            XCTAssertFalse(store.canUndo)
        }
    }

    func testSameOneShotReviewForExistingMusicalAndModelProposals() async throws {
        try await MainActor.run {
            let store = ProjectStore(project: Self.song)
            let cue = try VoiceCue.parse("Tempo 126,5", hasHum: false)
            let song = try cue.preview(in: store, selected: nil, bar: 1, tones: [], snap: false)
            let review = VoiceReview(song.edit)
            try review.apply(to: store)
            XCTAssertEqual(store.project.tempo, 126.5)
            store.undo()
            XCTAssertThrowsError(try review.apply(to: store))
            let request = try EchoelAIRequest(request: "Tempo 140", store: store)
            let response = #"{"operation":"Set Tempo","arguments":[{"field":"BPM","value":"140"}]}"#
            let model = VoiceReview(try request.prepare(response: response, in: store).preview)
            model.cancel()
            XCTAssertThrowsError(try model.apply(to: store))
            XCTAssertEqual(store.project, Self.song)
            XCTAssertFalse(store.canUndo)
        }
    }
}
